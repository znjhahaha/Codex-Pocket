//! Everything the adapter knows at one moment, changed only under one lock and never across
//! an await: the conversations on disk, the sessions an agent has open for them, the turn each
//! is running and the approvals waiting for an answer.
use crate::{
    acp::{Acp, Peer},
    digest,
    store::{Catalog, Choice, Meta, Queued, Store, Usage, clip, fit, now},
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
    /// How far the agent acts without asking, or that it only plans.
    Mode,
}

/// Said upward when a thread's mode, or the modes it can be put in, change.
pub(crate) const MODE_UPDATED: &str = "thread/agentMode/updated";
/// Said upward when the commands a thread's agent takes after a slash change.
pub(crate) const COMMANDS_UPDATED: &str = "thread/agentCommands/updated";

/// The commands an agent says a session takes (`available_commands_update`), each by its name,
/// what it does and what it wants after it. They are the agent's, kept as given and within bounds.
fn commands(list: &Value) -> Vec<Value> {
    let listed = list.as_array().into_iter().flatten().take(200);
    listed
        .filter_map(|command| {
            let name = command["name"].as_str().map(|name| name.trim().trim_start_matches('/')).filter(|name| {
                !name.is_empty() && name.len() <= 64 && !name.contains(char::is_whitespace)
            })?;
            let description = clip(command["description"].as_str().unwrap_or("").trim(), 300).0;
            let hint = command["input"]["hint"].as_str().map(|hint| clip(hint.trim(), 120).0).filter(|hint| !hint.is_empty());
            Some(json!({"name":name,"description":description,"hint":hint}))
        })
        .collect()
}

/// A choice a session offers: what it is set to, what it can be set to, and the config option
/// that sets it (none for the older `session/set_model` and `session/set_mode`).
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
    /// The mode a plan preset took the session out of: where the next turn without one puts it back.
    pub plan_from: Option<String>,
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
            Self { id: id.to_owned(), options: Vec::new(), models: Value::Null, modes: Value::Null, plan_from: None };
        session.absorb(opened);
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
            What::Mode => ("mode", &["mode"]),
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
        // The older shape: a list of its own, set by a request of its own.
        let (list, current, key) = match what {
            What::Model => (&self.models["availableModels"], &self.models["currentModelId"], "modelId"),
            What::Mode => (&self.modes["availableModes"], &self.modes["currentModeId"], "id"),
            What::Effort => (&Value::Null, &Value::Null, ""),
        };
        let listed: Vec<Choice> = list
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|entry| {
                let id = entry[key].as_str()?;
                Some(Choice {
                    id: id.to_owned(),
                    name: entry["name"].as_str().unwrap_or(id).to_owned(),
                    description: entry["description"].as_str().unwrap_or("").to_owned(),
                })
            })
            .collect();
        if let Some(option) = option {
            let mut choices = choices(&option["options"]);
            // An agent that says its modes both ways describes them in the older list.
            for choice in choices.iter_mut().filter(|choice| choice.description.is_empty()) {
                if let Some(known) = listed.iter().find(|known| known.id == choice.id) {
                    choice.description = known.description.clone();
                    if choice.name == choice.id {
                        choice.name = known.name.clone();
                    }
                }
            }
            return Some(Selector {
                config: option["id"].as_str().map(str::to_owned),
                current: option["currentValue"].as_str().map(str::to_owned),
                choices,
            });
        }
        list.is_array().then(|| Selector { config: None, current: current.as_str().map(str::to_owned), choices: listed })
    }

    /// The agent accepted `value`. Its answer may list every option afresh (a model changes
    /// which efforts there are); where it does not, only the one value is known to have changed.
    pub fn chosen(&mut self, what: What, value: &str, answer: &Value) {
        if answer["configOptions"].is_array() {
            self.absorb(answer);
        } else if let Some(config) = self.selector(what).and_then(|selector| selector.config) {
            for option in self.options.iter_mut().filter(|option| option["id"] == config.as_str()) {
                option["currentValue"] = json!(value);
            }
        } else if what == What::Model && self.models.is_object() {
            self.models["currentModelId"] = json!(value);
        }
        // An agent that says its modes both ways is in one mode, not two.
        if what == What::Mode && self.modes.is_object() {
            self.modes["currentModeId"] = json!(value);
        }
    }

    pub fn mode(&self) -> Option<String> {
        self.selector(What::Mode).and_then(|modes| modes.current)
    }

    pub fn offers_mode(&self, id: &str) -> bool {
        self.selector(What::Mode).is_some_and(|modes| modes.choices.iter().any(|mode| mode.id == id))
    }

    /// The agent says the session is in this mode now, by its own doing or as it was asked.
    pub fn set_mode(&mut self, id: &str) {
        self.chosen(What::Mode, id, &Value::Null);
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
        (What::Mode, &mut catalog.modes, &mut catalog.default_mode),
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
    /// What the session takes after a slash, as the agent last listed it.
    pub commands: Vec<Value>,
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
    /// What a session being brought in says as the agent loads it (its replay), by its session id.
    pub importing: HashMap<String, Vec<Value>>,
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
            importing: HashMap::new(),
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

    /// The modes a thread can be put in and the one it is in: its session's where it has one,
    /// else what the agent last offered and what the thread was last in. Null where there are none.
    pub fn modes(&self, thread: &str) -> Value {
        let (current, available) = match self.live.get(thread) {
            Some(live) => match live.session.selector(What::Mode) {
                Some(modes) => (modes.current, modes.choices),
                None => return Value::Null,
            },
            None => (self.store.metas.get(thread).and_then(|meta| meta.mode.clone()), self.catalog.modes.clone()),
        };
        if available.is_empty() {
            return Value::Null;
        }
        let current = current.filter(|id| available.iter().any(|mode| mode.id == *id));
        json!({"current":current,"available":available})
    }

    /// The mode for a thread that has no session: kept for the one it gets. False when the
    /// agent is not known to offer it.
    pub fn keep_mode(&mut self, thread: &str, mode: &str) -> bool {
        if !self.catalog.modes.iter().any(|known| known.id == mode) {
            return false;
        }
        let kept = self.store.metas.get(thread).filter(|meta| meta.mode.as_deref() != Some(mode)).cloned();
        if let Some(meta) = kept {
            self.record(Meta { mode: Some(mode.to_owned()), ..meta });
            self.store.save_index();
            self.emit(MODE_UPDATED, json!({"threadId":thread,"agentModes":self.modes(thread)}));
        }
        true
    }

    /// Codex's `Thread`, and beside it the agent's modes. The caller has checked that the thread exists.
    pub fn thread(&self, id: &str, turns: Vec<Value>) -> Value {
        let Some(meta) = self.store.metas.get(id) else { return Value::Null };
        let mut thread = json!({
            "id":meta.id,"preview":meta.preview,"ephemeral":false,"modelProvider":self.agent_id,
            "createdAt":meta.created_at,"updatedAt":meta.updated_at,"status":self.status(id),
            "path":null,"cwd":meta.cwd,"cliVersion":crate::VERSION,"source":"appServer",
            "agentNickname":null,"agentRole":null,"gitInfo":null,"name":meta.name,
            "model":meta.model,"reasoningEffort":meta.effort,
            "tokenUsage":meta.usage.as_ref().map(Usage::token_usage),"turns":turns,
            "forkedFromId":meta.forked_from
        });
        let modes = self.modes(id);
        if !modes.is_null() {
            thread["agentModes"] = modes;
        }
        // Brought in from a session begun elsewhere: said, so that it can be told apart where it is listed.
        if meta.imported {
            thread["imported"] = json!(true);
        }
        // Its own session's commands; before it has a session, those the agent last listed anywhere.
        let commands = self.live.get(id).map(|live| &live.commands).filter(|commands| !commands.is_empty()).unwrap_or(&self.catalog.commands);
        if !commands.is_empty() {
            thread["agentCommands"] = json!(commands);
        }
        thread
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
            mode: session.mode(),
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
        self.live.insert(thread.to_owned(), Live { session, acp, running: None, commands: Vec::new() });
        if fresh {
            for (_, update) in mine {
                self.apply(generation, thread, &update);
            }
        } else {
            // A restored session is put in what the thread was set to; the commands it listed on the way are its own.
            for (_, update) in mine.iter().filter(|(_, update)| update["sessionUpdate"] == "available_commands_update") {
                self.apply(generation, thread, update);
            }
            self.settle(thread);
        }
        self.emit("thread/started", json!({"thread":self.thread(thread, Vec::new())}));
    }

    fn record(&mut self, meta: Meta) {
        if let Err(error) = self.store.put(meta) {
            eprintln!("pocket-acp-adapter: thread not recorded: {error:#}");
        }
    }

    /// Brings the thread's recorded model, effort and mode in line with its session's, and says
    /// what changed.
    pub fn settle(&mut self, thread: &str) {
        let Self { live, catalog, capabilities, home, .. } = self;
        let Some(live) = live.get(thread) else { return };
        let session = &live.session;
        let (model, effort, mode) = (Some(session.model()), session.effort(), session.mode());
        let offered = catalog.modes.clone();
        learn(catalog, capabilities, home, session, false);
        let relisted = offered != catalog.modes;
        let Some(meta) = self.store.metas.get(thread).cloned() else { return };
        let (set, moved) = (meta.model != model || meta.effort != effort, meta.mode != mode);
        if set || moved {
            self.record(Meta { model: model.clone(), effort: effort.clone(), mode, ..meta });
        }
        if set {
            self.emit("thread/settings/updated", json!({"threadId":thread,"threadSettings":{"model":model,"effort":effort}}));
        }
        if moved || relisted {
            self.emit(MODE_UPDATED, json!({"threadId":thread,"agentModes":self.modes(thread)}));
        }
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
            // A session being brought in replays its past, which is what is being brought in.
            None if self.importing.contains_key(session) => {
                if let Some(said) = self.importing.get_mut(session) {
                    said.push(update.clone());
                }
            }
            // A session being loaded replays its past, which is already on disk here; one just
            // created can only be saying what it is set to.
            None if matches!(
                update["sessionUpdate"].as_str(),
                Some(
                    "config_option_update" | "current_mode_update" | "session_info_update" | "usage_update"
                        | "available_commands_update"
                )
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
            "agent_message_chunk" => self.told(thread, |run, ctx| run.message_chunk(ctx, update)),
            "agent_thought_chunk" => self.told(thread, |run, ctx| run.thought_chunk(ctx, update)),
            "tool_call" | "tool_call_update" => self.told(thread, |run, ctx| run.tool(ctx, update)),
            "plan" => self.told(thread, |run, ctx| run.plan(ctx, update)),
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
                    self.settle(thread);
                }
            }
            "available_commands_update" => {
                let listed = commands(&update["availableCommands"]);
                if let Some(live) = self.live.get_mut(thread).filter(|live| live.commands != listed) {
                    live.commands = listed.clone();
                    self.emit(COMMANDS_UPDATED, json!({"threadId":thread,"agentCommands":listed}));
                    if !listed.is_empty() {
                        let catalog = Catalog { commands: listed, ..self.catalog.clone() };
                        keep(&mut self.catalog, &self.home, catalog);
                    }
                }
            }
            // `user_message_chunk` (ours, said back), and whatever a later protocol adds.
            _ => {}
        }
    }

    fn step(&mut self, thread: &str, step: impl FnOnce(&mut Running, &mut Ctx)) {
        self.in_turn(thread, step);
    }

    /// What the agent says and does in its turn. While it compacts the conversation all of that
    /// is the compaction, which is the turn's one item: a reader is shown a turn that is nothing else.
    fn told(&mut self, thread: &str, step: impl FnOnce(&mut Running, &mut Ctx)) {
        self.in_turn(thread, |run, ctx| {
            if !run.compacts() {
                step(run, ctx);
            }
        });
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
    pub fn begin(&mut self, thread: &str, input: &Value, client: Option<&str>, carried: bool) -> Option<String> {
        let at = now();
        let mut run = Running::new(at);
        run.carried = carried;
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
        // What Pocket put ahead of a message is not what the conversation is known by.
        let text = text.join("\n");
        let text = digest::without_context(&text);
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

    /// A conversation the agent kept of a session begun elsewhere, brought in as a thread: its header, and the
    /// turns the agent's replay of it (`updates`, as loading the session said them) comes to. Each message of the
    /// reader begins a turn, and what the agent did and said after it is that turn's, made into items the way a
    /// turn's live updates are. Nothing of it is announced: a turn that is over has no one watching it run.
    pub fn import(&mut self, mut meta: Meta, updates: &[Value]) -> anyhow::Result<()> {
        let (id, cwd, at) = (meta.id.clone(), meta.cwd.clone(), meta.updated_at);
        // The preview and, where there is none, the name are what the reader said first.
        let user = |update: &&Value| update["sessionUpdate"] == "user_message_chunk";
        let first: String = updates.iter().skip_while(|update| !user(update)).take_while(user).map(|update| crate::turn::words(&update["content"])).collect();
        let first = digest::without_context(&first).trim().to_owned();
        meta.preview = first.chars().take(240).collect();
        if meta.name.is_none() {
            meta.name = first.lines().map(str::trim).find(|line| !line.is_empty()).map(|line| line.chars().take(80).collect());
        }
        self.store.put(meta)?;
        let agent_id = self.agent_id.clone();
        let agent_id = agent_id.as_str();
        let store = &mut self.store;
        // What a turn would announce goes nowhere: the receiver is gone before anything is sent.
        let quiet = mpsc::unbounded_channel::<Value>().0;
        let mut run: Option<Running> = None;
        let mut said = String::new();
        let open = |store: &mut Store, said: &mut String| -> anyhow::Result<Running> {
            let mut run = Running::new(at);
            let turn = json!({"id":run.id,"status":"inProgress","error":null,"startedAt":at,"completedAt":null,"durationMs":null});
            let mut records = vec![json!({"k":"turn","turn":turn})];
            if !said.is_empty() {
                let ms = now_ms();
                let message = json!({"type":"userMessage","id":new_id(),"content":[{"type":"text","text":std::mem::take(said)}],"startedAtMs":ms,"completedAtMs":ms});
                records.push(json!({"k":"item","turnId":run.id,"item":message}));
                run.items.push(message);
            }
            store.append(&id, &records)?;
            Ok(run)
        };
        let close = |store: &mut Store, mut run: Running| -> anyhow::Result<()> {
            run.close(&mut Ctx { out: &quiet, store, thread: &id, cwd: &cwd, agent: agent_id }, "completed");
            store.append(&id, &[json!({"k":"end","turnId":run.id,"status":"completed","error":null,"completedAt":at,"durationMs":0})])
        };
        for update in updates {
            match update["sessionUpdate"].as_str().unwrap_or("") {
                "user_message_chunk" => {
                    let text = crate::turn::words(&update["content"]);
                    if text.is_empty() {
                        continue;
                    }
                    // The reader speaking after the agent did ends the turn before.
                    if said.is_empty() && let Some(done) = run.take() {
                        close(store, done)?;
                    }
                    said.push_str(&text);
                }
                kind @ ("agent_message_chunk" | "agent_thought_chunk" | "tool_call" | "tool_call_update" | "plan") => {
                    if !said.is_empty() || run.is_none() {
                        if let Some(done) = run.take() {
                            close(store, done)?;
                        }
                        run = Some(open(store, &mut said)?);
                    }
                    let Some(live) = run.as_mut() else { continue };
                    let ctx = &mut Ctx { out: &quiet, store, thread: &id, cwd: &cwd, agent: agent_id };
                    match kind {
                        "agent_message_chunk" => live.message_chunk(ctx, update),
                        "agent_thought_chunk" => live.thought_chunk(ctx, update),
                        "plan" => live.plan(ctx, update),
                        _ => live.tool(ctx, update),
                    }
                }
                _ => {}
            }
        }
        // What the reader said last, with nothing after it, is a turn of its own.
        if !said.is_empty() {
            if let Some(done) = run.take() {
                close(store, done)?;
            }
            run = Some(open(store, &mut said)?);
        }
        if let Some(done) = run.take() {
            close(store, done)?;
        }
        self.store.save_index();
        Ok(())
    }

    /// Starts the turn in which the agent compacts the conversation, on a loaded, idle thread.
    /// Nobody said anything: the turn's first item is the compaction itself.
    pub fn begin_compaction(&mut self, thread: &str) -> Option<String> {
        let at = now();
        let mut run = Running::new(at);
        run.compact();
        let turn = json!({"id":run.id,"status":"inProgress","error":null,"startedAt":at,"completedAt":null,"durationMs":null});
        let live = self.live.get_mut(thread).filter(|live| live.running.is_none())?;
        let id = run.id.clone();
        live.running = Some(run);
        if let Err(error) = self.store.append(thread, &[json!({"k":"turn","turn":turn})]) {
            eprintln!("pocket-acp-adapter: turn not recorded: {error:#}");
        }
        Some(id)
    }

    /// A compaction done here and not by the agent, said as a turn that is nothing else, begun
    /// and ended at once. The context the thread was using is the old session's and is gone.
    pub fn compacted(&mut self, thread: &str) {
        let (at, turn, ms) = (now(), new_id(), now_ms());
        let item = json!({"type":"contextCompaction","id":new_id(),"startedAtMs":ms,"completedAtMs":ms});
        let head = json!({"id":turn,"status":"inProgress","error":null,"startedAt":at,"completedAt":null,"durationMs":null});
        let records = [
            json!({"k":"turn","turn":head}),
            json!({"k":"item","turnId":turn,"item":item}),
            json!({"k":"end","turnId":turn,"status":"completed","error":null,"completedAt":at,"durationMs":0}),
        ];
        if let Err(error) = self.store.append(thread, &records) {
            eprintln!("pocket-acp-adapter: compaction not recorded: {error:#}");
        }
        if let Some(meta) = self.store.metas.get(thread).cloned() {
            let usage = meta.usage.clone().map(|usage| Usage { used: 0, ..usage });
            self.record(Meta { updated_at: at, usage, ..meta });
        }
        self.store.save_index();
        let begun = json!({"id":turn,"items":[],"status":"inProgress","error":null,"startedAt":at});
        self.emit("turn/started", json!({"threadId":thread,"turn":begun}));
        for method in ["item/started", "item/completed"] {
            self.emit(method, json!({"threadId":thread,"turnId":turn,"item":item}));
        }
        let ended = json!({"id":turn,"items":[],"status":"completed","error":null,"startedAt":at,"completedAt":at,"durationMs":0});
        self.emit("turn/completed", json!({"threadId":thread,"turn":ended}));
        self.emit("thread/compacted", json!({"threadId":thread,"turnId":turn}));
        self.usage_changed(thread);
    }

    pub fn announce(&self, thread: &str) {
        let Some(run) = self.live.get(thread).and_then(|live| live.running.as_ref()) else { return };
        self.status_changed(thread);
        let turn = json!({"id":run.id,"items":[],"status":"inProgress","error":null,"startedAt":run.started_at});
        self.emit("turn/started", json!({"threadId":thread,"turn":turn}));
        // The reader's message is whole at once; a compaction stays open until its turn ends.
        let methods: &[&str] = if run.compacts() { &["item/started"] } else { &["item/started", "item/completed"] };
        for method in methods {
            self.emit(method, json!({"threadId":thread,"turnId":run.id,"item":run.items[0]}));
        }
    }

    /// What the next prompt of this thread is to be led by: the conversation so far, where the
    /// agent's session was not there for it.
    pub fn carry(&self, thread: &str) -> Option<String> {
        self.store.metas.get(thread).filter(|meta| meta.carry)?;
        let said = digest::digest(&self.store.turns(thread), digest::BUDGET)?;
        Some(format!(
            "{} kind=\"history\">\nThis conversation was begun in an earlier session, which is gone. What was said in it follows, \
             for you to go on from; do not repeat it back.\n\n{said}{}",
            digest::CONTEXT_OPEN,
            digest::CONTEXT_CLOSE
        ))
    }

    /// The thread's session was not there for what was said, where anything was: the next prompt says it.
    pub fn carries(&mut self, thread: &str) {
        let Some(meta) = self.store.metas.get(thread).filter(|meta| !meta.carry).cloned() else { return };
        if !self.store.turns(thread).is_empty() {
            self.record(Meta { carry: true, ..meta });
        }
    }

    /// The thread's session holds the conversation after all.
    pub fn carried(&mut self, thread: &str) {
        if let Some(meta) = self.store.metas.get(thread).filter(|meta| meta.carry).cloned() {
            self.record(Meta { carry: false, ..meta });
        }
    }

    /// What waits in a thread for its turn to end, as `thread/queue/list` gives it. A message
    /// that steers is on its way already and is not listed.
    pub fn queued(&self, thread: &str) -> Vec<Value> {
        self.store.queues.get(thread).into_iter().flatten().filter(|entry| !entry.steer).map(Queued::row).collect()
    }

    fn queue_changed(&mut self, thread: &str) {
        if self.store.queues.get(thread).is_some_and(Vec::is_empty) {
            self.store.queues.remove(thread);
        }
        self.store.save_queues();
        self.emit("thread/queue/changed", json!({"threadId":thread}));
    }

    /// Adds a message to those waiting: last, or with `steer` ahead of all that merely wait.
    pub fn enqueue(&mut self, thread: &str, input: &Value, client: Option<&str>, steer: bool) -> Value {
        let entry =
            Queued { id: new_id(), input: input.clone(), client_id: client.map(str::to_owned), created_at: now(), steer };
        let row = entry.row();
        let waiting = self.store.queues.entry(thread.to_owned()).or_default();
        let at = if steer { waiting.iter().take_while(|known| known.steer).count() } else { waiting.len() };
        waiting.insert(at, entry);
        self.queue_changed(thread);
        row
    }

    /// Changes what a waiting message says, takes one out, or puts them in another order.
    /// False when the queue is not as the request takes it to be.
    pub fn queue_edit(&mut self, thread: &str, method: &str, params: &Value) -> bool {
        let Some(waiting) = self.store.queues.get_mut(thread) else { return false };
        let at = params["queuedSubmissionId"].as_str().and_then(|id| waiting.iter().position(|entry| entry.id == id && !entry.steer));
        let done = match (method, at) {
            ("thread/queue/update", Some(at)) if params["input"].is_array() => {
                waiting[at].input = params["input"].clone();
                true
            }
            ("thread/queue/delete", Some(at)) => {
                waiting.remove(at);
                true
            }
            ("thread/queue/reorder", _) => {
                let order: Vec<&str> = params["queuedSubmissionIds"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
                let place = |entry: &Queued| order.iter().position(|id| *id == entry.id);
                let plain = waiting.iter().filter(|entry| !entry.steer).count();
                let complete = order.len() == plain && waiting.iter().filter(|entry| !entry.steer).all(|entry| place(entry).is_some());
                if complete {
                    waiting.sort_by_key(|entry| if entry.steer { 0 } else { 1 + place(entry).unwrap_or(0) });
                }
                complete
            }
            _ => false,
        };
        if done {
            self.queue_changed(thread);
        }
        done
    }

    /// Takes a waiting message to send it: the one named, else the first. With `steering`, only
    /// one that steers.
    pub fn dequeue(&mut self, thread: &str, named: Option<&str>, steering: bool) -> Option<Queued> {
        let waiting = self.store.queues.get_mut(thread)?;
        let at = match named {
            Some(id) => waiting.iter().position(|entry| entry.id == id)?,
            None => 0,
        };
        if waiting.get(at).is_none_or(|entry| steering && !entry.steer) {
            return None;
        }
        let entry = waiting.remove(at);
        self.queue_changed(thread);
        Some(entry)
    }

    /// Puts back, first, a message that could not be sent after all.
    pub fn requeue(&mut self, thread: &str, entry: Queued) {
        self.store.queues.entry(thread.to_owned()).or_default().insert(0, entry);
        self.queue_changed(thread);
    }

    /// The turn is over. Whatever was still open in it is closed the same way, and the thread
    /// is idle again. A turn already ended (the agent answered after it was given up on) is left alone.
    pub fn finish(&mut self, thread: &str, turn: &str, status: &str, error: Option<String>) {
        let running = self.live.get(thread).and_then(|live| live.running.as_ref());
        let Some(cancelled) = running.filter(|run| run.id == turn).map(|run| run.cancelled) else { return };
        // A turn the reader stopped was interrupted, whatever the agent then called its end.
        let (status, error) = if cancelled && status != "completed" { ("interrupted", None) } else { (status, error) };
        self.dismiss(thread);
        let compacted = self.live.get(thread).and_then(|live| live.running.as_ref()).is_some_and(Running::compacts);
        self.step(thread, |run, ctx| run.close(ctx, status));
        let Some(run) = self.live.get_mut(thread).and_then(|live| live.running.take()) else { return };
        if run.carried && status != "failed" {
            // The agent has been told what was said; a prompt that failed may never have reached it.
            self.carried(thread);
        }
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
        if compacted && status == "completed" {
            self.emit("thread/compacted", json!({"threadId":thread,"turnId":run.id}));
        }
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
