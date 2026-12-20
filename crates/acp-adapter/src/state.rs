//! Everything the adapter knows at one moment, changed only under one lock and never across
//! an await: the conversations on disk, the sessions an agent has open for them, the turn each
//! is running and the approvals waiting for an answer.
use crate::{
    acp::{Acp, Peer},
    store::{Catalog, Choice, Meta, Store, Usage, fit, now},
    turn::{Ctx, Running, new_id, now_ms},
};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashMap, VecDeque},
    path::PathBuf,
    sync::Arc,
};
use tokio::sync::mpsc;

/// What a `thread/read` may weigh, under the frame the Runtime Host accepts.
const READ_BUDGET: usize = crate::MAX_FRAME - 512 * 1024;

#[derive(Clone, Copy, PartialEq)]
pub(crate) enum What {
    Model,
    Effort,
}

/// A choice a session offers: what it is set to, what it can be set to, and the config option
/// that sets it (none for the older `session/set_model`).
pub(crate) struct Selector {
    pub config: Option<String>,
    pub current: Option<String>,
    pub choices: Vec<Choice>,
}

/// An ACP session and what it last said of its own settings.
pub(crate) struct Session {
    pub id: String,
    options: Vec<Value>,
    models: Value,
    modes: Value,
    /// The mode the session opened in: where leaving plan mode returns to.
    pub first_mode: Option<String>,
}

fn choices(options: &Value) -> Vec<Choice> {
    options
        .as_array()
        .into_iter()
        .flatten()
        // Options come flat or in named groups.
        .flat_map(|option| match option["options"].as_array() {
            Some(group) => group.iter().collect::<Vec<_>>(),
            None => vec![option],
        })
        .filter_map(|option| {
            let id = option["value"].as_str()?;
            Some(Choice {
                id: id.to_owned(),
                name: option["name"].as_str().unwrap_or(id).to_owned(),
                description: option["description"].as_str().unwrap_or("").to_owned(),
            })
        })
        .collect()
}

impl Session {
    pub fn new(id: &str, opened: &Value) -> Self {
        let mut session =
            Self { id: id.to_owned(), options: Vec::new(), models: Value::Null, modes: Value::Null, first_mode: None };
        session.absorb(opened);
        session.first_mode = session.mode().map(str::to_owned);
        session
    }

    pub fn absorb(&mut self, said: &Value) {
        if let Some(options) = said["configOptions"].as_array() {
            self.options = options.clone();
        }
        for (key, slot) in [("models", &mut self.models), ("modes", &mut self.modes)] {
            if said[key].is_object() {
                *slot = said[key].clone();
            }
        }
    }

    pub fn selector(&self, what: What) -> Option<Selector> {
        let (category, names): (&str, &[&str]) = match what {
            What::Model => ("model", &["model"]),
            What::Effort => ("thought_level", &["thought_level", "reasoning_effort", "effort"]),
        };
        let named = |option: &&Value| {
            option["category"].is_null() && option["id"].as_str().is_some_and(|id| names.contains(&id))
        };
        let option = self
            .options
            .iter()
            .find(|option| option["category"] == category)
            .or_else(|| self.options.iter().find(named))
            .filter(|option| option["options"].is_array());
        if let Some(option) = option {
            return Some(Selector {
                config: option["id"].as_str().map(str::to_owned),
                current: option["currentValue"].as_str().map(str::to_owned),
                choices: choices(&option["options"]),
            });
        }
        let models = self.models["availableModels"].as_array().filter(|_| what == What::Model)?;
        Some(Selector {
            config: None,
            current: self.models["currentModelId"].as_str().map(str::to_owned),
            choices: models
                .iter()
                .filter_map(|model| {
                    let id = model["modelId"].as_str()?;
                    Some(Choice {
                        id: id.to_owned(),
                        name: model["name"].as_str().unwrap_or(id).to_owned(),
                        description: model["description"].as_str().unwrap_or("").to_owned(),
                    })
                })
                .collect(),
        })
    }

    /// The agent accepted `value`. Its answer may list every option afresh (a model changes
    /// which efforts there are); where it does not, only the one value is known to have changed.
    pub fn chosen(&mut self, what: What, value: &str, answer: &Value) {
        if answer["configOptions"].is_array() {
            return self.absorb(answer);
        }
        match self.selector(what).and_then(|selector| selector.config) {
            Some(config) => {
                for option in self.options.iter_mut().filter(|option| option["id"] == config.as_str()) {
                    option["currentValue"] = json!(value);
                }
            }
            None if self.models.is_object() => self.models["currentModelId"] = json!(value),
            None => {}
        }
    }

    pub fn mode(&self) -> Option<&str> {
        self.modes["currentModeId"].as_str()
    }

    pub fn offers_mode(&self, id: &str) -> bool {
        self.modes["availableModes"].as_array().is_some_and(|modes| modes.iter().any(|mode| mode["id"] == id))
    }

    pub fn set_mode(&mut self, id: &str) {
        if self.modes.is_object() {
            self.modes["currentModeId"] = json!(id);
        }
    }

    /// The model a thread is said to use. An agent that offers no choice still has one model.
    pub fn model(&self) -> String {
        self.selector(What::Model).and_then(|models| models.current).unwrap_or_else(|| "default".into())
    }

    pub fn effort(&self) -> Option<String> {
        self.selector(What::Effort).and_then(|efforts| efforts.current)
    }
}

fn keep(known: &mut Catalog, home: &std::path::Path, catalog: Catalog) {
    if catalog != *known {
        *known = catalog;
        known.save(home);
    }
}

/// Remembers what a session offers. Only a session just created says what the defaults are.
fn learn(known: &mut Catalog, capabilities: &Value, home: &std::path::Path, session: &Session, fresh: bool) {
    let mut catalog = known.clone();
    catalog.known = true;
    catalog.image = capabilities["promptCapabilities"]["image"] == true;
    for (what, list, default) in [
        (What::Model, &mut catalog.models, &mut catalog.default_model),
        (What::Effort, &mut catalog.efforts, &mut catalog.default_effort),
    ] {
        match session.selector(what) {
            Some(selector) => {
                if fresh || default.is_none() {
                    *default = selector.current;
                }
                *list = selector.choices;
            }
            None if fresh => {
                list.clear();
                *default = None;
            }
            None => {}
        }
    }
    keep(known, home, catalog);
}

/// A thread with a session in this process: what `thread/loaded/list` lists.
pub(crate) struct Live {
    pub session: Session,
    pub acp: Arc<Acp>,
    pub running: Option<Running>,
}

/// A permission the agent is waiting on, asked upward as a Codex approval.
struct Approval {
    thread: String,
    call: String,
    asked: Value,
    options: Value,
    peer: Peer,
}

pub(crate) struct State {
    pub out: mpsc::UnboundedSender<Value>,
    pub home: PathBuf,
    pub agent_id: String,
    pub agent_name: String,
    pub store: Store,
    pub catalog: Catalog,
    /// `agentCapabilities` of the agent now running.
    pub capabilities: Value,
    pub live: HashMap<String, Live>,
    /// ACP session id to thread id.
    pub sessions: HashMap<String, String>,
    approvals: BTreeMap<u64, Approval>,
    next_request: u64,
    /// What a session said before its thread was registered; a new session may speak at once.
    strays: VecDeque<(String, Value)>,
}

impl State {
    pub fn new(out: mpsc::UnboundedSender<Value>, home: PathBuf, id: &str, name: &str, store: Store) -> Self {
        Self {
            out,
            catalog: Catalog::load(&home),
            home,
            agent_id: id.to_owned(),
            agent_name: name.to_owned(),
            store,
            capabilities: Value::Null,
            live: HashMap::new(),
            sessions: HashMap::new(),
            approvals: BTreeMap::new(),
            next_request: 1,
            strays: VecDeque::new(),
        }
    }

    pub fn emit(&self, method: &str, params: Value) {
        let _ = self.out.send(json!({"method":method,"params":params}));
    }

    pub fn status(&self, thread: &str) -> Value {
        match self.live.get(thread) {
            None => json!({"type":"notLoaded"}),
            Some(live) if live.running.is_none() => json!({"type":"idle"}),
            Some(_) => {
                let waiting = self.approvals.values().any(|approval| approval.thread == thread);
                json!({"type":"active","activeFlags":if waiting { vec!["waitingOnApproval"] } else { vec![] }})
            }
        }
    }

    fn status_changed(&self, thread: &str) {
        self.emit("thread/status/changed", json!({"threadId":thread,"status":self.status(thread)}));
    }

    /// Codex's `Thread`. The caller has checked that the thread exists.
    pub fn thread(&self, id: &str, turns: Vec<Value>) -> Value {
        let Some(meta) = self.store.metas.get(id) else { return Value::Null };
        json!({
            "id":meta.id,"preview":meta.preview,"ephemeral":false,"modelProvider":self.agent_id,
            "createdAt":meta.created_at,"updatedAt":meta.updated_at,"status":self.status(id),
            "path":null,"cwd":meta.cwd,"cliVersion":crate::VERSION,"source":"appServer",
            "agentNickname":null,"agentRole":null,"gitInfo":null,"name":meta.name,
            "model":meta.model,"reasoningEffort":meta.effort,
            "tokenUsage":meta.usage.as_ref().map(Usage::token_usage),"turns":turns
        })
    }

    /// What `thread/start` and `thread/resume` answer: the thread and the settings in force.
    /// The agent asks before it acts and nothing here confines it, which is what is said.
    pub fn opened(&self, id: &str, turns: Vec<Value>) -> Value {
        let meta = self.store.metas.get(id);
        json!({
            "thread":self.thread(id, turns),
            "model":meta.and_then(|meta| meta.model.as_deref()),
            "reasoningEffort":meta.and_then(|meta| meta.effort.as_deref()),
            "modelProvider":self.agent_id,
            "cwd":meta.map(|meta| meta.cwd.as_str()),
            "approvalPolicy":"on-request","approvalsReviewer":"user","sandbox":{"type":"dangerFullAccess"}
        })
    }

    /// The turns of a thread: those on disk, the running one as it stands in memory.
    pub fn turns(&self, thread: &str) -> Vec<Value> {
        let mut turns = self.store.turns(thread);
        if let Some(run) = self.live.get(thread).and_then(|live| live.running.as_ref()) {
            match turns.iter_mut().find(|turn| turn["id"] == run.id.as_str()) {
                Some(turn) => *turn = run.turn(),
                None => turns.push(run.turn()),
            }
        }
        fit(&mut turns, READ_BUDGET);
        turns
    }

    /// What the agent said of itself when it started.
    pub fn greeted(&mut self, hello: &Value) {
        self.capabilities = hello["agentCapabilities"].clone();
        let mut catalog = self.catalog.clone();
        for (slot, key) in [(&mut catalog.agent_name, "name"), (&mut catalog.agent_version, "version")] {
            if let Some(value) = hello["agentInfo"][key].as_str().filter(|value| !value.is_empty()) {
                *slot = Some(value.to_owned());
            }
        }
        keep(&mut self.catalog, &self.home, catalog);
    }

    /// A new thread on a session just opened for it.
    pub fn create(&mut self, id: &str, cwd: &str, session: Session, acp: Arc<Acp>) -> anyhow::Result<()> {
        let at = now();
        self.store.put(Meta {
            id: id.to_owned(),
            cwd: cwd.to_owned(),
            created_at: at,
            updated_at: at,
            session_id: Some(session.id.clone()),
            model: Some(session.model()),
            effort: session.effort(),
            ..Meta::default()
        })?;
        self.store.save_index();
        self.attach(id, session, acp, true);
        Ok(())
    }

    /// The thread now has a session: it is loaded. `fresh` says the session was created just
    /// now, rather than restored with what it had.
    pub fn attach(&mut self, thread: &str, session: Session, acp: Arc<Acp>, fresh: bool) {
        let generation = acp.generation;
        let (mine, others): (VecDeque<_>, VecDeque<_>) =
            std::mem::take(&mut self.strays).into_iter().partition(|(id, _)| *id == session.id);
        self.strays = others;
        self.sessions.retain(|_, known| known != thread);
        self.sessions.insert(session.id.clone(), thread.to_owned());
        if let Some(meta) = self.store.metas.get(thread).filter(|meta| meta.session_id.as_ref() != Some(&session.id)) {
            let meta = Meta { session_id: Some(session.id.clone()), ..meta.clone() };
            self.record(meta);
        }
        if fresh {
            // What a new session opens with are the agent's defaults. The thread keeps what it
            // was set to: the caller sets the session to that next.
            learn(&mut self.catalog, &self.capabilities, &self.home, &session, true);
        }
        self.live.insert(thread.to_owned(), Live { session, acp, running: None });
        if fresh {
            for (_, update) in mine {
                self.apply(generation, thread, &update);
            }
        } else {
            self.settle(thread);
        }
        self.emit("thread/started", json!({"thread":self.thread(thread, Vec::new())}));
    }

    fn record(&mut self, meta: Meta) {
        if let Err(error) = self.store.put(meta) {
            eprintln!("pocket-acp-adapter: thread not recorded: {error:#}");
        }
    }

    /// Brings the thread's recorded model and effort in line with its session's, and says so.
    pub fn settle(&mut self, thread: &str) {
        let Self { live, catalog, capabilities, home, .. } = self;
        let Some(live) = live.get(thread) else { return };
        let (model, effort) = (Some(live.session.model()), live.session.effort());
        learn(catalog, capabilities, home, &live.session, false);
        let Some(meta) = self.store.metas.get(thread).filter(|meta| meta.model != model || meta.effort != effort)
        else {
            return;
        };
        self.record(Meta { model: model.clone(), effort: effort.clone(), ..meta.clone() });
        self.emit("thread/settings/updated", json!({"threadId":thread,"threadSettings":{"model":model,"effort":effort}}));
    }

    /// `model/list`: one row per model the agent offers, each with the efforts it offers now.
    /// An agent that offers no choice of model is listed as the one model it is.
    pub fn catalog_rows(&self) -> Vec<Value> {
        let catalog = &self.catalog;
        let efforts: Vec<Value> = catalog
            .efforts
            .iter()
            .map(|effort| {
                let description = if effort.description.is_empty() { &effort.name } else { &effort.description };
                json!({"reasoningEffort":effort.id,"description":description})
            })
            .collect();
        let only = [Choice { id: "default".into(), name: self.agent_name.clone(), description: String::new() }];
        let models = if catalog.models.is_empty() { &only[..] } else { &catalog.models[..] };
        let default = catalog.default_model.as_deref().filter(|id| models.iter().any(|model| model.id == *id));
        let default = default.unwrap_or(&models[0].id);
        let effort = catalog.default_effort.as_deref().or(catalog.efforts.first().map(|effort| effort.id.as_str()));
        models
            .iter()
            .map(|model| {
                json!({
                    "id":model.id,"model":model.id,"displayName":model.name,"description":model.description,
                    "supportedReasoningEfforts":efforts,"defaultReasoningEffort":effort,
                    "inputModalities":if catalog.image { vec!["text", "image"] } else { vec!["text"] },
                    "isDefault":model.id == default,"hidden":false
                })
            })
            .collect()
    }

    pub fn learned(&mut self, session: &Session) {
        learn(&mut self.catalog, &self.capabilities, &self.home, session, true);
    }

    /// A `session/update` from the agent started as `generation`.
    pub fn update(&mut self, generation: u64, params: &Value) {
        let Some(session) = params["sessionId"].as_str() else { return };
        let update = &params["update"];
        match self.sessions.get(session).cloned() {
            Some(thread) => self.apply(generation, &thread, update),
            // A session being loaded replays its past, which is already on disk here; one just
            // created can only be saying what it is set to.
            None if matches!(
                update["sessionUpdate"].as_str(),
                Some("config_option_update" | "current_mode_update" | "session_info_update" | "usage_update")
            ) =>
            {
                if self.strays.len() >= 32 {
                    self.strays.pop_front();
                }
                self.strays.push_back((session.to_owned(), update.clone()));
            }
            None => {}
        }
    }

    fn apply(&mut self, generation: u64, thread: &str, update: &Value) {
        if self.live.get(thread).is_none_or(|live| live.acp.generation != generation) {
            return;
        }
        match update["sessionUpdate"].as_str().unwrap_or("") {
            "agent_message_chunk" => self.step(thread, |run, ctx| run.message_chunk(ctx, update)),
            "agent_thought_chunk" => self.step(thread, |run, ctx| run.thought_chunk(ctx, update)),
            "tool_call" | "tool_call_update" => self.step(thread, |run, ctx| run.tool(ctx, update)),
            "plan" => self.step(thread, |run, ctx| run.plan(ctx, update)),
            "usage_update" => self.usage(thread, update),
            "session_info_update" => {
                if let Some(title) = update["title"].as_str().map(str::trim).filter(|title| !title.is_empty()) {
                    self.rename(thread, title, false);
                }
            }
            "config_option_update" => {
                if let Some(live) = self.live.get_mut(thread) {
                    live.session.absorb(update);
                    self.settle(thread);
                }
            }
            "current_mode_update" => {
                if let (Some(live), Some(mode)) = (self.live.get_mut(thread), update["currentModeId"].as_str()) {
                    live.session.set_mode(mode);
                }
            }
            // `user_message_chunk` (ours, said back), `available_commands_update`, and whatever a
            // later protocol adds.
            _ => {}
        }
    }

    fn step(&mut self, thread: &str, step: impl FnOnce(&mut Running, &mut Ctx)) {
        self.in_turn(thread, step);
    }

    /// Runs `step` on the thread's running turn. What an agent says outside a turn is not a turn's.
    fn in_turn<T>(&mut self, thread: &str, step: impl FnOnce(&mut Running, &mut Ctx) -> T) -> Option<T> {
        let Self { out, store, live, agent_id, .. } = self;
        let run = live.get_mut(thread)?.running.as_mut()?;
        let cwd = store.metas.get(thread).map(|meta| meta.cwd.clone()).unwrap_or_default();
        Some(step(run, &mut Ctx { out, store, thread, cwd: &cwd, agent: agent_id }))
    }

    fn usage(&mut self, thread: &str, update: &Value) {
        let (Some(meta), Some(used)) = (self.store.metas.get_mut(thread), update["used"].as_u64()) else {
            return;
        };
        let usage = meta.usage.get_or_insert_with(Usage::default);
        usage.used = used;
        usage.size = update["size"].as_u64().filter(|size| *size > 0).unwrap_or(usage.size);
        self.usage_changed(thread);
    }

    /// What a finished prompt says it spent, where the agent says.
    pub fn spent(&mut self, thread: &str, spent: &Value) {
        let Some(meta) = self.store.metas.get_mut(thread).filter(|_| spent.is_object()) else { return };
        let usage = meta.usage.get_or_insert_with(Usage::default);
        let count = |key: &str| spent[key].as_u64().unwrap_or(0);
        usage.input += count("inputTokens");
        usage.cached += count("cachedReadTokens");
        usage.output += count("outputTokens");
        usage.reasoning += count("thoughtTokens");
        self.usage_changed(thread);
    }

    fn usage_changed(&self, thread: &str) {
        let turn = self.live.get(thread).and_then(|live| live.running.as_ref()).map(|run| run.id.as_str());
        let usage = self.store.metas.get(thread).and_then(|meta| meta.usage.as_ref());
        self.emit(
            "thread/tokenUsage/updated",
            json!({"threadId":thread,"turnId":turn,"tokenUsage":usage.map(Usage::token_usage)}),
        );
    }

    /// Names the thread. A name the reader gave stays against a title the agent thinks of later.
    pub fn rename(&mut self, thread: &str, name: &str, by_reader: bool) {
        let Some(meta) = self.store.metas.get(thread) else { return };
        if (meta.named && !by_reader) || (meta.name.as_deref() == Some(name) && meta.named == by_reader) {
            return;
        }
        let name: String = name.chars().take(200).collect();
        self.record(Meta { name: Some(name.clone()), named: by_reader || meta.named, ..meta.clone() });
        self.emit("thread/name/updated", json!({"threadId":thread,"threadName":name}));
    }

    /// `session/request_permission`: asked upward as the approval Codex would ask for.
    pub fn permission(&mut self, generation: u64, peer: &Peer, asked: Value, params: &Value) {
        let cancelled = json!({"outcome":{"outcome":"cancelled"}});
        let thread = params["sessionId"].as_str().and_then(|session| self.sessions.get(session)).cloned();
        let Some(thread) = thread.filter(|thread| {
            self.live.get(thread).is_some_and(|live| {
                live.acp.generation == generation && live.running.as_ref().is_some_and(|run| !run.cancelled)
            })
        }) else {
            return peer.respond(&asked, cancelled);
        };
        let Some((method, mut request, call)) = self.in_turn(&thread, |run, ctx| run.permission(ctx, params)).flatten()
        else {
            return peer.respond(&asked, cancelled);
        };
        let id = self.next_request;
        self.next_request += 1;
        request["threadId"] = json!(thread);
        let approval =
            Approval { thread: thread.clone(), call, asked, options: params["options"].clone(), peer: peer.clone() };
        self.approvals.insert(id, approval);
        self.status_changed(&thread);
        let _ = self.out.send(json!({"id":id,"method":method,"params":request}));
    }

    /// The reader's answer to an approval, given back as the agent's own option id.
    pub fn answer(&mut self, id: u64, result: &Value) {
        let Some(approval) = self.approvals.remove(&id) else { return };
        let pick = |kinds: &[&str]| {
            let options = approval.options.as_array()?;
            kinds.iter().find_map(|kind| options.iter().find(|option| option["kind"] == *kind))?.get("optionId")
        };
        let decision = result["decision"].as_str().unwrap_or("cancel");
        let option = match decision {
            "accept" => pick(&["allow_once", "allow_always"]),
            "acceptForSession" => pick(&["allow_always", "allow_once"]),
            "decline" => pick(&["reject_once", "reject_always"]),
            _ => None,
        };
        let refused = !matches!(decision, "accept" | "acceptForSession");
        let stop = option.is_none() && decision != "decline";
        match option {
            Some(option) => approval.peer.respond(&approval.asked, json!({"outcome":{"outcome":"selected","optionId":option}})),
            None => approval.peer.respond(&approval.asked, json!({"outcome":{"outcome":"cancelled"}})),
        }
        if refused {
            self.step(&approval.thread, |run, _| run.decline(&approval.call));
        }
        self.emit("serverRequest/resolved", json!({"threadId":approval.thread,"requestId":id}));
        if stop {
            // "Cancel the task", or an answer that says nothing usable: the turn is stopped.
            self.cancel(&approval.thread);
        }
        self.status_changed(&approval.thread);
    }

    /// Asks the agent to stop the running turn, and withdraws what it was waiting to be allowed.
    /// The turn ends when the agent says so. False when nothing is running.
    pub fn cancel(&mut self, thread: &str) -> bool {
        let Some(live) = self.live.get_mut(thread) else { return false };
        let Some(run) = live.running.as_mut() else { return false };
        run.cancelled = true;
        live.acp.peer.notify("session/cancel", json!({"sessionId":live.session.id}));
        self.dismiss(thread);
        true
    }

    fn dismiss(&mut self, thread: &str) {
        let ids: Vec<u64> =
            self.approvals.iter().filter(|(_, approval)| approval.thread == thread).map(|(id, _)| *id).collect();
        for id in ids {
            if let Some(approval) = self.approvals.remove(&id) {
                approval.peer.respond(&approval.asked, json!({"outcome":{"outcome":"cancelled"}}));
                self.emit("serverRequest/resolved", json!({"threadId":thread,"requestId":id}));
            }
        }
    }

    /// Starts a turn on a loaded, idle thread and records its first item, the reader's message.
    /// Nothing is announced yet: the reply to `turn/start` goes out first.
    pub fn begin(&mut self, thread: &str, input: &Value, client: Option<&str>) -> Option<String> {
        let at = now();
        let mut run = Running::new(at);
        let mut message = json!({"type":"userMessage","id":new_id(),"content":input,
            "startedAtMs":now_ms(),"completedAtMs":now_ms()});
        if let Some(client) = client {
            message["clientId"] = json!(client);
        }
        let turn = json!({"id":run.id,"status":"inProgress","error":null,"startedAt":at,"completedAt":null,"durationMs":null});
        let records = [json!({"k":"turn","turn":turn}), json!({"k":"item","turnId":run.id,"item":message})];
        let text: Vec<&str> = input
            .as_array()
            .into_iter()
            .flatten()
            .filter(|part| part["type"] == "text")
            .filter_map(|part| part["text"].as_str())
            .collect();
        let text = text.join("\n");
        let mut meta = self.store.metas.get(thread)?.clone();
        meta.updated_at = at;
        if meta.preview.is_empty() {
            meta.preview = text.trim().chars().take(240).collect();
        }
        let title = text.lines().map(str::trim).find(|line| !line.is_empty()).filter(|_| meta.name.is_none());
        let title: Option<String> = title.map(|line| line.chars().take(80).collect());
        let live = self.live.get_mut(thread).filter(|live| live.running.is_none())?;
        let id = run.id.clone();
        run.items.push(message);
        live.running = Some(run);
        if let Err(error) = self.store.append(thread, &records) {
            eprintln!("pocket-acp-adapter: turn not recorded: {error:#}");
        }
        self.record(meta);
        if let Some(title) = title {
            self.rename(thread, &title, false);
        }
        Some(id)
    }

    pub fn announce(&self, thread: &str) {
        let Some(run) = self.live.get(thread).and_then(|live| live.running.as_ref()) else { return };
        self.status_changed(thread);
        let turn = json!({"id":run.id,"items":[],"status":"inProgress","error":null,"startedAt":run.started_at});
        self.emit("turn/started", json!({"threadId":thread,"turn":turn}));
        for method in ["item/started", "item/completed"] {
            self.emit(method, json!({"threadId":thread,"turnId":run.id,"item":run.items[0]}));
        }
    }

    /// The turn is over. Whatever was still open in it is closed the same way, and the thread
    /// is idle again. A turn already ended (the agent answered after it was given up on) is left alone.
    pub fn finish(&mut self, thread: &str, turn: &str, status: &str, error: Option<String>) {
        let running = self.live.get(thread).and_then(|live| live.running.as_ref());
        let Some(cancelled) = running.filter(|run| run.id == turn).map(|run| run.cancelled) else { return };
        // A turn the reader stopped was interrupted, whatever the agent then called its end.
        let (status, error) = if cancelled && status != "completed" { ("interrupted", None) } else { (status, error) };
        self.dismiss(thread);
        self.step(thread, |run, ctx| run.close(ctx, status));
        let Some(run) = self.live.get_mut(thread).and_then(|live| live.running.take()) else { return };
        let (at, duration) = (now(), run.clock.elapsed().as_millis() as u64);
        let error = error.map(|message| json!({"message":message,"codexErrorInfo":null,"additionalDetails":null}));
        let end = json!({"k":"end","turnId":run.id,"status":status,"error":error,"completedAt":at,"durationMs":duration});
        if let Err(error) = self.store.append(thread, &[end]) {
            eprintln!("pocket-acp-adapter: turn end not recorded: {error:#}");
        }
        if let Some(meta) = self.store.metas.get(thread) {
            self.record(Meta { updated_at: at, ..meta.clone() });
        }
        self.store.save_index();
        let turn = json!({"id":run.id,"items":[],"status":status,"error":error,
            "startedAt":run.started_at,"completedAt":at,"durationMs":duration});
        self.emit("turn/completed", json!({"threadId":thread,"turn":turn}));
        self.status_changed(thread);
    }

    /// The agent started as `generation` is gone, and every session it held with it.
    pub fn agent_closed(&mut self, generation: u64) {
        let gone: Vec<String> = self
            .live
            .iter()
            .filter(|(_, live)| live.acp.generation == generation)
            .map(|(thread, _)| thread.clone())
            .collect();
        for thread in gone {
            let running = self.live.get(&thread).and_then(|live| live.running.as_ref()).map(|run| run.id.clone());
            if let Some(turn) = running {
                let why = self.live.get(&thread).and_then(|live| live.acp.last_words());
                let why = why.map(|words| format!(": {words}")).unwrap_or_default();
                self.finish(&thread, &turn, "failed", Some(format!("{} stopped unexpectedly{why}", self.agent_name)));
            }
            if let Some(live) = self.live.remove(&thread) {
                self.sessions.remove(&live.session.id);
            }
            self.emit("thread/closed", json!({"threadId":thread}));
            self.status_changed(&thread);
        }
    }
}
