//! The Codex app-server surface: each request answered as a native would answer it, with an
//! ACP agent doing the work underneath.
use crate::{
    VERSION,
    acp::{Acp, AcpError, Incoming, Peer},
    config::AgentConfig,
    launch::{Launch, ProcessLauncher},
    state::{Session, State, What},
    store::{Meta, Queued, Store, now},
};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde_json::{Value, json};
use std::{
    cmp::Ordering as Order,
    collections::HashMap,
    future::Future,
    path::PathBuf,
    pin::Pin,
    sync::{
        Arc, Mutex, MutexGuard,
        atomic::{AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::sync::mpsc;

// Nothing an agent is asked before a turn may hang the request that asked it.
const INITIALIZE: Duration = Duration::from_secs(20);
const SESSION: Duration = Duration::from_secs(60);
/// A session brought in is replayed whole as it loads: a long one takes a while, though less than the helper waits.
const IMPORT: Duration = Duration::from_secs(80);
const SETTING: Duration = Duration::from_secs(30);
/// How long an agent has to end a turn it was told to cancel before the turn is ended for it.
const CANCEL_GRACE: Duration = Duration::from_secs(10);
/// How soon a failed attempt to learn the models may be repeated.
const PROBE_AGAIN: Duration = Duration::from_secs(30);

#[derive(Clone, Debug)]
pub struct RpcError {
    pub code: i64,
    pub message: String,
    pub data: Value,
}

impl RpcError {
    fn new(code: i64, message: impl Into<String>) -> Self {
        Self { code, message: message.into(), data: Value::Null }
    }
    fn invalid(message: impl Into<String>) -> Self {
        Self::new(-32602, message)
    }
    fn request(message: impl Into<String>) -> Self {
        Self::new(-32600, message)
    }
    /// The agent's doing, not the request's: -32000 when nobody is signed in to it (ACP's own
    /// code for that), -32001 for anything else, and `data.reason` saying which.
    fn agent(reason: &str, message: impl Into<String>) -> Self {
        let code = if reason == "auth_required" { -32000 } else { -32001 };
        Self { data: json!({"reason":reason}), ..Self::new(code, message) }
    }
    pub fn json(&self) -> Value {
        let mut error = json!({"code":self.code,"message":self.message});
        if !self.data.is_null() {
            error["data"] = self.data.clone();
        }
        error
    }
}

pub struct Options {
    /// `CODEX_HOME`: this adapter's own directory, absolute.
    pub home: PathBuf,
    pub config: AgentConfig,
    pub launcher: Arc<dyn Launch>,
}

impl Options {
    /// The agent `agent.json` names, run as a process.
    pub fn process(home: PathBuf) -> Self {
        let config = AgentConfig::load(&home);
        let launcher = Arc::new(ProcessLauncher { config: config.clone(), home: home.clone() });
        Self { home, config, launcher }
    }
}

/// A turn accepted and recorded, about to be put to the agent.
pub(crate) struct Prompt {
    thread: String,
    turn: String,
    session: String,
    blocks: Vec<Value>,
    acp: Arc<Acp>,
}

struct Inner {
    home: PathBuf,
    config: AgentConfig,
    launcher: Arc<dyn Launch>,
    out: mpsc::UnboundedSender<Value>,
    state: Mutex<State>,
    /// The running agent. Held while one starts, so that two requests never start two.
    agent: tokio::sync::Mutex<Option<Arc<Acp>>>,
    starts: AtomicU64,
    /// One per thread: opening its session and starting its turn happen one at a time.
    gates: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
    probe: tokio::sync::Mutex<Option<(Instant, RpcError)>>,
}

#[derive(Clone)]
pub struct Adapter(Arc<Inner>);

fn text<'a>(params: &'a Value, key: &str) -> Option<&'a str> {
    params[key].as_str().filter(|value| !value.is_empty())
}

/// A directory as one name however it was spelled, for comparing.
fn place(path: &str) -> String {
    let path = path.replace('\\', "/");
    let path = path.trim_end_matches('/');
    if cfg!(windows) { path.to_lowercase() } else { path.to_owned() }
}

fn strings(value: &Value) -> Vec<&str> {
    value.as_array().into_iter().flatten().filter_map(Value::as_str).collect()
}

fn mime(bytes: &[u8]) -> &'static str {
    match bytes {
        [0xFF, 0xD8, 0xFF, ..] => "image/jpeg",
        [b'G', b'I', b'F', b'8', ..] => "image/gif",
        [b'R', b'I', b'F', b'F', _, _, _, _, b'W', b'E', b'B', b'P', ..] => "image/webp",
        _ => "image/png",
    }
}

/// What a request that begins a turn answers.
fn begun(turn: &str) -> Value {
    json!({"turn":{"id":turn,"items":[],"status":"inProgress","error":null}})
}

/// Whether an agent's capability is offered: present, and not `false`.
fn offered(capability: &Value) -> bool {
    !capability.is_null() && *capability != false
}

/// An ISO 8601 moment in UTC (`2026-12-22T07:46:31.449Z`, as ACP says when a session was last changed) in seconds.
fn seconds(moment: &str) -> Option<i64> {
    let (date, time) = moment.split_once('T')?;
    let mut day = date.splitn(3, '-').map(|part| part.parse::<i64>().ok());
    let (year, month, date) = (day.next()??, day.next()??, day.next()??);
    let time = time.strip_suffix('Z')?;
    let time = time.split_once('.').map_or(time, |(whole, _)| whole);
    let mut clock = time.splitn(3, ':').map(|part| part.parse::<i64>().ok());
    let (hour, minute, second) = (clock.next()??, clock.next()??, clock.next()??);
    if !(1..=12).contains(&month) || !(1..=31).contains(&date) || hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    // Days from the civil date (Howard Hinnant's algorithm).
    let year = if month <= 2 { year - 1 } else { year };
    let era = year.div_euclid(400);
    let of_era = year - era * 400;
    let of_year = (153 * (month + if month > 2 { -3 } else { 9 }) + 2) / 5 + date - 1;
    let of_cycle = of_era * 365 + of_era / 4 - of_era / 100 + of_year;
    let days = era * 146_097 + of_cycle - 719_468;
    Some(days * 86_400 + hour * 3600 + minute * 60 + second)
}

fn file_uri(path: &str) -> String {
    let path = path.replace('\\', "/").replace('%', "%25").replace(' ', "%20").replace('#', "%23").replace('?', "%3F");
    if path.starts_with('/') { format!("file://{path}") } else { format!("file:///{path}") }
}

impl Adapter {
    /// `out` takes every frame for the helper, in the order they are to be written.
    pub fn open(options: Options, out: mpsc::UnboundedSender<Value>) -> anyhow::Result<Self> {
        let Options { home, config, launcher } = options;
        let store = Store::open(&home)?;
        let state = State::new(out.clone(), home.clone(), &config.id, config.label(), store);
        Ok(Self(Arc::new(Inner {
            home,
            config,
            launcher,
            out,
            state: Mutex::new(state),
            agent: tokio::sync::Mutex::new(None),
            starts: AtomicU64::new(0),
            gates: Mutex::default(),
            probe: tokio::sync::Mutex::new(None),
        })))
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.0.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn name(&self) -> &str {
        self.0.config.label()
    }

    fn reply(&self, id: &Value, result: Result<Value, RpcError>) {
        let _ = self.0.out.send(match result {
            Ok(result) => json!({"id":id,"result":result}),
            Err(error) => json!({"id":id,"error":error.json()}),
        });
    }

    /// Answers one request. Requests are answered concurrently: a turn being started does not
    /// hold up a list being read.
    pub async fn call(&self, id: Value, method: &str, params: Value) {
        if matches!(method, "turn/start" | "thread/queue/start" | "thread/compact/start") {
            // As Codex does: the reply first, then the turn's events.
            let started = match method {
                "turn/start" => self.turn_start(&params).await.map(|(result, prompt)| (result, Some(prompt))),
                "thread/queue/start" => self.queue_start(&params).await.map(|(result, prompt)| (result, Some(prompt))),
                _ => self.compact(&params).await,
            };
            return match started {
                Ok((result, prompt)) => {
                    self.reply(&id, Ok(result));
                    if let Some(prompt) = prompt {
                        self.put(prompt);
                    }
                }
                Err(error) => self.reply(&id, Err(error)),
            };
        }
        let result = match method {
            "initialize" => Ok(self.initialize()),
            "thread/start" => self.thread_start(&params).await,
            "thread/read" => self.thread_read(&params),
            "thread/list" => self.thread_list(&params),
            "thread/loaded/list" => Ok(self.loaded_list()),
            "thread/resume" => self.thread_resume(&params).await,
            "thread/unsubscribe" => self.unsubscribe(&params),
            "thread/name/set" => self.name_set(&params),
            "thread/settings/update" => self.settings_update(&params).await,
            "thread/archive" => self.archive(&params, true),
            "thread/unarchive" => self.archive(&params, false),
            "turn/interrupt" => self.turn_interrupt(&params),
            "turn/steer" => self.turn_steer(&params).await,
            "thread/queue/list" => self.queue_list(&params),
            "thread/queue/add" => self.queue_add(&params).await,
            "thread/queue/update" | "thread/queue/delete" | "thread/queue/reorder" => self.queue_edit(method, &params),
            "thread/fork" => self.thread_fork(&params).await,
            "model/list" => self.model_list(&params).await,
            "thread/import/list" => self.import_list(&params).await,
            "thread/import" => self.import(&params).await,
            _ => Err(RpcError::new(-32601, format!("Method not found: {method}"))),
        };
        self.reply(&id, result);
    }

    /// The helper's answer to a request made of it: an approval's decision.
    pub fn answer(&self, id: &Value, message: &Value) {
        if let Some(id) = id.as_u64() {
            self.state().answer(id, &message["result"]);
        }
    }

    /// The helper is gone. The agent goes with it; what was running reads back as interrupted.
    pub async fn shutdown(&self) {
        if let Some(acp) = self.0.agent.lock().await.take() {
            acp.close();
        }
        self.state().store.save_index();
    }

    fn incoming(&self, generation: u64, peer: &Peer, incoming: Incoming) {
        match incoming {
            Incoming::Notification { method, params } => {
                if method == "session/update" {
                    self.state().update(generation, &params);
                }
            }
            Incoming::Request { id, method, params } => {
                if method == "session/request_permission" {
                    self.state().permission(generation, peer, id, &params);
                } else {
                    // No file or terminal ability was offered: the agent does that work itself.
                    peer.refuse(&id, -32601, "Method not found");
                }
            }
            Incoming::Closed => self.state().agent_closed(generation),
        }
    }

    /// Why a call to the agent failed, in words for the reader.
    async fn explain(&self, error: &AcpError, acp: &Acp) -> RpcError {
        let name = self.name();
        match error {
            error if error.auth_required() => {
                RpcError::agent("auth_required", format!("{name} is not signed in on this computer"))
            }
            AcpError::Rpc { message, .. } => RpcError::agent("agent_error", format!("{name}: {message}")),
            AcpError::Timeout => RpcError::agent("agent_unavailable", format!("{name} did not answer in time")),
            AcpError::Closed => {
                // What it wrote as it died may still be on its way through the pipe.
                tokio::time::sleep(Duration::from_millis(40)).await;
                let why = acp.last_words().map(|words| format!(": {words}")).unwrap_or_default();
                RpcError::agent("agent_unavailable", format!("{name} stopped unexpectedly{why}"))
            }
        }
    }

    /// The running agent, started and greeted first if there is none.
    async fn agent(&self) -> Result<Arc<Acp>, RpcError> {
        let mut slot = self.0.agent.lock().await;
        if let Some(acp) = slot.as_ref().filter(|acp| !acp.is_closed()) {
            return Ok(acp.clone());
        }
        let name = self.name();
        let io = self.0.launcher.launch().map_err(|error| {
            RpcError::agent("agent_unavailable", format!("{name} could not be started: {error:#}"))
        })?;
        let generation = self.0.starts.fetch_add(1, Ordering::SeqCst) + 1;
        let inner = Arc::downgrade(&self.0);
        let acp = Acp::start(io, generation, move |peer, incoming| {
            if let Some(inner) = inner.upgrade() {
                Adapter(inner).incoming(generation, peer, incoming);
            }
        });
        let hello = json!({
            "protocolVersion":1,
            "clientCapabilities":{"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false},
            "clientInfo":{"name":"codex-pocket","title":"Codex Pocket","version":VERSION}
        });
        match acp.request("initialize", hello, Some(INITIALIZE)).await {
            Ok(greeting) => {
                self.state().greeted(&greeting);
                *slot = Some(acp.clone());
                Ok(acp)
            }
            Err(error) => {
                let error = self.explain(&error, &acp).await;
                acp.close();
                Err(error)
            }
        }
    }

    fn gate(&self, thread: &str) -> Arc<tokio::sync::Mutex<()>> {
        let mut gates = self.0.gates.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
        gates.entry(thread.to_owned()).or_default().clone()
    }

    /// The thread a request names, which must be one of ours.
    fn known(&self, params: &Value) -> Result<String, RpcError> {
        let id = text(params, "threadId").ok_or_else(|| RpcError::invalid("threadId is required"))?;
        if !self.state().store.metas.contains_key(id) {
            return Err(RpcError::request(format!("thread not found: {id}")));
        }
        Ok(id.to_owned())
    }

    /// The MCP servers a session of this thread is given: Pocket's own, where the helper offers
    /// it, told which conversation is asking.
    fn servers(&self, thread: &str) -> Value {
        match self.0.config.collab.as_ref().filter(|collab| !collab.command.trim().is_empty()) {
            Some(collab) => {
                let mut args = collab.args.clone();
                args.extend(["--agent", self.0.config.id.as_str(), "--thread", thread].map(str::to_owned));
                json!([{"name":"pocket","command":collab.command,"args":args,"env":[]}])
            }
            None => json!([]),
        }
    }

    /// A new session for the thread: one that knows nothing of the conversation so far.
    async fn new_session(&self, thread: &str, cwd: &str, acp: &Arc<Acp>) -> Result<Session, RpcError> {
        let params = json!({"cwd":cwd,"mcpServers":self.servers(thread)});
        let opened = match acp.request("session/new", params, Some(SESSION)).await {
            Ok(opened) => opened,
            Err(error) => return Err(self.explain(&error, acp).await),
        };
        let id = opened["sessionId"]
            .as_str()
            .ok_or_else(|| RpcError::agent("agent_error", format!("{} did not open a session", self.name())))?;
        Ok(Session::new(id, &opened))
    }

    /// A session just made for a thread that already was starts on the agent's defaults: it is
    /// put in what the thread was set to, and its next prompt is led by what was said.
    async fn restore(&self, thread: &str, mode: Option<&str>, model: Option<&str>, effort: Option<&str>) {
        if let Some(mode) = mode {
            let _ = self.set_mode(thread, mode).await;
        }
        let _ = self.select(thread, model, effort, None).await;
        let mut state = self.state();
        state.settle(thread);
        state.carries(thread);
    }

    fn initialize(&self) -> Value {
        let config = &self.0.config;
        json!({
            "userAgent":format!("pocket-acp-{}/{VERSION}", config.id),
            "codexHome":self.0.home.to_string_lossy(),
            "platformFamily":std::env::consts::FAMILY,
            "platformOs":std::env::consts::OS,
            "agent":{"id":config.id,"name":config.label(),"version":self.state().catalog.agent_version}
        })
    }

    /// Gives the thread a session if it has none: the one it had, resumed, or loaded (its replay
    /// is not wanted: the transcript is here), or failing both a new one, which knows nothing of
    /// the conversation so far. The caller holds the thread's gate.
    async fn ensure_session(&self, thread: &str) -> Result<Arc<Acp>, RpcError> {
        let (cwd, session, model, effort, mode) = {
            let state = self.state();
            if let Some(live) = state.live.get(thread) {
                return Ok(live.acp.clone());
            }
            let meta = state.store.metas.get(thread).ok_or_else(|| RpcError::request("thread not found"))?;
            (meta.cwd.clone(), meta.session_id.clone(), meta.model.clone(), meta.effort.clone(), meta.mode.clone())
        };
        let acp = self.agent().await?;
        let capabilities = self.state().capabilities.clone();
        let can = |capability: &Value| !capability.is_null() && *capability != false;
        let mut restored = None;
        if let Some(session) = &session {
            let params = json!({"sessionId":session,"cwd":cwd,"mcpServers":self.servers(thread)});
            let ways = [
                ("session/resume", can(&capabilities["sessionCapabilities"]["resume"])),
                ("session/load", can(&capabilities["loadSession"])),
            ];
            for (method, _) in ways.into_iter().filter(|(_, offered)| *offered) {
                match acp.request(method, params.clone(), Some(SESSION)).await {
                    Ok(answer) => {
                        restored = Some(answer);
                        break;
                    }
                    Err(error) if error.auth_required() || !matches!(error, AcpError::Rpc { .. }) => {
                        return Err(self.explain(&error, &acp).await);
                    }
                    // The agent no longer has that session: the next way, or a new one.
                    Err(_) => {}
                }
            }
        }
        let (session, fresh) = match (restored, session) {
            (Some(answer), Some(id)) => (Session::new(&id, &answer), false),
            _ => (self.new_session(thread, &cwd, &acp).await?, true),
        };
        if acp.is_closed() {
            return Err(self.explain(&AcpError::Closed, &acp).await);
        }
        self.state().attach(thread, session, acp.clone(), fresh);
        if fresh {
            self.restore(thread, mode.as_deref(), model.as_deref(), effort.as_deref()).await;
        }
        Ok(acp)
    }

    /// Sets the session's model and reasoning effort to what is asked, where they differ. A
    /// model the agent does not offer is an error; an effort it does not offer is passed over,
    /// since which efforts there are changes with the model. `preset` is Codex's collaboration
    /// mode: "plan" puts the session in the agent's plan mode for as long as turns ask for it.
    async fn select(
        &self,
        thread: &str,
        model: Option<&str>,
        effort: Option<&str>,
        preset: Option<&str>,
    ) -> Result<(), RpcError> {
        for (what, wanted) in [(What::Model, model), (What::Effort, effort)] {
            let Some(wanted) = wanted else { continue };
            let (acp, session, config) = {
                let state = self.state();
                let Some(live) = state.live.get(thread) else { return Ok(()) };
                let Some(selector) = live.session.selector(what) else {
                    // A fixed-model agent lists just "default". A stale pin from a different
                    // catalog must not silently run a prompt with a different model.
                    if what == What::Model && wanted != "default" {
                        return Err(RpcError::invalid(format!("{} has no model named {wanted}", self.name())));
                    }
                    continue;
                };
                if selector.current.as_deref() == Some(wanted) {
                    continue;
                }
                if !selector.choices.iter().any(|choice| choice.id == wanted) {
                    if what == What::Effort {
                        continue;
                    }
                    return Err(RpcError::invalid(format!("{} has no model named {wanted}", self.name())));
                }
                (live.acp.clone(), live.session.id.clone(), selector.config)
            };
            let asked = match &config {
                Some(config) => {
                    let params = json!({"sessionId":session,"configId":config,"value":wanted});
                    acp.request("session/set_config_option", params, Some(SETTING)).await
                }
                None => {
                    let params = json!({"sessionId":session,"modelId":wanted});
                    acp.request("session/set_model", params, Some(SETTING)).await
                }
            };
            match asked {
                Ok(answer) => {
                    if let Some(live) = self.state().live.get_mut(thread) {
                        live.session.chosen(what, wanted, &answer);
                    }
                }
                Err(error) if what == What::Model => return Err(self.explain(&error, &acp).await),
                Err(_) => {}
            }
        }
        if let Some(preset) = preset {
            // A mode the reader chose is left alone: only a session a plan preset took out of
            // its mode is put back in it.
            let target = self.state().live.get_mut(thread).and_then(|live| {
                let session = &mut live.session;
                let current = session.mode();
                if preset == "plan" {
                    (current.as_deref() != Some("plan") && session.offers_mode("plan")).then(|| {
                        session.plan_from = current;
                        "plan".to_owned()
                    })
                } else {
                    session.plan_from.take().filter(|_| current.as_deref() == Some("plan"))
                }
            });
            if let Some(target) = target {
                let _ = self.set_mode(thread, &target).await;
            }
        }
        self.state().settle(thread);
        Ok(())
    }

    /// Puts the thread's session in the mode `wanted`. An error when the session offers no such
    /// mode or the agent will not change to it; nothing happens when the thread has no session.
    async fn set_mode(&self, thread: &str, wanted: &str) -> Result<(), RpcError> {
        let (acp, session, config) = {
            let state = self.state();
            let Some(live) = state.live.get(thread) else { return Ok(()) };
            let modes = live.session.selector(What::Mode).filter(|modes| modes.choices.iter().any(|mode| mode.id == wanted));
            let modes = modes.ok_or_else(|| RpcError::invalid(format!("{} has no mode named {wanted}", self.name())))?;
            if modes.current.as_deref() == Some(wanted) {
                return Ok(());
            }
            (live.acp.clone(), live.session.id.clone(), modes.config)
        };
        let asked = match &config {
            Some(config) => {
                let params = json!({"sessionId":session,"configId":config,"value":wanted});
                acp.request("session/set_config_option", params, Some(SETTING)).await
            }
            None => acp.request("session/set_mode", json!({"sessionId":session,"modeId":wanted}), Some(SETTING)).await,
        };
        match asked {
            Ok(answer) => {
                if let Some(live) = self.state().live.get_mut(thread) {
                    live.session.chosen(What::Mode, wanted, &answer);
                }
                Ok(())
            }
            Err(error) => Err(self.explain(&error, &acp).await),
        }
    }

    /// The one setting a reader changes outside a turn: the agent's mode for this thread. A
    /// thread with no session keeps it for the session it gets.
    async fn settings_update(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let mode = text(params, "agentMode").ok_or_else(|| RpcError::invalid("agentMode is required"))?;
        let gate = self.gate(&thread);
        let _held = gate.lock().await;
        if self.state().live.contains_key(&thread) {
            self.set_mode(&thread, mode).await?;
            let mut state = self.state();
            if let Some(live) = state.live.get_mut(&thread) {
                live.session.plan_from = None;
            }
            state.settle(&thread);
            state.store.save_index();
        } else if !self.state().keep_mode(&thread, mode) {
            return Err(RpcError::invalid(format!("{} has no mode named {mode}", self.name())));
        }
        Ok(json!({}))
    }

    async fn thread_start(&self, params: &Value) -> Result<Value, RpcError> {
        let cwd = match text(params, "cwd") {
            Some(cwd) => PathBuf::from(cwd),
            None => std::env::var_os(if cfg!(windows) { "USERPROFILE" } else { "HOME" })
                .map(PathBuf::from)
                .unwrap_or_else(|| self.0.home.clone()),
        };
        if !cwd.is_absolute() || !cwd.is_dir() {
            return Err(RpcError::invalid(format!("{} is not a directory on this computer", cwd.display())));
        }
        let cwd = cwd.to_string_lossy().into_owned();
        // The session is opened before the thread exists: an agent that is missing, will not
        // start or has nobody signed in is an error here, and leaves nothing behind.
        let acp = self.agent().await?;
        let id = uuid::Uuid::new_v4().to_string();
        let session = self.new_session(&id, &cwd, &acp).await?;
        self.state()
            .create(&id, &cwd, session, acp)
            .map_err(|error| RpcError::new(-32603, format!("The conversation could not be recorded: {error:#}")))?;
        if let Some(model) = text(params, "model")
            && let Err(error) = self.select(&id, Some(model), None, None).await
        {
            eprintln!("pocket-acp-adapter: model not applied to the new thread: {}", error.message);
        }
        Ok(self.state().opened(&id, Vec::new()))
    }

    async fn thread_resume(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let gate = self.gate(&thread);
        let _held = gate.lock().await;
        self.ensure_session(&thread).await?;
        let state = self.state();
        let turns = if params["excludeTurns"] == true { Vec::new() } else { state.turns(&thread) };
        Ok(state.opened(&thread, turns))
    }

    fn thread_read(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let state = self.state();
        let turns = if params["includeTurns"] == true { state.turns(&thread) } else { Vec::new() };
        Ok(json!({"thread":state.thread(&thread, turns)}))
    }

    /// Newest first unless asked otherwise. The cursor names the last row given, by the value
    /// it was sorted on and its id, so a page follows it wherever the rows have moved since.
    fn thread_list(&self, params: &Value) -> Result<Value, RpcError> {
        let state = self.state();
        let archived = params["archived"].as_bool().unwrap_or(false);
        let search = text(params, "searchTerm").map(str::to_lowercase);
        let places: Vec<String> = match &params["cwd"] {
            Value::String(one) => vec![place(one)],
            many => strings(many).into_iter().map(place).collect(),
        };
        let (providers, kinds) = (strings(&params["modelProviders"]), strings(&params["sourceKinds"]));
        let ours = (providers.is_empty() || providers.contains(&state.agent_id.as_str()))
            && (kinds.is_empty() || kinds.contains(&"appServer"));
        let created = params["sortKey"] == "created_at";
        let ascending = params["sortDirection"] == "asc";
        let mut rows: Vec<(i64, &Meta)> = state
            .store
            .metas
            .values()
            .filter(|meta| ours && meta.archived == archived)
            .filter(|meta| places.is_empty() || places.contains(&place(&meta.cwd)))
            .filter(|meta| {
                search.as_ref().is_none_or(|term| {
                    meta.preview.to_lowercase().contains(term)
                        || meta.name.as_ref().is_some_and(|name| name.to_lowercase().contains(term))
                })
            })
            .map(|meta| (if created { meta.created_at } else { meta.updated_at }, meta))
            .collect();
        rows.sort_by(|a, b| (a.0, &a.1.id).cmp(&(b.0, &b.1.id)));
        let after = if ascending { Order::Greater } else { Order::Less };
        if !ascending {
            rows.reverse();
        }
        if let Some(cursor) = text(params, "cursor") {
            let (value, id) = cursor
                .split_once(':')
                .and_then(|(value, id)| Some((value.parse::<i64>().ok()?, id)))
                .ok_or_else(|| RpcError::invalid("Invalid cursor"))?;
            rows.retain(|(at, meta)| (*at, meta.id.as_str()).cmp(&(value, id)) == after);
        }
        let limit = params["limit"].as_u64().unwrap_or(50).clamp(1, 200) as usize;
        let next = (rows.len() > limit).then(|| format!("{}:{}", rows[limit - 1].0, rows[limit - 1].1.id));
        let data: Vec<Value> =
            rows.iter().take(limit).map(|(_, meta)| state.thread(&meta.id, Vec::new())).collect();
        Ok(json!({"data":data,"nextCursor":next}))
    }

    /// Whether the agent keeps its sessions where they can be listed and loaded again: what bringing one in takes.
    fn imports(&self) -> Result<(), RpcError> {
        let state = self.state();
        let capabilities = &state.capabilities;
        if offered(&capabilities["sessionCapabilities"]["list"]) && offered(&capabilities["loadSession"]) {
            return Ok(());
        }
        Err(RpcError::agent("unsupported", format!("{} keeps no sessions that can be brought in", self.name())))
    }

    /// `thread/import/list {cwd?, cursor?}`: a page of the sessions the agent keeps, newest first, begun here or
    /// anywhere else (`cwd` for those of one folder), each with the thread it already is here where it is one.
    async fn import_list(&self, params: &Value) -> Result<Value, RpcError> {
        let acp = self.agent().await?;
        self.imports()?;
        let mut asked = json!({});
        for key in ["cwd", "cursor"] {
            if let Some(value) = text(params, key) {
                asked[key] = json!(value);
            }
        }
        let answer = match acp.request("session/list", asked, Some(SESSION)).await {
            Ok(answer) => answer,
            Err(error) => return Err(self.explain(&error, &acp).await),
        };
        let state = self.state();
        let rows: Vec<Value> = answer["sessions"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|row| {
                let session = row["sessionId"].as_str().filter(|id| !id.is_empty())?;
                let cwd = row["cwd"].as_str().filter(|cwd| !cwd.is_empty())?;
                let thread = state.store.metas.values().find(|meta| meta.session_id.as_deref() == Some(session)).map(|meta| meta.id.clone());
                // A title is often the first thing said, line breaks and all: it is shown, and sent back, on one line.
                let title: String = row["title"].as_str().unwrap_or("").chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>()
                    .split_whitespace().collect::<Vec<_>>().join(" ").chars().take(200).collect();
                Some(json!({"sessionId":session,"cwd":cwd,"title":title,"updatedAt":row["updatedAt"].as_str().and_then(seconds),"threadId":thread}))
            })
            .collect();
        Ok(json!({"data":rows,"nextCursor":answer["nextCursor"].as_str()}))
    }

    /// `thread/import {sessionId, cwd, title?, updatedAt?}`: a session the agent keeps, of a conversation begun
    /// elsewhere, becomes a thread here. The agent replays it as it loads it, and what it says is the thread's
    /// turns; the thread goes on in that same session, which knows all of it. One that is a thread here already
    /// is answered with that thread (`imported` false).
    async fn import(&self, params: &Value) -> Result<Value, RpcError> {
        let session = text(params, "sessionId").ok_or_else(|| RpcError::invalid("sessionId is required"))?.to_owned();
        let cwd = text(params, "cwd").ok_or_else(|| RpcError::invalid("cwd is required"))?.to_owned();
        let known = |state: &State| state.store.metas.values().find(|meta| meta.session_id.as_deref() == Some(session.as_str())).map(|meta| meta.id.clone());
        let existing = known(&self.state());
        if let Some(id) = existing {
            return Ok(json!({"thread":self.state().thread(&id, Vec::new()),"imported":false}));
        }
        let acp = self.agent().await?;
        self.imports()?;
        // What the agent says of the session as it loads it is gathered for the thread, not shown as a turn of anything.
        self.state().importing.insert(session.clone(), Vec::new());
        let loaded = acp.request("session/load", json!({"sessionId":session,"cwd":cwd,"mcpServers":[]}), Some(IMPORT)).await;
        let updates = self.state().importing.remove(&session).unwrap_or_default();
        let answer = match loaded {
            Ok(answer) => answer,
            Err(error) => return Err(self.explain(&error, &acp).await),
        };
        // Nothing is kept running for it: its next turn takes the session up again as any thread's does.
        if offered(&self.state().capabilities["sessionCapabilities"]["close"]) {
            let _ = acp.request("session/close", json!({"sessionId":session}), Some(SETTING)).await;
        }
        let at = params["updatedAt"].as_i64().filter(|at| *at > 0).unwrap_or_else(now);
        let opened = Session::new(&session, &answer);
        let title = text(params, "title").map(|title| title.chars().take(200).collect::<String>());
        let mut state = self.state();
        // Brought in meanwhile by another request: that one is the thread.
        if let Some(id) = known(&state) {
            return Ok(json!({"thread":state.thread(&id, Vec::new()),"imported":false}));
        }
        let id = uuid::Uuid::new_v4().to_string();
        let meta = Meta { id: id.clone(), cwd, created_at: at, updated_at: at, name: title, session_id: Some(session), model: Some(opened.model()),
            effort: opened.effort(), mode: opened.mode(), imported: true, ..Meta::default() };
        state.import(meta, &updates).map_err(|error| RpcError::new(-32603, format!("The conversation could not be kept: {error:#}")))?;
        let thread = state.thread(&id, Vec::new());
        state.emit("thread/started", json!({"thread":thread}));
        Ok(json!({"thread":thread,"imported":true}))
    }

    fn loaded_list(&self) -> Value {
        let mut loaded: Vec<String> = self.state().live.keys().cloned().collect();
        loaded.sort();
        json!({"data":loaded,"nextCursor":null})
    }

    /// Nothing is subscribed to here: a loaded thread's events always go out.
    fn unsubscribe(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let loaded = self.state().live.contains_key(&thread);
        Ok(json!({"status":if loaded { "unsubscribed" } else { "notLoaded" }}))
    }

    fn name_set(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let name = text(params, "name").map(str::trim).filter(|name| !name.is_empty());
        let name = name.ok_or_else(|| RpcError::invalid("name is required"))?;
        let mut state = self.state();
        state.rename(&thread, name, true);
        state.store.save_index();
        Ok(json!({}))
    }

    fn archive(&self, params: &Value, archived: bool) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let mut state = self.state();
        if let Some(meta) = state.store.metas.get(&thread).filter(|meta| meta.archived != archived).cloned() {
            state
                .store
                .put(Meta { archived, ..meta })
                .map_err(|error| RpcError::new(-32603, format!("{error:#}")))?;
            state.store.save_index();
            let method = if archived { "thread/archived" } else { "thread/unarchived" };
            state.emit(method, json!({"threadId":thread}));
        }
        Ok(json!({}))
    }

    /// What the reader sent, as the blocks of an ACP prompt.
    async fn blocks(&self, input: &[Value]) -> Result<Vec<Value>, RpcError> {
        let pictures = self.state().capabilities["promptCapabilities"]["image"] == true;
        let mut blocks = Vec::new();
        for part in input {
            match part["type"].as_str() {
                Some("text") => {
                    if let Some(words) = text(part, "text") {
                        blocks.push(json!({"type":"text","text":words}));
                    }
                }
                Some("localImage" | "image") => {
                    if !pictures {
                        return Err(RpcError::invalid(format!("{} does not take pictures", self.name())));
                    }
                    let unreadable = || RpcError::invalid("The picture could not be read");
                    let (data, kind) = match (text(part, "path"), text(part, "url")) {
                        (Some(path), _) => {
                            let bytes = tokio::fs::read(path).await.map_err(|_| unreadable())?;
                            (STANDARD.encode(&bytes), mime(&bytes).to_owned())
                        }
                        (None, Some(url)) => {
                            let (kind, data) = url
                                .strip_prefix("data:")
                                .and_then(|rest| rest.split_once(";base64,"))
                                .ok_or_else(unreadable)?;
                            (data.to_owned(), kind.to_owned())
                        }
                        _ => return Err(unreadable()),
                    };
                    blocks.push(json!({"type":"image","data":data,"mimeType":kind}));
                }
                Some("mention" | "skill") => {
                    if let Some(path) = text(part, "path") {
                        let name = text(part, "name").unwrap_or(path);
                        blocks.push(json!({"type":"resource_link","name":name,"uri":file_uri(path)}));
                    }
                }
                _ => {}
            }
        }
        if blocks.is_empty() {
            return Err(RpcError::invalid("There is nothing to send"));
        }
        Ok(blocks)
    }

    async fn turn_start(&self, params: &Value) -> Result<(Value, Prompt), RpcError> {
        let thread = self.known(params)?;
        if !params["input"].is_array() {
            return Err(RpcError::invalid("input is required"));
        }
        let gate = self.gate(&thread);
        let _held = gate.lock().await;
        // A collaboration preset, where one is sent, names the model and effort ahead of the
        // plain fields, as it does for Codex.
        let preset = &params["collaborationMode"];
        let model = text(&preset["settings"], "model").or_else(|| text(params, "model"));
        let effort = text(&preset["settings"], "reasoning_effort").or_else(|| text(params, "effort"));
        let client = text(params, "clientUserMessageId");
        let prompt = self.begin(&thread, &params["input"], client, model, effort, text(preset, "mode")).await?;
        Ok((begun(&prompt.turn), prompt))
    }

    /// Records a turn on the thread, which must be idle, and makes the prompt that is to be put
    /// to the agent. A session that was not there for the conversation so far is told of it
    /// first. The caller holds the thread's gate.
    async fn begin(
        &self,
        thread: &str,
        input: &Value,
        client: Option<&str>,
        model: Option<&str>,
        effort: Option<&str>,
        preset: Option<&str>,
    ) -> Result<Prompt, RpcError> {
        let busy = || RpcError::request("A turn is already running in this conversation");
        if self.state().live.get(thread).is_some_and(|live| live.running.is_some()) {
            return Err(busy());
        }
        let acp = self.ensure_session(thread).await?;
        self.select(thread, model, effort, preset).await?;
        let mut blocks = self.blocks(input.as_array().map(Vec::as_slice).unwrap_or_default()).await?;
        let mut state = self.state();
        let session = state.live.get(thread).map(|live| live.session.id.clone());
        let session = session.ok_or_else(|| RpcError::agent("agent_unavailable", format!("{} stopped", self.name())))?;
        let lead = state.carry(thread);
        let turn = state.begin(thread, input, client, lead.is_some()).ok_or_else(busy)?;
        if let Some(lead) = lead {
            blocks.insert(0, json!({"type":"text","text":lead}));
        }
        Ok(Prompt { thread: thread.to_owned(), turn, session, blocks, acp })
    }

    /// Sends what waits in the thread, now that it is idle: the first message, or with
    /// `steering` only one that steers. A turn that did not end well leaves what merely waits
    /// where it is, until the reader says go or a later turn ends well.
    fn drain(&self, thread: String, steering: bool) -> Pin<Box<dyn Future<Output = ()> + Send>> {
        let adapter = self.clone();
        Box::pin(async move {
            let gate = adapter.gate(&thread);
            let _held = gate.lock().await;
            let next = {
                let mut state = adapter.state();
                if state.live.get(&thread).is_some_and(|live| live.running.is_some()) {
                    return;
                }
                state.dequeue(&thread, None, steering)
            };
            let Some(next) = next else { return };
            match adapter.begin(&thread, &next.input, next.client_id.as_deref(), None, None, None).await {
                Ok(prompt) => adapter.put(prompt),
                Err(error) => {
                    // It waits again, in sight, rather than being lost.
                    eprintln!("pocket-acp-adapter: a waiting message was not sent: {}", error.message);
                    adapter.state().requeue(&thread, Queued { steer: false, ..next });
                }
            }
        })
    }

    fn queue_list(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        Ok(json!({"data":self.state().queued(&thread),"nextCursor":null}))
    }

    /// A message for after the running turn. With nothing running there is nothing to wait
    /// for, and it is sent at once.
    async fn queue_add(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let input = params["input"].as_array().ok_or_else(|| RpcError::invalid("input is required"))?;
        // Refused now if it could not be sent later.
        self.blocks(input).await?;
        let (row, idle) = {
            let mut state = self.state();
            let row = state.enqueue(&thread, &params["input"], text(params, "clientUserMessageId"), false);
            (row, state.live.get(&thread).is_none_or(|live| live.running.is_none()))
        };
        if idle {
            self.drain(thread, false).await;
        }
        Ok(json!({"queuedSubmission":row}))
    }

    fn queue_edit(&self, method: &str, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        if !self.state().queue_edit(&thread, method, params) {
            return Err(RpcError::invalid("The queue has changed"));
        }
        Ok(json!({}))
    }

    /// Sends a waiting message now: the one named, else the first.
    async fn queue_start(&self, params: &Value) -> Result<(Value, Prompt), RpcError> {
        let thread = self.known(params)?;
        let gate = self.gate(&thread);
        let _held = gate.lock().await;
        let next = {
            let mut state = self.state();
            if state.live.get(&thread).is_some_and(|live| live.running.is_some()) {
                return Err(RpcError::request("A turn is already running in this conversation"));
            }
            state.dequeue(&thread, text(params, "queuedSubmissionId"), false)
        };
        let next = next.ok_or_else(|| RpcError::invalid("Nothing is waiting under that id"))?;
        match self.begin(&thread, &next.input, next.client_id.as_deref(), None, None, None).await {
            Ok(prompt) => Ok((begun(&prompt.turn), prompt)),
            Err(error) => {
                self.state().requeue(&thread, next);
                Err(error)
            }
        }
    }

    /// The Agent Client Protocol has no way to speak into a running turn. What steers is put
    /// ahead of everything that waits and the turn is stopped: the message goes as soon as the
    /// agent lets go, in a turn of its own, to a session that still holds all the stopped turn did.
    async fn turn_steer(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let input = params["input"].as_array().ok_or_else(|| RpcError::invalid("input is required"))?;
        self.blocks(input).await?;
        let turn = {
            let mut state = self.state();
            let running = state.live.get(&thread).and_then(|live| live.running.as_ref()).filter(|run| !run.cancelled);
            let running = running.map(|run| run.id.clone());
            let Some(turn) = running.filter(|turn| text(params, "expectedTurnId").is_none_or(|asked| asked == turn)) else {
                return Err(RpcError::request("No turn is running to steer"));
            };
            state.enqueue(&thread, &params["input"], text(params, "clientUserMessageId"), true);
            state.cancel(&thread);
            turn
        };
        self.give_up(thread, turn.clone());
        Ok(json!({"turnId":turn}))
    }

    /// A turn told to stop is ended for the agent if the agent does not end it in time.
    fn give_up(&self, thread: String, turn: String) {
        let adapter = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(CANCEL_GRACE).await;
            adapter.state().finish(&thread, &turn, "interrupted", None);
            adapter.drain(thread, true).await;
        });
    }

    /// A new conversation that begins as this one stood (before the turn named, where one is).
    /// An agent that can fork its own session gives the fork everything the session held; for
    /// any other, and for a fork from an earlier turn, the new session is told what was said.
    async fn thread_fork(&self, params: &Value) -> Result<Value, RpcError> {
        let source = self.known(params)?;
        let before = text(params, "beforeTurnId");
        let id = uuid::Uuid::new_v4().to_string();
        let (cwd, session, forks) = {
            let mut state = self.state();
            let from = state.store.metas.get(&source).cloned().ok_or_else(|| RpcError::request("thread not found"))?;
            if let Some(before) = before
                && !state.store.turns(&source).iter().any(|turn| turn["id"] == before)
            {
                return Err(RpcError::invalid("beforeTurnId is not a turn of this conversation"));
            }
            let at = now();
            let meta = Meta {
                id: id.clone(),
                created_at: at,
                updated_at: at,
                archived: false,
                session_id: None,
                usage: None,
                forked_from: Some(source.clone()),
                side: params["attachToSource"] == true,
                carry: true,
                ..from.clone()
            };
            state
                .store
                .fork(&source, meta, before)
                .map_err(|error| RpcError::new(-32603, format!("The conversation could not be recorded: {error:#}")))?;
            state.store.save_index();
            let offered = &state.capabilities["sessionCapabilities"]["fork"];
            let forks = !offered.is_null() && *offered != false;
            // Only the conversation as it stands, at rest, is what the agent's session holds.
            let live = state.live.get(&source).filter(|live| before.is_none() && live.running.is_none());
            (from.cwd, live.map(|live| (live.session.id.clone(), live.acp.clone())), forks)
        };
        let mut own = false;
        if forks && let Some((session, acp)) = session {
            let asked = json!({"sessionId":session,"cwd":cwd,"mcpServers":self.servers(&id)});
            if let Ok(answer) = acp.request("session/fork", asked, Some(SESSION)).await
                && let Some(forked) = answer["sessionId"].as_str().filter(|forked| *forked != session)
            {
                let mut state = self.state();
                state.attach(&id, Session::new(forked, &answer), acp.clone(), false);
                state.carried(&id);
                state.store.save_index();
                own = true;
            }
        }
        let state = self.state();
        if !own {
            state.emit("thread/started", json!({"thread":state.thread(&id, Vec::new())}));
        }
        let turns = if params["excludeTurns"] == true { Vec::new() } else { state.turns(&id) };
        Ok(state.opened(&id, turns))
    }

    /// Makes room in the agent's context. An agent with a command for it (`/compact`,
    /// `/compress`) does it itself, in a turn that is nothing else. For one that has none the
    /// session is let go and a new one is told what was said, as a fork's is.
    async fn compact(&self, params: &Value) -> Result<(Value, Option<Prompt>), RpcError> {
        let thread = self.known(params)?;
        let gate = self.gate(&thread);
        let _held = gate.lock().await;
        let busy = || RpcError::request("A turn is already running in this conversation");
        if self.state().live.get(&thread).is_some_and(|live| live.running.is_some()) {
            return Err(busy());
        }
        let acp = self.ensure_session(&thread).await?;
        let (command, session, meta, closes) = {
            let state = self.state();
            let stopped = || RpcError::agent("agent_unavailable", format!("{} stopped", self.name()));
            let live = state.live.get(&thread).ok_or_else(stopped)?;
            let has = |name: &&str| live.commands.iter().any(|command| command["name"] == *name);
            let command = ["compact", "compress", "summarize"].into_iter().find(has);
            let meta = state.store.metas.get(&thread).cloned().ok_or_else(|| RpcError::request("thread not found"))?;
            let offered = &state.capabilities["sessionCapabilities"]["close"];
            (command, live.session.id.clone(), meta, !offered.is_null() && *offered != false)
        };
        if let Some(command) = command {
            let turn = self.state().begin_compaction(&thread).ok_or_else(busy)?;
            let blocks = vec![json!({"type":"text","text":format!("/{command}")})];
            return Ok((json!({}), Some(Prompt { thread, turn, session, blocks, acp })));
        }
        if self.state().store.turns(&thread).is_empty() {
            // Nothing has been said: there is nothing to make room in.
            return Ok((json!({}), None));
        }
        let fresh = self.new_session(&thread, &meta.cwd, &acp).await?;
        if closes {
            // Nothing waits on the agent letting the old session go.
            let closing = acp.clone();
            tokio::spawn(async move {
                let _ = closing.request("session/close", json!({"sessionId":session}), Some(SETTING)).await;
            });
        }
        {
            let mut state = self.state();
            state.compacted(&thread);
            state.attach(&thread, fresh, acp.clone(), true);
        }
        self.restore(&thread, meta.mode.as_deref(), meta.model.as_deref(), meta.effort.as_deref()).await;
        self.state().store.save_index();
        Ok((json!({}), None))
    }

    /// Announces the turn and puts it to the agent. However the prompt ends, the turn ends.
    fn put(&self, prompt: Prompt) {
        self.state().announce(&prompt.thread);
        let adapter = self.clone();
        tokio::spawn(async move {
            let Prompt { thread, turn, session, blocks, acp } = prompt;
            let name = adapter.name();
            let asked = acp.request("session/prompt", json!({"sessionId":session,"prompt":blocks}), None).await;
            let (status, error) = match &asked {
                Ok(done) => match done["stopReason"].as_str() {
                    Some("cancelled") => ("interrupted", None),
                    Some("max_tokens") => ("failed", Some(format!("{name} stopped: the reply reached the model's output limit"))),
                    Some("max_turn_requests") => {
                        ("failed", Some(format!("{name} stopped: the turn reached its limit of model requests")))
                    }
                    Some("refusal") => ("failed", Some(format!("{name} declined to go on with this request"))),
                    _ => ("completed", None),
                },
                Err(error) => ("failed", Some(adapter.explain(error, &acp).await.message)),
            };
            {
                let mut state = adapter.state();
                if let Ok(done) = &asked {
                    state.spent(&thread, &done["usage"]);
                }
                state.finish(&thread, &turn, status, error);
            }
            // A turn that ended well is followed by what waits; any turn, by what steers.
            adapter.drain(thread, status != "completed").await;
        });
    }

    fn turn_interrupt(&self, params: &Value) -> Result<Value, RpcError> {
        let thread = self.known(params)?;
        let mut state = self.state();
        let running = state.live.get(&thread).and_then(|live| live.running.as_ref()).map(|run| run.id.clone());
        let Some(turn) = running.filter(|turn| text(params, "turnId").is_none_or(|asked| asked == turn)) else {
            // Already over: stopping it again is not an error.
            return Ok(json!({}));
        };
        state.cancel(&thread);
        drop(state);
        self.give_up(thread, turn);
        Ok(json!({}))
    }

    async fn model_list(&self, params: &Value) -> Result<Value, RpcError> {
        if !self.state().catalog.known {
            self.probe().await?;
        }
        let rows = self.state().catalog_rows();
        let from = text(params, "cursor").and_then(|cursor| cursor.parse::<usize>().ok()).unwrap_or(0).min(rows.len());
        let to = (from + params["limit"].as_u64().unwrap_or(100).clamp(1, 1000) as usize).min(rows.len());
        Ok(json!({"data":rows[from..to],"nextCursor":(to < rows.len()).then(|| to.to_string())}))
    }

    /// Learns the models before any conversation exists, from a session opened in this
    /// adapter's own directory and for nothing else. A failure is not tried again at once.
    async fn probe(&self) -> Result<(), RpcError> {
        let mut last = self.0.probe.lock().await;
        if self.state().catalog.known {
            return Ok(());
        }
        if let Some((_, error)) = last.as_ref().filter(|(at, _)| at.elapsed() < PROBE_AGAIN) {
            return Err(error.clone());
        }
        let learned: Result<(), RpcError> = async {
            let acp = self.agent().await?;
            let params = json!({"cwd":self.0.home.to_string_lossy(),"mcpServers":[]});
            let opened = match acp.request("session/new", params, Some(SESSION)).await {
                Ok(opened) => opened,
                Err(error) => return Err(self.explain(&error, &acp).await),
            };
            let session = Session::new(opened["sessionId"].as_str().unwrap_or(""), &opened);
            let closes = {
                let mut state = self.state();
                state.learned(&session);
                !state.capabilities["sessionCapabilities"]["close"].is_null()
            };
            if closes && !session.id.is_empty() {
                let _ = acp.request("session/close", json!({"sessionId":session.id}), Some(SETTING)).await;
            }
            Ok(())
        }
        .await;
        *last = learned.as_ref().err().map(|error| (Instant::now(), error.clone()));
        learned
    }
}
