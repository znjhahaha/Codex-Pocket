//! The desktop's CUA pipe changes on restart. Native caches plugin MCP launch
//! settings for its process lifetime, even after config/mcpServer/reload.
use super::*;

#[derive(Serialize, Deserialize)]
struct ObservedEndpoint {
    process: NativeProcess,
    endpoint: String,
}

fn needs_refresh(saved: Option<&ObservedEndpoint>, process: &NativeProcess, endpoint: &str, modified: u64) -> bool {
    match saved.filter(|saved| saved.process == *process) {
        Some(saved) => saved.endpoint != endpoint,
        // First adoption of an existing Host: a configuration written after its
        // creation may contain the desktop's replacement pipe. A new Host has
        // already read it and must not be restarted again.
        None => modified > process.created_at,
    }
}

fn endpoint(config: &str) -> Option<String> {
    let parsed = config.parse::<toml::Value>().ok()?;
    for name in ["cua_repl", "node_repl"] {
        let server = parsed.get("mcp_servers")?.get(name);
        let Some(server) = server else { continue; };
        if server.get("enabled").and_then(toml::Value::as_bool) == Some(false) { continue; }
        let Some(env) = server.get("env") else { continue; };
        if env.get("SKY_CUA_NATIVE_PIPE").and_then(toml::Value::as_str) != Some("1") { continue; }
        let Some(pipe) = env.get("SKY_CUA_NATIVE_PIPE_DIRECTORY").and_then(toml::Value::as_str) else { continue; };
        if pipe.strip_prefix(r"\\.\pipe\codex-computer-use-").is_some_and(|id| uuid::Uuid::parse_str(id).is_ok()) {
            return Some(pipe.to_owned());
        }
    }
    None
}

impl Broker {
    #[cfg(windows)]
    pub(super) async fn refresh_assistant_desktop_tools(&self, profile: &Profile, actor: Actor) -> Result<Actor> {
        use std::os::windows::fs::MetadataExt;
        self.check_write_fence()?;
        let path = profile.config_home.join("config.toml");
        if !path.try_exists()? { return Ok(actor); }
        let file = std::fs::File::open(&path)?;
        storage::verify_physical_file(&path, &file)?;
        let modified = file.metadata()?.last_write_time();
        let bytes = storage::read_physical(&path, 2 * 1024 * 1024)?;
        let Some(endpoint) = std::str::from_utf8(&bytes).ok().and_then(endpoint) else { return Ok(actor); };
        let runtime = actor.snapshot()["runtimeId"].as_str().context("Assistant runtime missing")?.to_owned();
        let Some(process) = self.state.lock().await.runtimes.get(&runtime).and_then(|r| r.native_process.clone()) else {
            return Ok(actor);
        };
        let record = self.state_dir.join("assistant/desktop-tools.json");
        let saved: Option<ObservedEndpoint> = if record.try_exists()? {
            Some(serde_json::from_slice(&storage::read_physical(&record, 4096)?)?)
        } else { None };
        if needs_refresh(saved.as_ref(), &process, &endpoint, modified) {
            // This existing transition parks the worker, asks host/shutdown to
            // atomically prove idleness, and verifies both process exits. Busy
            // tasks/questions keep their original owner and are never replayed.
            if !self.restart_idle_assistant_runtime(profile.clone()).await? { return Ok(actor); }
            let current = self.assistant.lock().await.clone().context("Assistant restart did not finish")?;
            let process = self.state.lock().await.runtimes.get(&runtime).and_then(|r|r.native_process.clone())
                .context("Replacement runtime identity missing")?;
            storage::atomic_write(&record, &serde_json::to_vec(&ObservedEndpoint { process, endpoint })?)?;
            return Ok(current);
        }
        if saved.as_ref().is_none_or(|saved| saved.process != process || saved.endpoint != endpoint) {
            storage::atomic_write(&record, &serde_json::to_vec(&ObservedEndpoint { process, endpoint })?)?;
        }
        Ok(actor)
    }

    #[cfg(not(windows))]
    pub(super) async fn refresh_assistant_desktop_tools(&self, _: &Profile, actor: Actor) -> Result<Actor> { Ok(actor) }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rc84_desktop_pipe_refresh_is_once_per_changed_endpoint_and_process() {
        let process=NativeProcess {pid:1,created_at:100};
        assert!(!needs_refresh(None,&process,"new",99));
        assert!(needs_refresh(None,&process,"new",101));
        let saved=ObservedEndpoint {process:process.clone(),endpoint:"new".into()};
        assert!(!needs_refresh(Some(&saved),&process,"new",500),"unrelated config writes must not restart again");
        assert!(needs_refresh(Some(&saved),&process,"changed",500));
        let fresh=NativeProcess {pid:1,created_at:600};
        assert!(!needs_refresh(Some(&saved),&fresh,"changed",500),"replacement has already loaded current config");
    }
    #[test]
    fn rc84_desktop_endpoint_reads_only_configured_local_cua_pipe() {
        let pipe=r"\\.\pipe\codex-computer-use-8ecf80bb-4858-4fe2-b1b9-400cc0b11db9";
        let config=format!("[mcp_servers.node_repl.env]\nSKY_CUA_NATIVE_PIPE='1'\nSKY_CUA_NATIVE_PIPE_DIRECTORY='{pipe}'\n");
        assert_eq!(endpoint(&config).as_deref(),Some(pipe));
        assert!(endpoint(&config.replace("='1'","='0'")).is_none());
        assert!(endpoint(&config.replace(pipe,"https://external")).is_none());
        assert!(endpoint("model='luna'").is_none());
    }
}
