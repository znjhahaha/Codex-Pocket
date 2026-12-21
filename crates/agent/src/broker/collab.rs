//! Conversations that work together. One is handed on to another agent, which goes on from what
//! was said; or one gives another a task: its reader does, or the agent itself through Pocket's
//! MCP server (`collab_mcp`). Either way the other end is an ordinary conversation of its own,
//! begun as a phone would begin it and on that phone's behalf, whose first message is led by the
//! context it needs (`<pocket-context>`). What is kept here is only who is linked to whom and how
//! the far end stands, so that both conversations can show it.
use super::*;
use pocket_acp_adapter::digest;
use std::path::Path;

const FILE: &str = "collab.json";
/// Links kept; the oldest go first.
const KEPT: usize = 400;
const NOTE: usize = 16_000;
const RESULT: usize = 8_000;
/// Tasks one conversation may have under way at once.
const CHILDREN: usize = 6;
/// What a task given by a reader is told of the conversation it comes from.
const TASK_CONTEXT: usize = 8_000;
/// How long a link to Codex waits for Pocket's own Codex, started for it, to be listed.
const CODEX_START: Duration = Duration::from_secs(45);

/// One end of a link: a conversation, whose it is, and what it is called.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(super) struct End {
    pub store: String,
    pub thread: String,
    /// `codex`, or another agent's id.
    pub agent: String,
    pub name: String,
    pub title: String,
}

#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(super) struct Link {
    pub id: String,
    /// `handoff`: `to` goes on with the work of `from`. `delegate`: `to` does a task for `from`.
    pub kind: String,
    /// `user`, or `agent` for a task the agent of `from` gave by itself.
    pub by: String,
    pub from: End,
    pub to: End,
    /// What the reader, or the agent, asked of the far end.
    pub note: String,
    /// `starting`, `running`, `waiting` (on the reader), `completed`, `failed`, `interrupted`.
    pub status: String,
    /// The turn of `to` the status is of.
    pub turn: Option<String>,
    /// What that turn last said: its answer, once it has ended.
    pub result: Option<String>,
    /// Why the far end could not be begun, as a refusal's code.
    pub error: Option<String>,
    pub created_at: u64,
    pub updated_at: u64,
}

impl Link {
    fn under_way(&self) -> bool {
        matches!(self.status.as_str(), "starting" | "running" | "waiting")
    }
    /// A task as the agent that gave it reads it.
    fn task(&self) -> Value {
        json!({"task_id":self.id,"agent":self.to.agent,"agent_name":self.to.name,"title":self.to.title,"status":self.status,
            "result":if self.under_way() { None } else { self.result.as_deref() },"error":self.error})
    }
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Saved {
    links: Vec<Link>,
    /// The device that last wrote to a conversation, by store and thread: who a task that
    /// conversation's agent gives is begun for.
    drivers: BTreeMap<String, String>,
}

pub(super) struct Collab {
    path: PathBuf,
    saved: std::sync::Mutex<Saved>,
}

fn place(store: &str, thread: &str) -> String {
    format!("{store}\n{thread}")
}

/// A name or title inside the context's opening tag: one line, nothing that would end the tag.
pub(super) fn attribute(text: &str) -> String {
    let plain: String = text.chars().map(|c| if c.is_control() || matches!(c, '"' | '<' | '>') { ' ' } else { c }).collect();
    plain.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(80).collect()
}

pub(super) fn clipped(text: &str, limit: usize) -> String {
    pocket_acp_adapter::store::clip(text.trim(), limit).0
}

/// The first message of the far end: what Pocket says of where it comes from, then what was asked.
fn opening(link: &Link, said: Option<&str>) -> String {
    let (from, title) = (&link.from.name, &link.from.title);
    let intro = match (link.kind.as_str(), link.by.as_str()) {
        ("handoff", _) => format!(
            "This conversation is handed over to you from {from}, which worked on it in this same project folder; the files are as that work left them. \
             What was said there follows, for you to go on from. Do not repeat it back."
        ),
        (_, "agent") => format!(
            "This task is given to you by {from}, an AI coding agent working in another conversation (\"{title}\") in this same project folder. \
             It sees none of your steps, only your final answer: end with a clear, self-contained account of what you found or changed."
        ),
        _ => format!(
            "This task comes from another conversation (\"{title}\", with {from}) in this same project folder; what was last said there follows. \
             Do the task below, and end with a clear, self-contained account of what you found or changed: that is what is taken back."
        ),
    };
    let body = match said {
        Some(said) => format!("{intro}\n\n{said}"),
        None => format!("{intro}\n"),
    };
    format!(
        "{} kind=\"{}\" from=\"{}\" agent=\"{}\" title=\"{}\">\n{body}{}\n\n{}",
        digest::CONTEXT_OPEN,
        if link.kind == "handoff" { "handoff" } else { "task" },
        attribute(from),
        attribute(&link.from.agent),
        attribute(title),
        digest::CONTEXT_CLOSE,
        link.note.trim()
    )
}

/// What a conversation is called: its name, else the first line of what began it.
/// The folder as another program is given it. Codex writes a Windows folder as the system gives its
/// full name (`\\?\D:\work`); a shell or a tool another agent starts there may not take that spelling,
/// and `D:\work` names the same folder. Anything else (a share, a path of another system) is left as it is.
pub(super) fn plain_folder(cwd: &str) -> String {
    match cwd.strip_prefix(r"\\?\") {
        Some(rest) if rest.as_bytes().first().is_some_and(u8::is_ascii_alphabetic) && rest.as_bytes().get(1) == Some(&b':') => rest.to_owned(),
        _ => cwd.to_owned(),
    }
}
pub(super) fn titled(thread: &Value) -> String {
    let named = thread["name"].as_str().map(str::trim).filter(|name| !name.is_empty());
    let first = || digest::without_context(thread["preview"].as_str().unwrap_or("")).lines().map(str::trim).find(|line| !line.is_empty());
    named.or_else(first).unwrap_or("").chars().take(80).collect()
}

impl Collab {
    pub(super) fn open(state: &Path) -> Self {
        let path = state.join(FILE);
        let saved = storage::read_physical(&path, 16 * 1024 * 1024).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
        Self { path, saved: std::sync::Mutex::new(saved) }
    }
    fn held(&self) -> std::sync::MutexGuard<'_, Saved> {
        self.saved.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn save(&self, saved: &Saved) {
        let _ = serde_json::to_vec(saved).map_err(Into::into).and_then(|bytes| storage::atomic_write(&self.path, &bytes));
    }
    /// `device` wrote to this conversation: it is the one driving it.
    pub(super) fn drove(&self, store: &str, thread: &str, device: &str) {
        let mut saved = self.held();
        if saved.drivers.get(&place(store, thread)).map(String::as_str) != Some(device) {
            if saved.drivers.len() >= 4096 {
                saved.drivers.clear();
            }
            saved.drivers.insert(place(store, thread), device.to_owned());
            self.save(&saved);
        }
    }
    fn driver(&self, store: &str, thread: &str) -> Option<String> {
        self.held().drivers.get(&place(store, thread)).cloned()
    }
    pub(super) fn links(&self) -> Vec<Link> {
        self.held().links.clone()
    }
    fn link(&self, id: &str) -> Option<Link> {
        self.held().links.iter().find(|link| link.id == id).cloned()
    }
    fn put(&self, link: &Link) {
        let mut saved = self.held();
        match saved.links.iter_mut().find(|known| known.id == link.id) {
            Some(known) => *known = link.clone(),
            None => saved.links.push(link.clone()),
        }
        let over = saved.links.len().saturating_sub(KEPT);
        saved.links.drain(..over);
        self.save(&saved);
    }
    /// What a native said of a conversation that is the far end of a link: the link as it now
    /// stands, where that changed how it stands. What the far end says as it goes is kept and
    /// not announced: only where it has got to is.
    pub(super) fn observe(&self, store: &str, event: &Value) -> Option<Link> {
        let method = event["method"].as_str()?;
        let asks = method.ends_with("/requestApproval") || method == "item/tool/requestUserInput" || method == "mcpServer/elicitation/request";
        if !asks && !matches!(method, "turn/started" | "turn/completed" | "item/completed" | "serverRequest/resolved") {
            return None;
        }
        let params = &event["params"];
        let thread = params["threadId"].as_str()?;
        let mut saved = self.held();
        let link = saved.links.iter_mut().rev().find(|link| link.to.thread == thread && link.to.store == store)?;
        let before = (link.status.clone(), link.turn.clone());
        match method {
            "turn/started" => {
                link.status = "running".into();
                link.turn = params["turn"]["id"].as_str().map(str::to_owned);
                link.error = None;
            }
            "item/completed" => {
                let item = &params["item"];
                if let Some(text) = item["text"].as_str().filter(|text| item["type"] == "agentMessage" && !text.trim().is_empty()) {
                    link.result = Some(clipped(text, RESULT));
                }
                return None;
            }
            "turn/completed" => {
                let turn = &params["turn"];
                link.status = match turn["status"].as_str() {
                    Some("failed") => "failed",
                    Some("interrupted") => "interrupted",
                    _ => "completed",
                }
                .into();
                link.turn = turn["id"].as_str().map(str::to_owned).or(link.turn.take());
            }
            "serverRequest/resolved" if link.status == "waiting" => link.status = "running".into(),
            _ if asks => link.status = "waiting".into(),
            _ => {}
        }
        if before == (link.status.clone(), link.turn.clone()) {
            return None;
        }
        link.updated_at = storage::now();
        let changed = link.clone();
        self.save(&saved);
        Some(changed)
    }
}

impl Broker {
    fn collab_changed(&self, link: &Link) {
        let _ = self.notifications.send(json!({"method":"collab/changed","params":{"link":link}}));
    }
    /// Every link, oldest first. A phone shows those of the conversation in front of it.
    pub(super) fn collab_list(&self, p: &Value) -> Result<Value> {
        if p.as_object().is_none_or(|o| !o.is_empty()) {
            return Err(classify(anyhow::anyhow!("Invalid collaboration list"), Code::InvalidParams));
        }
        Ok(json!({"data":self.collab.links()}))
    }
    /// The runtime a conversation a phone names is read through. One shown from what was saved
    /// (`history:<store>`) has no runtime of its own: any Codex runtime of its store reads it.
    pub(super) async fn collab_source(&self, runtime: &str) -> Result<String> {
        let Some(store) = runtime.strip_prefix("history:") else { return Ok(runtime.to_owned()) };
        let state = self.state.lock().await;
        let codex = |r: &&Runtime| r.rpc.online() && r.store == store && r.role.agent().is_none() && !r.role.is_auxiliary() && !r.role.assistant_private();
        let found = state.runtimes.iter().filter(|(_, r)| codex(r)).max_by_key(|(_, r)| r.role.serves_cli_sessions());
        found.map(|(id, _)| id.clone()).ok_or_else(|| classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline))
    }
    /// Whose a runtime's conversations are: `codex`, or the agent it hosts, with the name shown for it.
    pub(super) async fn collab_owner(&self, runtime: &str) -> Result<(String, String, String)> {
        let state = self.state.lock().await;
        let r = state.runtimes.get(runtime).filter(|r| r.rpc.online()).ok_or_else(|| classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline))?;
        let agent = r.role.agent().unwrap_or("codex").to_owned();
        let name = r.role.agent_name().unwrap_or("Codex").to_owned();
        Ok((r.store.clone(), agent, name))
    }
    /// The name an agent goes by.
    pub(super) async fn collab_name(&self, agent: &str) -> String {
        if agent == "codex" {
            return "Codex".into();
        }
        self.agent_catalogue(false).await.iter().find(|known| known.id == agent).map_or_else(|| agent.to_owned(), |known| known.name.clone())
    }
    /// `{runtimeId, threadId, agent, kind, note}` from a phone: the conversation in front of it is
    /// handed to `agent`, or gives it a task. Answers when the far end has been begun, or could not be.
    pub(super) async fn collab_start(&self, device: &str, p: &Value) -> Result<Value> {
        let invalid = || classify(anyhow::anyhow!("Invalid collaboration request"), Code::InvalidParams);
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "runtimeId" | "threadId" | "agent" | "kind" | "note" | "commandId")));
        let kind = p["kind"].as_str().filter(|kind| matches!(*kind, "handoff" | "delegate")).ok_or_else(invalid)?;
        let to = p["agent"].as_str().filter(|agent| *agent == "codex" || crate::agents::valid_id(agent)).ok_or_else(invalid)?;
        let note = p["note"].as_str().map(str::trim).unwrap_or("");
        let (runtime, thread) = (field(p, "runtimeId")?, field(p, "threadId")?);
        if !known || note.len() > NOTE || !crate::settings::valid_thread(thread) || (kind == "delegate" && note.is_empty()) {
            return Err(invalid());
        }
        let source = self.collab_source(runtime).await?;
        self.reject_coordinator_access(&source, Some(thread)).await?;
        let (store, agent, name) = self.collab_owner(&source).await?;
        let from = End { store, thread: thread.to_owned(), agent, name, title: String::new() };
        let note = if note.is_empty() { "Carry on from where this left off." } else { note };
        let link = self.collab_begin(from, to, kind, "user", note).await?;
        let link = self.collab_run(link, device, &source).await;
        Ok(json!({"link":link}))
    }
    /// Records a link whose far end is yet to be begun. A conversation that is itself doing a
    /// task for another gives none, and none has more than a few under way.
    async fn collab_begin(&self, from: End, to: &str, kind: &str, by: &str, note: &str) -> Result<Link> {
        let links = self.collab.links();
        if kind == "delegate" {
            let nested = links.iter().any(|link| link.kind == "delegate" && link.to.thread == from.thread && link.to.store == from.store);
            let busy = links.iter().filter(|link| link.kind == "delegate" && link.from.thread == from.thread && link.from.store == from.store && link.under_way()).count();
            if (nested && by == "agent") || busy >= CHILDREN {
                return Err(classify(anyhow::anyhow!("This conversation cannot give another task now"), Code::Rejected));
            }
        }
        let now = storage::now();
        let link = Link {
            id: uuid::Uuid::new_v4().to_string(),
            kind: kind.into(),
            by: by.into(),
            from,
            to: End { agent: to.into(), name: self.collab_name(to).await, ..End::default() },
            note: note.into(),
            status: "starting".into(),
            created_at: now,
            updated_at: now,
            ..Link::default()
        };
        self.collab.put(&link);
        self.collab_changed(&link);
        Ok(link)
    }
    /// Begins the far end of `link` for `device`, and records how that went.
    async fn collab_run(&self, mut link: Link, device: &str, source: &str) -> Link {
        if let Err(error) = self.collab_open(&mut link, device, source).await {
            eprintln!("Collaboration {} could not be begun: {error:#}", link.id);
            link.status = "failed".into();
            link.error = Some(crate::error::code(&error).as_str().into());
        }
        // What the far end has said since it began is the observer's to keep.
        if let Some(known) = self.collab.link(&link.id).filter(|known| known.turn == link.turn && link.status == "running") {
            link.status = known.status;
            link.result = known.result;
        }
        link.updated_at = storage::now();
        self.collab.put(&link);
        self.collab_changed(&link);
        link
    }
    /// Where a conversation of Codex's is begun: in the runtime the source is in where that is
    /// Codex's, else where Pocket's own sessions run, started if need be, else the desktop's.
    pub(super) async fn collab_codex(&self, source: &str) -> Result<String> {
        let found = {
            let state = self.state.lock().await;
            let codex = |r: &Runtime| r.rpc.online() && r.role.agent().is_none() && !r.role.is_auxiliary() && !r.role.assistant_private();
            let own = state.runtimes.get(source).filter(|r| codex(r)).map(|_| source.to_owned());
            own.or_else(|| state.runtimes.iter().find(|(_, r)| codex(r) && r.role.serves_cli_sessions()).map(|(id, _)| id.clone()))
        };
        if let Some(found) = found {
            return Ok(found);
        }
        // Pocket's own Codex is started where it is not running. It is not usable at once: it is
        // listed when discovery has checked it, a few seconds on, and the link waits for that.
        let starting = match self.ensure_runtime(&json!({"source":"cli"})).await {
            Ok(ready) => match ready["runtimeId"].as_str() {
                Some(id) => return Ok(id.to_owned()),
                None => ready["phase"] == "starting_cli",
            },
            Err(error) => crate::error::code(&error).as_str() == "operation_in_progress",
        };
        let until = tokio::time::Instant::now() + CODEX_START;
        while starting && tokio::time::Instant::now() < until {
            tokio::time::sleep(Duration::from_millis(300)).await;
            let state = self.state.lock().await;
            let cli = |r: &Runtime| r.rpc.online() && r.role.agent().is_none() && r.role.serves_cli_sessions();
            if let Some((id, _)) = state.runtimes.iter().find(|(_, r)| cli(r)) {
                return Ok(id.clone());
            }
        }
        let state = self.state.lock().await;
        let desktop = state.runtimes.iter().find(|(_, r)| r.rpc.online() && r.role.agent().is_none() && !r.role.is_auxiliary() && !r.role.assistant_private());
        desktop.map(|(id, _)| id.clone()).ok_or_else(|| classify(anyhow::anyhow!("No Codex runtime is running"), Code::RuntimeOffline))
    }
    async fn collab_open(&self, link: &mut Link, device: &str, source: &str) -> Result<()> {
        let native = |runtime: &str, method: &str, params: Value| json!({"runtimeId":runtime,"method":method,"params":params});
        // A task an agent gives says all the far end needs; anything else takes what was said along.
        let carried = link.by != "agent";
        let read = self.native_request(device, &native(source, "thread/read", json!({"threadId":link.from.thread,"includeTurns":carried}))).await?;
        let thread = &read["thread"];
        let cwd = plain_folder(thread["cwd"].as_str().filter(|cwd| !cwd.is_empty()).context("Conversation has no folder")?);
        link.from.title = titled(thread);
        let budget = if link.kind == "handoff" { digest::BUDGET } else { TASK_CONTEXT };
        let said = carried.then(|| thread["turns"].as_array().and_then(|turns| digest::digest(turns, budget))).flatten();
        if link.kind == "handoff" && said.is_none() {
            return Err(classify(anyhow::anyhow!("Nothing has been said to hand over"), Code::Rejected));
        }
        let target = if link.to.agent == "codex" {
            self.collab_codex(source).await?
        } else {
            self.ensure_agent(&link.to.agent).await?["runtimeId"].as_str().context("Agent runtime unavailable")?.to_owned()
        };
        link.to.store = self.collab_owner(&target).await?.0;
        let started = self.native_request(device, &native(&target, "thread/start", json!({"cwd":cwd}))).await?;
        link.to.thread = started["thread"]["id"].as_str().filter(|id| !id.is_empty()).context("The new conversation has no identity")?.to_owned();
        // Known by what it is for: the work it goes on with, or the task it was given.
        let first = link.note.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or("");
        link.to.title = if link.kind == "handoff" && !link.from.title.is_empty() { link.from.title.clone() } else { first.chars().take(80).collect() };
        self.collab.put(link);
        let input = json!([{"type":"text","text":opening(link, said.as_deref())}]);
        let sent = json!({"threadId":link.to.thread,"input":input,"clientUserMessageId":uuid::Uuid::new_v4().to_string()});
        let turn = self.native_request(device, &native(&target, "turn/start", sent)).await?;
        // Named once its first turn is under way: the work is not kept waiting for a name.
        if !link.to.title.is_empty() {
            let _ = self.native_request(device, &native(&target, "thread/name/set", json!({"threadId":link.to.thread,"name":link.to.title}))).await;
        }
        link.turn = turn["turn"]["id"].as_str().map(str::to_owned);
        link.status = "running".into();
        Ok(())
    }
    /// The runtime a conversation at the far end of a link is in now.
    pub(super) async fn collab_runtime(&self, end: &End) -> Result<String> {
        let state = self.state.lock().await;
        let online = |r: &&Runtime| r.rpc.online() && r.store == end.store && !r.role.is_auxiliary();
        let loaded = state.runtimes.iter().find(|(_, r)| online(r) && r.loaded.contains(&end.thread));
        loaded.or_else(|| state.runtimes.iter().find(|(_, r)| online(r))).map(|(id, _)| id.clone())
            .ok_or_else(|| classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline))
    }
    /// What Pocket's MCP server asks for the agent of one conversation (`agent`, `thread`): the
    /// agents a task can be given to, a task begun, the tasks it has given, and a word to or a
    /// stop of one of them. Tasks are begun for the phone that is driving the conversation.
    pub async fn collab_local(self: &Arc<Self>, method: &str, p: &Value) -> Result<Value> {
        let invalid = || classify(anyhow::anyhow!("Invalid collaboration request"), Code::InvalidParams);
        let agent = p["agent"].as_str().filter(|agent| crate::agents::valid_id(agent)).ok_or_else(invalid)?;
        let thread = p["thread"].as_str().filter(|thread| crate::settings::valid_thread(thread)).ok_or_else(invalid)?;
        let (store, runtime, name) = {
            let state = self.state.lock().await;
            let found = state.runtimes.iter().find(|(_, r)| r.rpc.online() && r.role.agent() == Some(agent));
            let (id, r) = found.ok_or_else(|| classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline))?;
            (r.store.clone(), id.clone(), r.role.agent_name().unwrap_or(agent).to_owned())
        };
        let mine = |link: &Link| link.kind == "delegate" && link.from.thread == thread && link.from.store == store;
        let task = |id: &Value| {
            let id = id.as_str().unwrap_or("");
            self.collab.links().into_iter().find(|link| link.id == id && mine(link)).ok_or_else(|| classify(anyhow::anyhow!("No such task"), Code::NotFound))
        };
        let driver = || async {
            let device = self.collab.driver(&store, thread).ok_or_else(|| classify(anyhow::anyhow!("No phone is driving this conversation"), Code::Rejected))?;
            if !self.device_exists(&device).await {
                return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
            }
            Ok(device)
        };
        match method {
            "collab/agents" => {
                let mut data = vec![json!({"id":"codex","name":"Codex"})];
                data.extend(self.agent_catalogue(false).await.iter().filter(|known| known.command.is_some()).map(|known| json!({"id":known.id,"name":known.name})));
                Ok(json!({"data":data}))
            }
            "collab/tasks" => Ok(json!({"data":self.collab.links().iter().filter(|link| mine(link)).map(Link::task).collect::<Vec<_>>()})),
            "collab/read" => Ok(json!({"task":task(&p["taskId"])?.task()})),
            "collab/delegate" => {
                let to = p["to"].as_str().filter(|to| *to == "codex" || crate::agents::valid_id(to)).ok_or_else(invalid)?;
                let note = p["task"].as_str().map(str::trim).filter(|task| !task.is_empty() && task.len() <= NOTE).ok_or_else(invalid)?;
                let device = driver().await?;
                let from = End { store: store.clone(), thread: thread.to_owned(), agent: agent.to_owned(), name, title: String::new() };
                let link = self.collab_begin(from, to, "delegate", "agent", note).await?;
                // The far end may take a while to begin (an agent to start, a session to open): the agent is not kept waiting for it.
                let (broker, begun) = (self.clone(), link.clone());
                tokio::spawn(async move { broker.collab_run(begun, &device, &runtime).await });
                Ok(json!({"task":link.task()}))
            }
            "collab/send" => {
                let link = task(&p["taskId"])?;
                let message = p["message"].as_str().map(str::trim).filter(|message| !message.is_empty() && message.len() <= NOTE).ok_or_else(invalid)?;
                if link.under_way() || link.to.thread.is_empty() {
                    return Err(classify(anyhow::anyhow!("The task is still under way"), Code::OperationInProgress));
                }
                let (device, target) = (driver().await?, self.collab_runtime(&link.to).await?);
                let sent = json!({"threadId":link.to.thread,"input":[{"type":"text","text":message}],"clientUserMessageId":uuid::Uuid::new_v4().to_string()});
                self.native_request(&device, &json!({"runtimeId":target,"method":"turn/start","params":sent})).await?;
                Ok(json!({"task":self.collab.link(&link.id).unwrap_or(link).task()}))
            }
            "collab/stop" => {
                let link = task(&p["taskId"])?;
                if link.under_way() && !link.to.thread.is_empty() {
                    let (device, target) = (driver().await?, self.collab_runtime(&link.to).await?);
                    let stop = json!({"threadId":link.to.thread,"turnId":link.turn});
                    self.native_request(&device, &json!({"runtimeId":target,"method":"turn/interrupt","params":stop})).await?;
                }
                Ok(json!({"task":self.collab.link(&link.id).unwrap_or(link).task()}))
            }
            _ => Err(classify(anyhow::anyhow!("Unsupported collaboration request"), Code::Unsupported)),
        }
    }
}
