//! Other coding agents as runtimes. Each runs behind a Runtime Host in its own home, through
//! `pocket-acp-adapter`, and is said only to a connection that declared `agents.v1`: to any
//! other it would look like one more Codex CLI.
use super::*;
use crate::agents::{self, Agent};
use crate::managed_runtime::{Controller, Installation, Registry, SelectedProfile, adapter_filename};
use std::path::Path;

const CATALOGUE_AGE: Duration = Duration::from_secs(30);
const RESTORE_RETRY: Duration = Duration::from_secs(30);
const DEVICES_FILE: &str = "agent-devices.json";

/// Where a start stopped. This, and nothing of the error itself, is what a phone is told.
#[derive(Debug)]
struct Stage(&'static str);
impl std::fmt::Display for Stage {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Agent start stopped at {}", self.0)
    }
}
fn stage<T>(result: Result<T>, name: &'static str) -> Result<T> {
    result.map_err(|error| error.context(Stage(name)))
}
fn held<T>(lock: &std::sync::Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(|e| e.into_inner())
}

#[derive(Default)]
pub(super) struct AgentHosts {
    /// One start or attachment at a time.
    launch: Mutex<()>,
    catalogue: std::sync::Mutex<Option<(std::time::Instant, Arc<Vec<Agent>>)>>,
    /// The runtime ids and config stores that are an agent's, by agent.
    runtimes: std::sync::RwLock<BTreeMap<String, String>>,
    stores: std::sync::RwLock<BTreeMap<String, String>>,
    /// Where each agent's last start stopped.
    failures: std::sync::Mutex<BTreeMap<String, &'static str>>,
    retry: std::sync::Mutex<BTreeMap<String, std::time::Instant>>,
    /// Devices whose last hello declared agents: the ones woken for an agent's conversation.
    devices: std::sync::Mutex<BTreeSet<String>>,
    #[cfg(test)]
    pub(super) path: std::sync::Mutex<Option<PathBuf>>,
}
impl AgentHosts {
    pub(super) fn open(state: &Path) -> Self {
        let devices = storage::read_physical(&state.join(DEVICES_FILE), 256 * 1024).ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
        Self { devices: std::sync::Mutex::new(devices), ..Self::default() }
    }
    pub(super) fn runtime(&self, id: &str) -> bool {
        self.runtimes.read().unwrap_or_else(|e| e.into_inner()).contains_key(id)
    }
    fn store(&self, store: &str) -> bool {
        self.stores.read().unwrap_or_else(|e| e.into_inner()).contains_key(store)
    }
    fn known(&self, runtime: Option<&str>, store: &str, agent: &str) {
        if let Some(runtime) = runtime && !self.runtime(runtime) {
            self.runtimes.write().unwrap_or_else(|e| e.into_inner()).insert(runtime.into(), agent.into());
        }
        if !self.store(store) {
            self.stores.write().unwrap_or_else(|e| e.into_inner()).insert(store.into(), agent.into());
        }
    }
    pub(super) fn wakes(&self, device: &str) -> bool {
        held(&self.devices).contains(device)
    }
    fn declared(&self, device: &str, agents: bool, state: &Path) {
        let mut devices = held(&self.devices);
        if if agents { devices.insert(device.into()) } else { devices.remove(device) } {
            let _ = serde_json::to_vec(&*devices).map_err(Into::into).and_then(|bytes| storage::atomic_write(&state.join(DEVICES_FILE), &bytes));
        }
    }
}

impl Broker {
    /// The hello of a connection that said whether it understands agents. What it said is kept
    /// for the device: a push for an agent's conversation goes only where it can be opened.
    pub async fn hello_as(&self, device: &str, agents: bool) -> Value {
        self.agents.declared(device, agents, &self.state_dir);
        self.hello_for(agents).await
    }
    pub(super) fn shown_runtime_values(&self, state: &State, agents: bool) -> Vec<Value> {
        let mut rows = self.public_runtime_values(state);
        if !agents {
            rows.retain(|row| row.get("agent").is_none());
        }
        rows
    }
    /// A notification as one connection is to see it: nothing of an agent's runtime reaches a
    /// connection that did not declare agents.
    pub fn notification_for(&self, mut value: Value, agents: bool) -> Option<Value> {
        if agents {
            return Some(value);
        }
        if value["method"] == "runtimes/changed" {
            if let Some(rows) = value["params"]["data"].as_array_mut() {
                rows.retain(|row| row.get("agent").is_none());
            }
            return Some(value);
        }
        // Links between conversations are said to those that can show them.
        if matches!(value["method"].as_str(), Some("collab/changed" | "team/changed" | "team/templates/changed")) {
            return None;
        }
        let hidden = value["params"]["runtimeId"].as_str().is_some_and(|id| self.agents.runtime(id));
        (!hidden).then_some(value)
    }
    /// What may be asked of an agent's runtime or of its config store. The rest of what the
    /// helper does for a runtime reads Codex's own files, settings and account, or hands the
    /// conversation to Codex Desktop: none of that is an agent's.
    pub(super) fn agent_gate(&self, method: &str, p: &Value, agents: bool) -> Result<()> {
        let unsupported = || Err(classify(anyhow::anyhow!("Not available for an agent"), Code::Unsupported));
        if matches!(method, "agents/list" | "agents/stop" | "agents/history/list" | "agents/history/import") || method.starts_with("collab/") || method.starts_with("team/")
            || (method == "runtime/ensure" && p.get("agent").is_some()) {
            return if agents { Ok(()) } else { unsupported() };
        }
        let named = ["runtimeId", "sourceRuntimeId"].iter().filter_map(|key| p[*key].as_str())
            .any(|id| self.agents.runtime(id) || id.strip_prefix("history:").is_some_and(|store| self.agents.store(store)))
            || ["configStoreId", "sourceConfigStoreId"].iter().filter_map(|key| p[*key].as_str()).any(|store| self.agents.store(store));
        if !named {
            return Ok(());
        }
        let served = match method {
            "codex/request" | "approvals/respond" | "thread/access/read" | "thread/access/cancel" | "thread/settings/read"
            | "thread/context/read" | "thread/permissions/read" | "thread/media/read" | "workspace/list" | "workspace/read"
            | "workspace/image" | "references/list" => p["runtimeId"].as_str().is_some_and(|id| self.agents.runtime(id)),
            // Preparing an unloaded conversation where it already lives; never a move to the desktop.
            "thread/access/update" => p["mode"] == "cli",
            _ => false,
        };
        if agents && served { Ok(()) } else { unsupported() }
    }
    /// Why an agent's adapter refused, where it says: nobody is signed in to the agent, or the
    /// agent itself could not be run. Only the kind is passed on, never the agent's own words.
    pub(super) fn agent_refusal(&self, runtime: &str, error: anyhow::Error) -> anyhow::Error {
        let reason = match error.downcast_ref::<RpcFailure>() {
            Some(RpcFailure::Native(refused)) if self.agents.runtime(runtime) => refused["data"]["reason"].as_str(),
            _ => None,
        };
        match reason {
            Some("auth_required") => classify(error, Code::AgentAuthRequired),
            Some("agent_unavailable") => classify(error, Code::AgentStartFailed),
            _ => error,
        }
    }
    fn agent_search(&self) -> agents::Search {
        #[cfg(test)]
        if let Some(directory) = held(&self.agents.path).clone() {
            return agents::Search::new(Some(directory.as_os_str()), cfg!(windows).then_some(".CMD"), &[]);
        }
        agents::Search::current()
    }
    pub(super) async fn agent_catalogue(&self, refresh: bool) -> Arc<Vec<Agent>> {
        if !refresh && let Some((at, found)) = &*held(&self.agents.catalogue) && at.elapsed() < CATALOGUE_AGE {
            return found.clone();
        }
        let (state, search) = (self.state_dir.clone(), self.agent_search());
        let found = Arc::new(tokio::task::spawn_blocking(move || agents::catalogue(&state, &search)).await.unwrap_or_default());
        *held(&self.agents.catalogue) = Some((std::time::Instant::now(), found.clone()));
        found
    }
    /// The homes agents were started in, each now known by its config store.
    pub(super) fn agent_homes(&self) -> Vec<(String, String, PathBuf, String)> {
        agents::homes(&self.state_dir).into_iter().filter_map(|(agent, name, home)| {
            let store = storage::config_store(&home).ok()?;
            self.agents.known(None, &store, &agent);
            Some((agent, name, home, store))
        }).collect()
    }
    pub(super) async fn agents_list(&self, p: &Value) -> Result<Value> {
        if p.as_object().is_none_or(|o| o.iter().any(|(key, value)| key != "refresh" || !value.is_boolean())) {
            return Err(classify(anyhow::anyhow!("Invalid agent list"), Code::InvalidParams));
        }
        let catalogue = self.agent_catalogue(p["refresh"] == true).await;
        let adapter = Self::agent_adapter().is_some();
        let homes = self.agent_homes();
        let failures = held(&self.agents.failures).clone();
        let state = self.state.lock().await;
        let data: Vec<Value> = catalogue.iter().map(|agent| {
            let runtime = state.runtimes.iter().filter(|(_, r)| r.role.agent() == Some(agent.id.as_str()))
                .max_by_key(|(_, r)| r.rpc.online());
            let online = runtime.is_some_and(|(_, r)| r.rpc.online());
            let store = runtime.map(|(_, r)| r.store.as_str())
                .or_else(|| homes.iter().find(|(id, ..)| *id == agent.id).map(|(.., store)| store.as_str()));
            let failure = failures.get(&agent.id).copied();
            let reason = if online { None } else if agent.command.is_none() { Some("not_installed") }
                else if !adapter { Some("adapter_missing") } else { failure.map(|_| "start_failed") };
            let mut row = json!({"id":agent.id,"name":agent.name,"installed":agent.command.is_some(),"online":online,
                "runtimeId":runtime.map(|(id, _)| id),"configStoreId":store,"reason":reason});
            if reason == Some("start_failed") {
                row["detail"] = json!(failure);
            }
            row
        }).collect();
        Ok(json!({"data":data}))
    }
    /// `{agent}`: stops the agent's Host, and the agent with it, while nothing runs in it. Its
    /// conversations stay where they are and it is started again when one is opened or begun.
    /// A Host with a turn under way refuses and keeps running (`agent_busy`).
    pub(super) async fn agents_stop(&self, p: &Value) -> Result<Value> {
        let id = p["agent"].as_str().filter(|id| crate::agents::valid_id(id) && p.as_object().is_some_and(|o| o.len() == 1))
            .ok_or_else(|| classify(anyhow::anyhow!("Invalid agent"), Code::InvalidParams))?;
        let _serial = self.agents.launch.lock().await;
        self.check_write_fence()?;
        let running = self.state.lock().await.runtimes.values().any(|r| r.rpc.online() && r.role.agent() == Some(id));
        let home = self.agent_homes().into_iter().find(|(agent, ..)| agent == id).map(|(_, _, home, _)| home);
        let (Some(home), true) = (home, running) else { return Ok(json!({"stopped":true})) };
        let adapter = Self::agent_adapter().context("Agent adapter is not installed").map_err(|error| classify(error, Code::AgentAdapterMissing))?;
        let generation = crate::installation::current()["generation"].as_str().context("Installed generation unavailable")?.to_owned();
        let installation = Installation::new(adapter.parent().context("Missing installation")?, generation)?;
        let registry = Registry::existing(self.state_dir.join("managed-runtimes"))?;
        self.stop_agent_with(id, &home, &adapter, &Controller::new(installation, registry)).await
    }
    /// The running Host of `agent`, started where it has to be, and the connection to it.
    async fn agent_rpc(&self, agent: &str) -> Result<(String, String, crate::native::Rpc)> {
        let ready = self.ensure_agent(agent).await?;
        let runtime = ready["runtimeId"].as_str().context("Agent runtime unavailable")?.to_owned();
        let state = self.state.lock().await;
        let r = state.runtimes.get(&runtime).filter(|r| r.rpc.online()).ok_or_else(|| classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline))?;
        Ok((runtime, r.store.clone(), r.rpc.clone()))
    }
    /// What an agent's adapter answered to bringing in its sessions, or why it would not.
    async fn agent_history_call(&self, runtime: &str, rpc: &crate::native::Rpc, method: &str, params: Value) -> Result<Value> {
        match rpc.call(method, params).await {
            Ok(answer) => Ok(answer),
            Err(RpcFailure::Native(refused)) if refused["data"]["reason"] == "unsupported" || refused["code"] == -32601 => {
                Err(classify(anyhow::anyhow!("The agent keeps no sessions that can be brought in"), Code::Unsupported))
            }
            Err(error) => Err(self.agent_refusal(runtime, error.into())),
        }
    }
    /// `method` asked of `agent`'s adapter, with the Host it was asked of. A Host started before this helper was
    /// updated keeps running across the update with the adapter it began with, which knows nothing of bringing sessions
    /// in (`-32601`): that Host is stopped where nothing runs in it and the agent started again, once, with this
    /// installation's adapter. One at work is left alone (`agent_busy`).
    async fn agent_history(&self, agent: &str, method: &str, params: Value) -> Result<(String, String, Value)> {
        let (runtime, store, rpc) = self.agent_rpc(agent).await?;
        match rpc.call(method, params.clone()).await {
            Ok(answer) => return Ok((runtime, store, answer)),
            Err(RpcFailure::Native(refused)) if refused["code"] == -32601 => {}
            Err(RpcFailure::Native(refused)) if refused["data"]["reason"] == "unsupported" => {
                return Err(classify(anyhow::anyhow!("The agent keeps no sessions that can be brought in"), Code::Unsupported));
            }
            Err(error) => return Err(self.agent_refusal(&runtime, error.into())),
        }
        match self.agents_stop(&json!({"agent":agent})).await {
            Ok(_) => {}
            Err(busy) if crate::error::classification(&busy) == Some(Code::AgentBusy) => return Err(busy),
            // A Host that cannot be started anew from here is the one there is, and it has no way to do this.
            Err(_) => return Err(classify(anyhow::anyhow!("The agent keeps no sessions that can be brought in"), Code::Unsupported)),
        }
        let (runtime, store, rpc) = self.agent_rpc(agent).await?;
        let answer = self.agent_history_call(&runtime, &rpc, method, params).await?;
        Ok((runtime, store, answer))
    }
    /// What the computer's own window asks of the sessions agents keep: which agents there are to look through (those
    /// installed, as `agents/list` gives them), a page of one's sessions, and one brought in.
    pub async fn history_local(self: &Arc<Self>, method: &str, p: &Value) -> Result<Value> {
        match method {
            "agents/history/agents" => {
                if p.as_object().is_some_and(|o| !o.is_empty()) {
                    return Err(classify(anyhow::anyhow!("Invalid history request"), Code::InvalidParams));
                }
                let mut listed = self.agents_list(&json!({})).await?;
                if let Some(rows) = listed["data"].as_array_mut() {
                    rows.retain(|row| row["installed"] == true);
                }
                Ok(listed)
            }
            "agents/history/list" => self.agents_history_list(p).await,
            "agents/history/import" => self.agents_history_import(p).await,
            _ => Err(classify(anyhow::anyhow!("Unsupported history request"), Code::Unsupported)),
        }
    }
    /// `{agent, cwd?, cursor?}`: a page of the sessions an agent keeps of its own, begun with Pocket or anywhere
    /// else (`cwd` for those of one folder), newest first. One that is a conversation here already says which
    /// (`threadId`), and, where it is in a team, which team and whose it is there (`team`, `member`).
    pub(super) async fn agents_history_list(&self, p: &Value) -> Result<Value> {
        let invalid = || classify(anyhow::anyhow!("Invalid history request"), Code::InvalidParams);
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "agent" | "cwd" | "cursor")));
        let agent = p["agent"].as_str().filter(|agent| known && crate::agents::valid_id(agent)).ok_or_else(invalid)?;
        let mut params = json!({});
        for key in ["cwd", "cursor"] {
            match &p[key] {
                Value::Null => {}
                Value::String(value) if !value.is_empty() && value.len() <= 4096 && !value.chars().any(char::is_control) => params[key] = json!(value),
                _ => return Err(invalid()),
            }
        }
        let (runtime, store, mut answer) = self.agent_history(agent, "thread/import/list", params).await?;
        for row in answer["data"].as_array_mut().into_iter().flatten() {
            if let Some(place) = row["threadId"].as_str().and_then(|thread| self.teams.place(&store, thread)) {
                row["team"] = place["team"].clone();
                row["member"] = place["member"].clone();
            }
        }
        Ok(json!({"agent":agent,"runtimeId":runtime,"configStoreId":store,"data":answer["data"],"nextCursor":answer["nextCursor"]}))
    }
    /// `{agent, sessionId, cwd, title?, updatedAt?}`: a session the agent keeps, of a conversation begun outside
    /// Pocket, becomes one of its conversations here with what was said in it, and goes on in that same session.
    /// One brought in already is answered as the conversation it is (`imported` false).
    pub(super) async fn agents_history_import(&self, p: &Value) -> Result<Value> {
        let invalid = || classify(anyhow::anyhow!("Invalid history request"), Code::InvalidParams);
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "agent" | "sessionId" | "cwd" | "title" | "updatedAt")));
        fn plain(raw: &Value, most: usize) -> Option<&str> {
            raw.as_str().filter(|value| !value.is_empty() && value.len() <= most && !value.chars().any(char::is_control))
        }
        let agent = p["agent"].as_str().filter(|agent| known && crate::agents::valid_id(agent)).ok_or_else(invalid)?;
        let (session, cwd) = plain(&p["sessionId"], 256).zip(plain(&p["cwd"], 4096)).ok_or_else(invalid)?;
        let mut params = json!({"sessionId":session,"cwd":cwd});
        match &p["title"] {
            Value::Null => {}
            title => params["title"] = json!(plain(title, 1024).ok_or_else(invalid)?),
        }
        match &p["updatedAt"] {
            Value::Null => {}
            at => params["updatedAt"] = json!(at.as_i64().filter(|at| *at > 0).ok_or_else(invalid)?),
        }
        self.check_write_fence()?;
        let (runtime, store, answer) = self.agent_history(agent, "thread/import", params).await?;
        let thread = answer["thread"]["id"].as_str().filter(|id| crate::settings::valid_thread(id)).context("The agent brought in no conversation")?;
        Ok(json!({"agent":agent,"runtimeId":runtime,"configStoreId":store,"threadId":thread,"imported":answer["imported"] == true,
            "thread":{"id":thread,"name":answer["thread"]["name"],"preview":answer["thread"]["preview"],"cwd":answer["thread"]["cwd"],"updatedAt":answer["thread"]["updatedAt"]}}))
    }
    pub(super) async fn stop_agent_with(&self, id: &str, home: &Path, adapter: &Path, controller: &Controller) -> Result<Value> {
        if !controller.retire_idle(&SelectedProfile::component(home, adapter)?).await? {
            return Err(classify(anyhow::anyhow!("Agent is at work"), Code::AgentBusy));
        }
        // It stays stopped until a phone asks for the agent: nothing here starts it again.
        held(&self.agents.retry).remove(id);
        let mut state = self.state.lock().await;
        self.release_terminated_owners(&mut state)?;
        let _ = self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
        Ok(json!({"stopped":true}))
    }
    pub(super) fn agent_adapter() -> Option<PathBuf> {
        let adapter = std::env::current_exe().ok()?.parent()?.join(adapter_filename());
        adapter.is_file().then_some(adapter)
    }
    async fn agent_ready(&self, agent: &str) -> Option<Value> {
        self.state.lock().await.runtimes.iter().find(|(_, r)| r.rpc.online() && r.role.agent() == Some(agent))
            .map(|(id, r)| json!({"phase":"ready","runtimeId":id,"configStoreId":r.store,"source":"cli","agent":agent}))
    }
    /// Starts the agent's Host, or attaches to the one already running in its home.
    pub(super) async fn ensure_agent(&self, id: &str) -> Result<Value> {
        let _serial = self.agents.launch.lock().await;
        if let Some(ready) = self.agent_ready(id).await {
            return Ok(ready);
        }
        self.check_write_fence()?;
        // Looked for again now: an agent installed a moment ago can be started at once.
        let agent = self.agent_catalogue(true).await.iter().find(|agent| agent.id == id && agent.command.is_some()).cloned()
            .ok_or_else(|| classify(anyhow::anyhow!("Agent is not installed"), Code::AgentNotInstalled))?;
        let missing = |error: anyhow::Error| classify(error, Code::AgentAdapterMissing);
        let adapter = Self::agent_adapter().context("Agent adapter is not installed").map_err(missing)?;
        let started = async {
            let generation = crate::installation::current()["generation"].as_str().context("Installed generation unavailable")?.to_owned();
            let installation = Installation::new(adapter.parent().context("Missing installation")?, generation)?;
            let registry = Registry::new(self.state_dir.join("managed-runtimes"))?;
            Ok::<_, anyhow::Error>((installation, registry))
        }.await;
        let (installation, registry) = match stage(started, "installation") {
            Ok(found) => found,
            Err(error) => return Err(self.agent_failed(id, error)),
        };
        let adapter = installation.adapter().map_err(missing)?;
        self.ensure_agent_with(&agent, &adapter, &Controller::new(installation, registry.clone()), &registry).await
    }
    fn agent_failed(&self, id: &str, error: anyhow::Error) -> anyhow::Error {
        let detail = error.downcast_ref::<Stage>().map(|stage| stage.0).unwrap_or("unknown");
        eprintln!("Agent {id} could not be started ({detail}): {error:#}");
        held(&self.agents.failures).insert(id.into(), detail);
        classify(error, Code::AgentStartFailed)
    }
    async fn ensure_agent_with(&self, agent: &Agent, adapter: &Path, controller: &Controller, registry: &Registry) -> Result<Value> {
        let started = async {
            let state = self.state_dir.clone();
            let launched = agent.clone();
            let home = stage(tokio::task::spawn_blocking(move || agents::prepare_home(&state, &launched)).await?, "home")?;
            self.attach_agent(&agent.id, &agent.name, &home, adapter, controller, registry, true).await
        }.await;
        match started {
            Ok(_) => {
                held(&self.agents.failures).remove(&agent.id);
                self.agent_ready(&agent.id).await.ok_or_else(|| self.agent_failed(&agent.id, anyhow::anyhow!("Agent runtime went offline").context(Stage("registration"))))
            }
            Err(error) => Err(self.agent_failed(&agent.id, error)),
        }
    }
    /// The Host of this home as a broker runtime. `start` false only ever attaches: a helper
    /// that starts again takes up the Hosts it finds and begins none.
    async fn attach_agent(&self, agent: &str, name: &str, home: &Path, adapter: &Path, controller: &Controller, registry: &Registry, start: bool) -> Result<String> {
        let selected = stage(SelectedProfile::component(home, adapter), "home")?;
        let descriptor = registry.profile_directory(&selected)?.join("descriptor.json");
        let runtime = stage(if start { controller.ensure(&selected).await } else { controller.attach_existing(&selected).await }, "host")?;
        let id = runtime.runtime_id().to_owned();
        self.agents.known(Some(&id), &storage::config_store(runtime.config_home())?, agent);
        {
            // A Host that ended kept this id; what it owned is released before its successor is registered.
            let mut state = self.state.lock().await;
            stage(self.release_terminated_owners(&mut state), "registration")?;
            if state.runtimes.get(&id).is_some_and(|r| r.rpc.online()) {
                return Ok(id);
            }
        }
        let cursor = self.handoff.get().and_then(|h| h.recovery_snapshot())
            .and_then(|s| s.runtimes.get(&id).and_then(|r| r.host_cursor.clone()))
            .filter(|c| c.generation == runtime.generation())
            .map(|c| crate::native::host::Cursor { generation: c.generation, after: c.after });
        let mut connected = match runtime.attach(self.native_events.clone(), cursor.clone()).await {
            // What the previous helper had read up to is no longer kept: read the Host afresh.
            Err(_) if cursor.is_some() => stage(runtime.attach(self.native_events.clone(), None).await, "attach")?,
            attached => stage(attached, "attach")?,
        };
        connected.role = connected.role.for_agent(agent, name);
        let rpc = connected.rpc.clone();
        let registered = async {
            if let Some(h) = self.handoff.get() {
                h.register_host_descriptor(&id, &descriptor)?;
            }
            self.add_runtime(connected).await
        }.await;
        if let Err(error) = registered {
            rpc.detach_managed_host();
            return Err(error.context(Stage("registration")));
        }
        Ok(id)
    }
    /// Agents' Hosts outlive the helper. One that is running and not attached is attached
    /// again; one that has ended stays ended until a phone asks for the agent. False: a
    /// running Host could not be attached.
    pub(super) async fn restore_agent_hosts(&self) -> bool {
        let mut restored = true;
        for (agent, name, home, store) in self.agent_homes() {
            if self.state.lock().await.runtimes.values().any(|r| r.store == store && r.rpc.online())
                || held(&self.agents.retry).get(&agent).is_some_and(|at| *at > std::time::Instant::now())
            {
                continue;
            }
            // A start under way attaches by itself.
            let Ok(_serial) = self.agents.launch.try_lock() else { continue };
            if self.restore_agent(&agent, &name, &home).await.is_err() {
                held(&self.agents.retry).insert(agent, std::time::Instant::now() + RESTORE_RETRY);
                restored = false;
            }
        }
        restored
    }
    async fn restore_agent(&self, agent: &str, name: &str, home: &Path) -> Result<()> {
        let root = self.state_dir.join("managed-runtimes");
        let Some(adapter) = Self::agent_adapter().filter(|_| root.is_dir()) else { return Ok(()) };
        let registry = Registry::existing(&root)?;
        let path = registry.profile_directory(&SelectedProfile::component(home, &adapter)?)?.join("descriptor.json");
        if !path.is_file() {
            return Ok(());
        }
        let descriptor = pocket_runtime_ipc::load_descriptor(&path, home)?;
        if [&descriptor.host_process, &descriptor.native_process].iter().any(|process| process.as_ref().is_none_or(NativeProcess::terminated)) {
            return Ok(());
        }
        let generation = crate::installation::current()["generation"].as_str().context("Installed generation unavailable")?.to_owned();
        let installation = Installation::new(adapter.parent().context("Missing installation")?, generation)?;
        self.attach_agent(agent, name, home, &adapter, &Controller::new(installation, registry.clone()), &registry, false).await.map(|_| ())
    }
}

#[cfg(all(test, windows))]
#[allow(dead_code)] // The shared fixture also serves the full Controller suite.
#[path = "../managed_runtime/tests/fixture.rs"]
mod host_fixture;
#[cfg(test)]
#[path = "agent_hosts_tests.rs"]
pub(super) mod tests;
