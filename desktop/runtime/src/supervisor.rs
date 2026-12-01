use crate::{
    policy, process,
    storage::{self, Lock},
};
#[path = "maintenance.rs"]
pub mod maintenance;
#[path = "startup_failure.rs"]
pub mod startup_failure;
#[path = "upgrade.rs"]
pub mod upgrade;
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use std::{
    path::{Path, PathBuf},
    process::{Child, Command, Stdio},
    thread,
    time::{Duration, Instant},
};
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    pub phase: String,
    pub pid: u32,
    pub child_pid: Option<u32>,
    /// A live same-installation agent authenticated through this state's control
    /// endpoint. It is not our child and grants no termination/handoff authority.
    #[serde(default)]
    pub external_agent: Option<maintenance::ProcessIdentity>,
    pub updated_at: u64,
    pub failures: u32,
    pub last_exit: Option<i32>,
    #[serde(default)]
    pub runtime: crate::installation::RuntimeStamp,
    #[serde(default)]
    pub upgrade: Option<upgrade::UpgradeStatus>,
    #[serde(default)]
    pub upgrade_error: Option<upgrade::Failure>,
    #[serde(default)]
    pub maintenance: Option<maintenance::Journal>,
    #[serde(default)]
    pub maintenance_error: Option<maintenance::Failure>,
    #[serde(default)]
    pub maintenance_protocol: u32,
    #[serde(default)]
    pub startup_failure: Option<startup_failure::StartupFailure>,
    /// Optional tray dispatch attempts; process creation does not prove readiness.
    #[serde(default)]
    pub tray_startup_attempts: u32,
    #[serde(default)]
    pub tray_startup_failure: Option<startup_failure::LaunchFailure>,
    #[serde(default)]
    pub helper_spawn_failure: Option<startup_failure::LaunchFailure>,
    #[serde(default)]
    pub native_entry_ready: Option<bool>,
}
impl Status {
    fn respawn_ready(
        &self,
        maintenance: &maintenance::Gate,
        child_present: bool,
        retry_due: bool,
    ) -> bool {
        self.external_agent.is_none() && maintenance.respawn_ready(child_present, retry_due)
    }
}
/// Desired is phone ingress only; stopped may intentionally retain childPid.
/// Only a fresh, authenticated helper response can confirm the remote gate.
pub fn remote_phase(
    enabled: bool,
    helper: Option<&serde_json::Value>,
    pid: u32,
    now: u64,
) -> &'static str {
    let Some(h) = helper.filter(|h| {
        h["helperRuntime"]["pid"].as_u64() == Some(u64::from(pid))
            && crate::connection::fresh(h["updatedAt"].as_u64().unwrap_or(0), now)
    }) else {
        return if enabled { "starting" } else { "stopping" };
    };
    if h["remoteControlProtocol"] != 1 || !h["remoteEnabled"].is_boolean() {
        return "waiting_restart";
    }
    match (enabled, h["remoteEnabled"].as_bool()) {
        (true, Some(true)) => "running",
        (false, Some(false)) => "stopped",
        (true, _) => "starting",
        (false, _) => "stopping",
    }
}

/// Only an authenticated control reply can introduce an external agent. A slow
/// RPC may retain its previously verified identity, but every observation still
/// checks liveness, current user, creation time and executable independently.
fn existing_agent(
    helper: Option<&serde_json::Value>,
    previous: Option<&maintenance::ProcessIdentity>,
    agent: &Path,
    generation: Option<&str>,
    now: u64,
    capture: impl FnOnce(u32) -> Result<maintenance::ProcessIdentity>,
) -> Option<maintenance::ProcessIdentity> {
    let generation = generation.filter(|g| !g.is_empty())?;
    let (pid, created) = if let Some(helper) = helper {
        let runtime = &helper["helperRuntime"];
        if helper["protocol"] != 1
            || runtime["generation"].as_str() != Some(generation)
            || !crate::connection::fresh(helper["updatedAt"].as_u64().unwrap_or(0), now)
        {
            return None;
        }
        let pid = runtime["pid"].as_u64().and_then(|pid| u32::try_from(pid).ok())
            .filter(|pid| *pid != 0)?;
        let claimed = &runtime["processIdentity"];
        let created = claimed["createdAt"].as_u64().filter(|created| *created != 0)?;
        if claimed["pid"].as_u64() != Some(u64::from(pid)) {
            return None;
        }
        (pid, created)
    } else {
        // This value lives only in this supervisor; no on-disk PID is adopted.
        let previous = previous.filter(|p| p.executable == agent)?;
        (previous.pid, previous.created_at)
    };
    let observed = capture(pid).ok()?;
    (observed.pid == pid && observed.created_at == created && observed.executable == agent)
        .then_some(observed)
}

/// Read authenticated owner identity and remote gates without sampling native
/// idle. A full status scan would compete with the empty native coordinator
/// for installation admission; this heartbeat never consumes that idle proof.
fn helper_status(state: &Path) -> Result<serde_json::Value> {
    use std::io::{Read, Write};
    let path = state.join("control.json");
    storage::unredirected(&path)?;
    anyhow::ensure!(
        std::fs::metadata(&path)?.len() <= 4096,
        "Invalid control endpoint"
    );
    let endpoint: serde_json::Value = storage::read(&path)?;
    anyhow::ensure!(endpoint["protocol"] == 1, "Unsupported control protocol");
    let port = endpoint["port"]
        .as_u64()
        .filter(|n| *n > 0 && *n <= 65535)
        .context("Invalid control port")? as u16;
    let token = endpoint["token"]
        .as_str()
        .filter(|s| s.len() == 64 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .context("Invalid control authentication")?;
    let mut socket = std::net::TcpStream::connect_timeout(
        &([127, 0, 0, 1], port).into(),
        Duration::from_millis(250),
    )?;
    socket.set_read_timeout(Some(Duration::from_millis(500)))?;
    socket.set_write_timeout(Some(Duration::from_millis(500)))?;
    let request =
        serde_json::to_vec(&serde_json::json!({"token":token,"method":"helper/health","params":{}}))?;
    socket.write_all(&(request.len() as u32).to_be_bytes())?;
    socket.write_all(&request)?;
    let mut size = [0; 4];
    socket.read_exact(&mut size)?;
    let size = u32::from_be_bytes(size) as usize;
    anyhow::ensure!(size <= 1024 * 1024, "Control response exceeds limit");
    let mut bytes = vec![0; size];
    socket.read_exact(&mut bytes)?;
    let reply: serde_json::Value = serde_json::from_slice(&bytes)?;
    anyhow::ensure!(reply.get("error").is_none(), "Local helper status failed");
    reply
        .get("result")
        .cloned()
        .context("Invalid helper status")
}

fn agent_command(agent: &Path, state: &Path) -> Result<Command> {
    let mut c = Command::new(agent);
    c.arg("run")
        .arg("--supervised")
        .arg("--state")
        .arg(state)
        .env_remove(upgrade::local::CHECKPOINT_ENV)
        .env_remove(upgrade::local::MODE_ENV)
        .env_remove(upgrade::local::OPERATION_ENV)
        .env_remove(upgrade::local::STARTUP_OPERATION_ENV)
        .env("LOCALAPPDATA", storage::local_app_data()?)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    process::hidden(&mut c);
    Ok(c)
}
fn agent_startup_command(
    agent: &Path,
    state: &Path,
    request: Option<&upgrade::local::StartupEnvironment>,
) -> Result<Command> {
    let mut command = agent_command(agent, state)?;
    if let Some(request) = request {
        request.apply_if_pending(state, &mut command)?;
    }
    Ok(command)
}
fn tray_command(agent: &Path, state: &Path) -> Result<Command> {
    #[cfg(target_os = "macos")]
    return crate::macos::open_manager(state, true);
    #[cfg(not(target_os = "macos"))]
    {
    let bin = agent.parent().context("Missing installed directory")?;
    let mut ui = Command::new(crate::launcher::verified_exe(bin, "pocket-desktop.exe")?);
    ui.arg("--state").arg(state).arg("--background");
    process::hidden(&mut ui);
    Ok(ui)
    }
}

struct TrayStartup {
    attempts: u32,
    retry_at: Instant,
    dispatched: bool,
    failure: Option<startup_failure::LaunchFailure>,
}
impl TrayStartup {
    const MAX_ATTEMPTS: u32 = 3;

    fn new(now: Instant) -> Self {
        Self {
            attempts: 0,
            retry_at: now,
            dispatched: false,
            failure: None,
        }
    }
    fn poll(
        &mut self,
        now: Instant,
        generation: Option<String>,
        verify: impl FnOnce() -> Result<Command>,
        spawn: impl FnOnce(&mut Command) -> std::io::Result<()>,
    ) {
        if self.dispatched || self.attempts >= Self::MAX_ATTEMPTS || now < self.retry_at {
            return;
        }
        self.attempts += 1;
        let failure = match verify() {
            Ok(mut ui) => spawn(&mut ui).err().map(|e| {
                (
                    startup_failure::LaunchFailureCode::TraySpawnFailed,
                    anyhow::Error::from(e),
                )
            }),
            Err(e) => Some((
                startup_failure::LaunchFailureCode::TrayVerificationFailed,
                e,
            )),
        };
        if let Some((code, error)) = failure {
            self.failure = Some(startup_failure::LaunchFailure::new(
                code,
                uuid::Uuid::new_v4().to_string(),
                generation,
                error.as_ref(),
                self.attempts < Self::MAX_ATTEMPTS,
            ));
            // At most three attempts, separated by five then ten seconds. A
            // tray failure never returns out of the background ownership loop.
            self.retry_at = now + Duration::from_secs(5 * u64::from(self.attempts));
        } else {
            self.dispatched = true; // Process creation only, not UI readiness.
            self.failure = None;
        }
    }
}

fn spawn_agent(
    command: &mut Command,
    status: &mut Status,
    operation_id: &str,
    generation: Option<String>,
) -> std::io::Result<Child> {
    match command.spawn() {
        Ok(child) => {
            status.helper_spawn_failure = None;
            Ok(child)
        }
        Err(error) => {
            status.helper_spawn_failure = Some(startup_failure::LaunchFailure::new(
                startup_failure::LaunchFailureCode::HelperSpawnFailed,
                operation_id.into(),
                generation,
                &error,
                true,
            ));
            Err(error)
        }
    }
}
fn cold_start_unconfirmed(state: &Path, generation: Option<&str>) -> bool {
    crate::updates::read_status(state).is_ok_and(|s|s.phase == "cold_starting"
        && s.generation.as_deref() == generation)
}

pub fn run(state: &Path, agent: &Path, owner_directory: Option<PathBuf>) -> Result<()> {
    storage::plain(state)?;
    storage::plain(agent)?;
    for name in [
        "config.json",
        "agent.lock",
        "control.json",
        "desktop/desired.json",
        "desktop/supervisor.json",
        "desktop/supervisor.lock",
    ] {
        storage::unredirected(&state.join(name))?;
    }
    if !state.join("config.json").is_file() {
        anyhow::bail!("Existing initialized state required")
    }
    let control = storage::control(state);
    storage::private_dir(&control)?;
    let installed_owner = owner_directory.is_none();
    let owner = owner_directory.unwrap_or(storage::local_app_data()?.join("CodexPocket/control"));
    storage::private_dir(&owner)?;
    let _user = Lock::acquire(&owner.join("supervisor.lock"))?;
    let _state = Lock::acquire(&control.join("supervisor.lock"))?;
    // During an explicit cold start, launch only the selected generation.
    // Live handoff has its own checkpoint and rollback ownership protocol.
    let cold_candidate = if crate::updates::read_status(state).ok().is_some_and(|s|
        s.phase == "cold_starting") {
        let root = owner.parent().context("Installation root missing")?;
        let (selected, selected_state) = crate::launcher::resolve_release(root)?;
        anyhow::ensure!(Some(selected.as_path()) == agent.parent() && selected_state == state,
            "Supervisor installation changed before cold startup");
        true
    } else { false };
    // Automatic updates survive quitting the optional management window.
    // Invalid/unconfigured installations retain a functional supervisor.
    let updates = crate::update_worker::Worker::start(agent,state).ok();
    // The supervisor owns optional tray startup, including for stable launchers
    // from earlier installations. It cannot gate local control or ownership.
    let mut tray = installed_owner.then(|| TrayStartup::new(Instant::now()));
    // Never put the agent (and possible native runtime descendants) into a
    // kill-on-close job. Supervised agents pause ingress, not native work.
    let mut child: Option<Child> = None;
    let mut status = Status {
        phase: "stopped".into(),
        pid: std::process::id(),
        runtime: crate::installation::RuntimeStamp::current(),
        maintenance_protocol: maintenance::PROTOCOL,
        ..Default::default()
    };
    let mut retry = Instant::now();
    let mut started = Instant::now();
    let mut connectivity = crate::connectivity::ConnectivityManager::new(
        storage::control(state).join("connectivity"),
        agent
            .parent()
            .context("Missing tools directory")?
            .to_owned(),
    )?;
    let mut published: Option<String> = None;
    let mut route_retry = Instant::now();
    let mut maintenance = maintenance::Gate::default();
    let mut startup_attempt: Option<startup_failure::Attempt> = None;
    let agent_generation = agent
        .parent()
        .and_then(|p| crate::installation::generation(p).ok());
    let handoff_environment = upgrade::local::StartupEnvironment::from_env()?;
    let mut startup_context_failed = false;
    let mut native_entry_retry = Instant::now();
    loop {
        if !cfg!(target_os = "macos") && Instant::now() >= native_entry_retry {
            if let Some(root)=agent.parent().and_then(Path::parent).and_then(Path::parent) {
                if storage::local_app_data().is_ok_and(|local|root==local.join("CodexPocket"))
                    && crate::launcher::resolve_release(root).is_ok_and(|(bin,s)|Some(bin.as_path())==agent.parent()&&s==state) {
                    status.native_entry_ready=Some(crate::native_entry::reconcile(root).is_ok());
                }
            }
            // A busy installer is the usual reason this fails, and it is over in a moment; an update
            // waits on this flag before it calls the new background verified.
            native_entry_retry=Instant::now()+Duration::from_secs(if status.native_entry_ready==Some(false) {3} else {30});
        }
        let enabled = storage::desired(state);
        if let Some(failure) = startup_attempt.as_ref().and_then(|a| a.read(state)) {
            status.startup_failure = Some(failure);
        }
        if let Some(c) = child.as_mut() {
            if let Some(exit) = c.try_wait()? {
                status.last_exit = exit.code();
                child = None;
                if cold_candidate && cold_start_unconfirmed(state, agent_generation.as_deref()) {
                    // Exit naturally; the installer can restore the previous
                    // program only once all three owner locks are free.
                    return Ok(());
                }
                if started.elapsed() > Duration::from_secs(60) {
                    status.failures = 0
                };
                retry =
                    Instant::now() + Duration::from_secs(policy::restart_delay(status.failures));
                status.failures = status.failures.saturating_add(1);
                status.phase = "restarting".into();
            }
        }
        // A previous supervisor may have exited while its agent kept serving.
        // Observe it before attempting another spawn; never manufacture a Child
        // or pass this PID into maintenance's parent/child ownership protocol.
        let external_health = if child.is_none() { helper_status(state).ok() } else { None };
        status.external_agent = if child.is_none() {
            existing_agent(
                external_health.as_ref(), status.external_agent.as_ref(), agent,
                agent_generation.as_deref(), storage::now(), maintenance::ProcessIdentity::capture,
            )
        } else { None };
        if let Some(external) = status.external_agent.as_ref() {
            status.phase = remote_phase(enabled, external_health.as_ref(), external.pid, storage::now()).into();
            status.failures = 0;
            status.startup_failure = None;
            status.helper_spawn_failure = None;
            startup_attempt = None;
            // No stale crash backoff after the observed agent subsequently exits.
            retry = Instant::now();
        }
        // Maintenance retains the live Child and both supervisor locks until
        // exact ownership and the flushed checkpoint prove its natural exit.
        maintenance.poll(
            state,
            status.runtime.generation.as_deref(),
            child.as_ref().map(Child::id),
        );
        if let Some(worker)=updates.as_ref(){
            // A live external helper still permits update polling. The update
            // coordinator must establish its own real process/lock ownership.
            worker.permit((child.is_some() || status.external_agent.is_some()) && !maintenance.blocks_respawn()
                && !startup_context_failed && upgrade::local::routes_may_reconcile(state));
        }
        // The released journal is already fsynced and the exact child is Gone.
        // Return naturally so Drop releases both locks; never kill descendants.
        if child.is_none() && maintenance.release_ready() {
            return Ok(());
        }
        // Keep local control and broker alive even with phone ingress disabled.
        if status.respawn_ready(&maintenance, child.is_some(), Instant::now() >= retry) {
            match agent_startup_command(agent, state, handoff_environment.as_ref()) {
                Ok(mut c) => {
                    startup_context_failed = false;
                    let operation_id = uuid::Uuid::new_v4().to_string();
                    c.env(upgrade::local::STARTUP_OPERATION_ENV, &operation_id)
                        .stderr(Stdio::piped());
                    startup_attempt = None;
                    match spawn_agent(&mut c, &mut status, &operation_id, agent_generation.clone()) {
                        Ok(mut owned) => {
                            startup_attempt = Some(startup_failure::Attempt::new(
                                operation_id,
                                owned.id(),
                                agent_generation.clone(),
                                owned.stderr.take(),
                            ));
                            started = Instant::now();
                            child = Some(owned);
                            status.phase = if enabled { "starting" } else { "stopping" }.into();
                        }
                        Err(_) => {
                            if cold_candidate && cold_start_unconfirmed(state, agent_generation.as_deref()) { return Ok(()) }
                            retry = Instant::now()
                                + Duration::from_secs(policy::restart_delay(status.failures));
                            status.failures = status.failures.saturating_add(1);
                            status.phase = "restarting".into();
                        }
                    }
                }
                Err(_) => {
                    startup_context_failed = true;
                    status.phase = "waiting_restart".into();
                    retry = Instant::now() + Duration::from_secs(1);
                }
            }
        }
        if let Some(c) = child.as_ref() {
            let helper = helper_status(state).ok();
            status.phase = remote_phase(enabled, helper.as_ref(), c.id(), storage::now()).into();
            if matches!(status.phase.as_str(), "running" | "stopped") {
                status.startup_failure = None;
            }
        }
        if maintenance.blocks_respawn() && child.is_none() {
            status.phase = "maintenance".into();
        }
        status.maintenance = maintenance.journal.clone();
        status.maintenance_error = maintenance.error;
        // Corrupt upgrade diagnostics must not drop supervisor ownership while
        // a live agent/native task remains. Surface the failure in the heartbeat.
        match upgrade::read_status(state) {
            Ok(value) => {
                status.upgrade = value;
                status.upgrade_error = None;
            }
            Err(_) => {
                status.upgrade = None;
                status.upgrade_error = Some(upgrade::Failure::JournalInvalid);
            }
        }
        if startup_context_failed {
            status.upgrade_error = Some(upgrade::Failure::StartupContextInvalid);
        }
        if let Some(tray) = tray.as_mut() {
            // Maintenance must not dispatch even an optional UI; keep the
            // pending attempt for when the coordinator releases ownership.
            if !maintenance.blocks_respawn() && !startup_context_failed {
                tray.poll(
                    Instant::now(),
                    agent_generation.clone(),
                    || tray_command(agent, state),
                    |ui| ui.spawn().map(|_| ()),
                );
            }
            status.tray_startup_attempts = tray.attempts;
            status.tray_startup_failure = tray.failure.clone();
        }
        status.child_pid = child.as_ref().map(Child::id);
        status.updated_at = storage::now();
        storage::atomic(&control.join("supervisor.json"), &status)?;
        // Do not republish routes or reconcile/spawn connectivity helpers while
        // the coordinator owns maintenance or ownership evidence is uncertain.
        if !maintenance.blocks_respawn()
            && !startup_context_failed
            && upgrade::local::routes_may_reconcile(state)
        {
            if !enabled {
                let mut request: crate::connectivity::ConnectivityRequest =
                    storage::read(&control.join("connectivity/desired.json")).unwrap_or_default();
                if request.enabled {
                    request.enabled = false;
                    let _ = connectivity.configure(request);
                }
            }
            let _ = connectivity.reconcile();
            if Instant::now() >= route_retry {
                let tunnel = connectivity.status();
                let endpoint = advertised_endpoint(&tunnel);
                let signature = endpoint.clone().unwrap_or_default();
                if published.as_ref() != Some(&signature) {
                    if publish_tunnel_route(state, agent, endpoint.as_deref()).is_ok() {
                        published = Some(signature);
                    }
                }
                route_retry = Instant::now() + Duration::from_secs(5);
            }
        }
        thread::sleep(Duration::from_secs(1));
    }
}

fn publish_tunnel_route(state: &Path, agent: &Path, base: Option<&str>) -> Result<()> {
    let _guard = storage::Lock::acquire(&storage::control(state).join("routes.lock"))?;
    let report = process::agent(agent, state, "routes/read", &[])?;
    let config: serde_json::Value = storage::read(&state.join("config.json"))?;
    let room = config["room"].as_str().unwrap_or("");
    let prefs = updated_tunnel_preferences(report["routePreferences"].clone(), base, room)?;
    if prefs == report["routePreferences"] {
        return Ok(());
    }
    let file = tempfile::NamedTempFile::new_in(storage::control(state))?;
    storage::atomic(file.path(), &prefs)?;
    process::agent(
        agent,
        state,
        "routes/configure",
        &["--config", &file.path().to_string_lossy()],
    )?;
    Ok(())
}
fn advertised_endpoint(status: &crate::connectivity::ConnectivityStatus) -> Option<String> {
    if status.enabled && status.phase == "tunnel_connected" {
        status.public_url.clone()
    } else {
        None
    }
}
fn updated_tunnel_preferences(
    mut prefs: serde_json::Value,
    base: Option<&str>,
    room: &str,
) -> Result<serde_json::Value> {
    let routes = prefs["routes"]
        .as_array_mut()
        .context("Route preferences unavailable")?;
    routes.retain(|r| r["id"] != "pocket-cloudflare");
    if let Some(base) = base {
        if room.is_empty()
            || !room
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || b"_-".contains(&c))
        {
            anyhow::bail!("Invalid room")
        }
        let mut url = url::Url::parse(base)?;
        if url.scheme() != "wss"
            || url.host_str().is_none()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.query().is_some()
            || url.fragment().is_some()
        {
            anyhow::bail!("Invalid tunnel URL")
        }
        url.set_path(&format!("/v1/tunnel/{room}/phone"));
        routes.push(serde_json::json!({"id":"pocket-cloudflare","kind":"cloudflare","url":url.as_str(),"priority":20}));
    }
    Ok(prefs)
}
#[cfg(test)]
#[path = "../tests/supervisor_startup/unit.rs"]
mod startup_tests;
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn external_agent_fixture() -> (maintenance::ProcessIdentity, String, serde_json::Value) {
        let identity = maintenance::ProcessIdentity {
            pid: 160036,
            created_at: 123456,
            executable: std::env::temp_dir().join("pocket-fixture/bin/pocket-agent.exe"),
        };
        let generation = "a".repeat(64);
        let health = json!({
            "protocol": 1, "updatedAt": 100,
            "remoteControlProtocol": 1, "remoteEnabled": true,
            "helperRuntime": {
                "pid": identity.pid, "generation": generation,
                "processIdentity": {"pid": identity.pid, "createdAt": identity.created_at}
            }
        });
        (identity, generation, health)
    }

    #[test]
    fn external_agent_prevents_duplicate_spawn_without_claiming_a_child() {
        let (identity, generation, mut health) = external_agent_fixture();
        let gate = maintenance::Gate::default();
        let mut status = Status::default();
        // A restarted supervisor has no Child even though the old agent serves
        // this state's authenticated control endpoint on every heartbeat.
        for enabled in [true, true, false, false] {
            health["remoteEnabled"] = json!(enabled);
            status.external_agent = existing_agent(
                Some(&health), None, &identity.executable, Some(&generation), 100,
                |pid| { assert_eq!(pid, identity.pid); Ok(identity.clone()) },
            );
            assert!(!status.respawn_ready(&gate, false, true));
            assert_eq!(remote_phase(enabled, Some(&health), identity.pid, 100),
                if enabled { "running" } else { "stopped" });
            let wire = serde_json::to_value(&status).unwrap();
            assert!(wire["childPid"].is_null());
            assert_eq!(wire["externalAgent"], json!(identity));
        }
    }

    #[test]
    fn external_agent_disappearance_restores_normal_respawn() {
        let (identity, generation, health) = external_agent_fixture();
        let gate = maintenance::Gate::default();
        let mut status = Status::default();
        status.external_agent = existing_agent(
            Some(&health), None, &identity.executable, Some(&generation), 100,
            |_| Ok(identity.clone()),
        );
        assert!(!status.respawn_ready(&gate, false, true));
        // Even a fresh reply cannot retain an owner which has since exited.
        status.external_agent = existing_agent(
            Some(&health), None, &identity.executable, Some(&generation), 100,
            |_| anyhow::bail!("Process is no longer running"),
        );
        assert!(status.external_agent.is_none());
        assert!(status.respawn_ready(&gate, false, true));
        assert!(!status.respawn_ready(&gate, false, false));
        assert!(!status.respawn_ready(&gate, true, true));
        status.external_agent = existing_agent(
            None, None, &identity.executable, Some(&generation), 100,
            |_| panic!("Missing authenticated health must not use a cached PID"),
        );
        assert!(status.respawn_ready(&gate, false, true));
    }

    #[test]
    fn external_agent_health_timeout_does_not_respawn_a_verified_live_owner() {
        let (identity, generation, health) = external_agent_fixture();
        let gate = maintenance::Gate::default();
        let previous = existing_agent(
            Some(&health), None, &identity.executable, Some(&generation), 100,
            |_| Ok(identity.clone()),
        ).unwrap();
        let mut status = Status::default();
        status.external_agent = existing_agent(
            None, Some(&previous), &identity.executable, Some(&generation), 120,
            |_| Ok(identity.clone()),
        );
        assert!(!status.respawn_ready(&gate, false, true));
        assert_eq!(remote_phase(true, None, identity.pid, 120), "starting");
        // Process disappearance, rather than a slow RPC, releases this guard.
        status.external_agent = existing_agent(
            None, Some(&previous), &identity.executable, Some(&generation), 121,
            |_| anyhow::bail!("Process is no longer running"),
        );
        assert!(status.respawn_ready(&gate, false, true));
        assert!(existing_agent(
            None, Some(&previous), &identity.executable, Some(&generation), 121,
            |_| Ok(maintenance::ProcessIdentity { created_at: identity.created_at + 1, ..identity.clone() }),
        ).is_none());
    }

    #[test]
    fn external_agent_rejects_stale_foreign_and_reused_identities() {
        let (identity, generation, health) = external_agent_fixture();
        for (pointer, value) in [
            ("/protocol", json!(2)),
            ("/updatedAt", json!(89)),
            ("/updatedAt", json!(103)),
            ("/helperRuntime/generation", json!("b".repeat(64))),
            ("/helperRuntime/pid", json!(0)),
            ("/helperRuntime/pid", json!(u64::from(u32::MAX) + 1)),
            ("/helperRuntime/processIdentity/pid", json!(160037)),
            ("/helperRuntime/processIdentity/createdAt", json!(null)),
            ("/helperRuntime/processIdentity/createdAt", json!(0)),
            ("/helperRuntime/processIdentity/createdAt", json!(123457)),
        ] {
            let mut invalid = health.clone();
            *invalid.pointer_mut(pointer).unwrap() = value;
            assert!(existing_agent(
                Some(&invalid), None, &identity.executable, Some(&generation), 100,
                |_| Ok(identity.clone()),
            ).is_none(), "{pointer}: {invalid}");
        }
        for observed in [
            maintenance::ProcessIdentity { pid: identity.pid + 1, ..identity.clone() },
            maintenance::ProcessIdentity { created_at: identity.created_at + 1, ..identity.clone() },
            maintenance::ProcessIdentity {
                executable: identity.executable.with_file_name("foreign-agent.exe"),
                ..identity.clone()
            },
        ] {
            assert!(existing_agent(
                Some(&health), None, &identity.executable, Some(&generation), 100,
                |_| Ok(observed),
            ).is_none());
        }
        assert!(existing_agent(
            Some(&health), None, &identity.executable, Some(&generation), 100,
            |_| anyhow::bail!("Process does not belong to current user"),
        ).is_none());
        assert!(existing_agent(
            Some(&health), None, &identity.executable, None, 100,
            |_| Ok(identity.clone()),
        ).is_none());
    }

    #[test]
    fn legacy_supervisor_status_has_no_maintenance_claim() {
        let status:Status=serde_json::from_value(json!({"phase":"running","pid":1,"childPid":2,"updatedAt":100,"failures":0,"lastExit":null})).unwrap();
        assert!(status.maintenance.is_none());
        assert!(status.maintenance_error.is_none());
        assert!(status.external_agent.is_none());
        let heartbeat = serde_json::to_value(Status {
            maintenance_error: Some(maintenance::Failure::IdentityUnavailable),
            ..status
        })
        .unwrap();
        assert_eq!(heartbeat["maintenanceError"], "identity_unavailable");
        assert_eq!(heartbeat["childPid"], 2);
    }
    #[test]
    fn remote_gate_confirms_pause_without_terminating_agent() {
        let helper = json!({"helperRuntime":{"pid":42},"updatedAt":100,"remoteControlProtocol":1,"remoteEnabled":false});
        assert_eq!(remote_phase(false, Some(&helper), 42, 100), "stopped");
        assert_eq!(remote_phase(true, Some(&helper), 42, 100), "starting");
        let mut active = helper.clone();
        active["remoteEnabled"] = json!(true);
        assert_eq!(remote_phase(false, Some(&active), 42, 100), "stopping");
        assert_eq!(remote_phase(true, Some(&active), 42, 100), "running");
    }
    #[test]
    fn remote_gate_missing_stale_or_wrong_process_cannot_confirm_stop() {
        let legacy = json!({"helperRuntime":{"pid":42},"updatedAt":100,"connected":false});
        assert_eq!(
            remote_phase(false, Some(&legacy), 42, 100),
            "waiting_restart"
        );
        assert_eq!(remote_phase(false, None, 42, 100), "stopping");
        let helper = json!({"helperRuntime":{"pid":42},"updatedAt":100,"remoteControlProtocol":1,"remoteEnabled":false});
        assert_eq!(remote_phase(false, Some(&helper), 42, 120), "stopping");
        assert_eq!(remote_phase(false, Some(&helper), 99, 100), "stopping");
    }
    #[test]
    fn agent_is_supervised_without_phone_network_flag_value() {
        let state = crate::test_support::tempdir();
        let command = agent_command(&state.path().join("fixture.exe"), state.path()).unwrap();
        let args: Vec<_> = command
            .get_args()
            .map(|a| a.to_string_lossy().into_owned())
            .collect();
        assert_eq!(&args[..3], ["run", "--supervised", "--state"]);
    }
    #[test]
    fn normal_agent_command_explicitly_scrubs_predecessor_environment() {
        let dir = crate::test_support::tempdir();
        let command = agent_command(&dir.path().join("fixture.exe"), dir.path()).unwrap();
        for key in [
            upgrade::local::CHECKPOINT_ENV,
            upgrade::local::MODE_ENV,
            upgrade::local::OPERATION_ENV,
            "POCKET_AGENT_STARTUP_OPERATION_ID",
        ] {
            assert!(
                command
                    .get_envs()
                    .any(|(name, value)| name == key && value.is_none()),
                "{key}"
            );
        }
    }
    #[cfg(windows)]
    #[test]
    fn successor_env_is_one_adoption_request_not_a_respawn_template() {
        let dir = crate::test_support::tempdir();
        storage::private_dir(dir.path()).unwrap();
        storage::private_dir(&dir.path().join("handoff")).unwrap();
        let id = uuid::Uuid::new_v4().to_string();
        let cp = serde_json::json!({"id":uuid::Uuid::new_v4().to_string(),"generation":uuid::Uuid::new_v4().to_string(),"hash":"a".repeat(64)});
        let mut record = serde_json::json!({"protocol":1,"generation":cp["generation"],"recoveryCheckpoint":cp,"operations":{id.clone():{"receipt":{"protocol":1,"id":id,"generation":cp["generation"],"phase":"released","safeToExit":true,"nativeTasksPreserved":true,"remoteEnabled":false,"acceptingWrites":false,"unconfirmedWrites":0,"blockers":[],"checkpoint":cp,"shutdownRequested":true},"priorRemote":false,"releaseInput":cp}}});
        storage::atomic(&dir.path().join("handoff/state.json"), &record).unwrap();
        let request = upgrade::local::StartupEnvironment::parse(
            Some(&cp.to_string()),
            Some("rollback"),
            Some(&id),
        )
        .unwrap()
        .unwrap();
        let agent = dir.path().join("fixture.exe");
        let command = agent_startup_command(&agent, dir.path(), Some(&request)).unwrap();
        assert!(command
            .get_envs()
            .any(|(key, value)| key == upgrade::local::CHECKPOINT_ENV && value.is_some()));
        // Agent commits adoption, then exits before supervisor saw a health frame.
        record["generation"] = serde_json::json!(uuid::Uuid::new_v4().to_string());
        storage::atomic(&dir.path().join("handoff/state.json"), &record).unwrap();
        let command = agent_startup_command(&agent, dir.path(), Some(&request)).unwrap();
        for key in [
            upgrade::local::CHECKPOINT_ENV,
            upgrade::local::MODE_ENV,
            upgrade::local::OPERATION_ENV,
            upgrade::local::STARTUP_OPERATION_ENV,
        ] {
            assert!(command.get_envs().any(|(k, v)| k == key && v.is_none()));
        }
        std::fs::write(dir.path().join("handoff/state.json"), b"{broken").unwrap();
        assert!(agent_startup_command(&agent, dir.path(), Some(&request)).is_err());
    }
    #[test]
    fn supervisor_heartbeat_leaves_empty_native_admission_available() {
        use std::io::{Read, Write};
        use pocket_core::admission::Installation;
        let state = crate::test_support::tempdir();
        let root = state.path().join("installation");
        storage::private_dir(&root).unwrap();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let token = "b".repeat(64);
        storage::atomic(&state.path().join("control.json"),
            &json!({"protocol":1,"port":listener.local_addr().unwrap().port(),"token":token})).unwrap();
        let (release, wait_release) = std::sync::mpsc::channel();
        let held_root = root.clone();
        let worker = thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            let mut size = [0; 4];
            socket.read_exact(&mut size).unwrap();
            let mut bytes = vec![0; u32::from_be_bytes(size) as usize];
            socket.read_exact(&mut bytes).unwrap();
            let request: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
            assert_eq!(request["token"], token);
            assert_eq!(request["params"], json!({}));
            if request["method"] == "status" {
                // A full empty lifecycle scan retains this exact installation
                // lock while its OS inventory is in flight, even after the
                // heartbeat's short socket deadline expires.
                let _scan = Installation::open(&held_root).unwrap().update().unwrap();
                wait_release.recv_timeout(Duration::from_secs(3)).unwrap();
            } else {
                assert_eq!(request["method"], "helper/health");
                let bytes = serde_json::to_vec(&json!({"result":{
                    "helperRuntime":{"pid":42},"updatedAt":100,
                    "remoteControlProtocol":1,"remoteEnabled":false
                }})).unwrap();
                socket.write_all(&(bytes.len() as u32).to_be_bytes()).unwrap();
                socket.write_all(&bytes).unwrap();
            }
        });
        let status = helper_status(state.path());
        let admission_available = Installation::open(&root).unwrap().update().is_ok();
        let _ = release.send(());
        worker.join().unwrap();
        assert!(status.is_ok(), "heartbeat waited for native scan: {status:?}; admission available={admission_available}");
        let status = status.unwrap();
        assert!(admission_available, "supervisor heartbeat blocked the empty native coordinator");
        assert!(status.get("lifecycle").is_none(), "owner heartbeat must not claim native idle");
        assert_eq!(remote_phase(false, Some(&status), 42, 100), "stopped");
    }
    #[test]
    fn remote_status_uses_authenticated_control_and_does_not_dispatch_model_rpc() {
        use std::io::{Read, Write};
        let state = crate::test_support::tempdir();
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let token = "a".repeat(64);
        storage::atomic(
            &state.path().join("control.json"),
            &json!({"protocol":1,"port":listener.local_addr().unwrap().port(),"token":token}),
        )
        .unwrap();
        let worker = thread::spawn(move || {
            let (mut socket, _) = listener.accept().unwrap();
            let mut size = [0; 4];
            socket.read_exact(&mut size).unwrap();
            let mut bytes = vec![0; u32::from_be_bytes(size) as usize];
            socket.read_exact(&mut bytes).unwrap();
            let request: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
            assert_eq!(request["token"], token);
            assert_eq!(request["method"], "helper/health");
            let result = json!({"result":{"helperRuntime":{"pid":42},"updatedAt":100,"remoteControlProtocol":1,"remoteEnabled":false}});
            let bytes = serde_json::to_vec(&result).unwrap();
            socket
                .write_all(&(bytes.len() as u32).to_be_bytes())
                .unwrap();
            socket.write_all(&bytes).unwrap();
        });
        let status = helper_status(state.path()).unwrap();
        worker.join().unwrap();
        assert_eq!(remote_phase(false, Some(&status), 42, 100), "stopped");
    }
    #[test]
    fn remote_gate_wrong_protocol_or_non_boolean_cannot_confirm_stop() {
        let mut helper = json!({"helperRuntime":{"pid":42},"updatedAt":100,"remoteControlProtocol":2,"remoteEnabled":false});
        assert_eq!(
            remote_phase(false, Some(&helper), 42, 100),
            "waiting_restart"
        );
        helper["remoteControlProtocol"] = json!(1);
        helper["remoteEnabled"] = json!("false");
        assert_eq!(
            remote_phase(false, Some(&helper), 42, 100),
            "waiting_restart"
        );
    }
    #[test]
    fn fixed_hostname_is_not_advertised_before_registration() {
        let mut status = crate::connectivity::ConnectivityStatus {
            enabled: true,
            phase: "starting".into(),
            public_url: Some("wss://fixture.example".into()),
            ..Default::default()
        };
        assert!(advertised_endpoint(&status).is_none());
        status.phase = "tunnel_connected".into();
        assert!(advertised_endpoint(&status).is_some());
        status.enabled = false;
        assert!(advertised_endpoint(&status).is_none());
    }
    #[test]
    fn tunnel_publication_preserves_lan_and_foreign_routes_and_removes_only_owned_route() {
        let prefs = json!({"policy":"lan","lan":{"bind":"192.168.1.2:17891","mdns":true},"gateway":{"bind":"127.0.0.1:17892"},"routes":[{"id":"custom","kind":"relay","url":"wss://relay.example/v1/tunnel/room/phone","priority":30}]});
        let published =
            updated_tunnel_preferences(prefs.clone(), Some("wss://tunnel.example"), "room")
                .unwrap();
        assert_eq!(
            published["routes"][1]["url"],
            "wss://tunnel.example/v1/tunnel/room/phone"
        );
        assert_eq!(published["lan"], prefs["lan"]);
        assert_eq!(published["policy"], "lan");
        assert_eq!(
            updated_tunnel_preferences(published, None, "room").unwrap(),
            prefs
        );
    }
}
