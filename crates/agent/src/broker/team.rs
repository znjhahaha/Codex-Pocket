//! A conversation with a team in it. The conversation is an ordinary one, and its agent leads:
//! what the reader says without addressing anyone goes to it as it always did. Each member is a
//! role (a name, the agent that plays it, what its part is) with a conversation of its own in the
//! same folder, begun the first time it is addressed. The reader addresses members with `@name`
//! in the one conversation, and what each answers is read there; each is told, ahead of its next
//! turn, what was said since its last (`<pocket-context kind="team">`). A member, or the lead,
//! addresses another by beginning a line of its final answer with `@name`: that member is started
//! with it, within bounds. Kept here is who is in which conversation, how each stands, and what
//! was said in brief, so that it can be told on. Nothing is begun from the computer's own window:
//! it lists the teams, stops a member and keeps the roles, and that is all.
use super::collab::{End, attribute, clipped, titled};
use super::*;
use pocket_acp_adapter::digest;
use std::collections::VecDeque;
use std::path::Path;

const FILE: &str = "teams.json";
/// Conversations with a team kept; the ones longest untouched go first.
const ROOMS: usize = 200;
const MEMBERS: usize = 8;
const NAME: usize = 24;
const BRIEF: usize = 2_000;
const TEMPLATES: usize = 40;
/// What is kept of what was said in one conversation, and of each saying.
const LOG: usize = 120;
const SAID: usize = 6_000;
/// What a member is told of what was said since its last turn.
const SINCE: usize = 8_000;
const ASK: usize = 16_000;
/// How far members may pass work on by themselves from one thing the reader said: this many
/// steps deep, and this many members started in all.
const DEPTH: u32 = 2;
const CHAIN: u32 = 10;
/// What may wait for one member that is at work.
const WAITING: usize = 4;
/// How long after a refusal a member's turn is asked for once more.
const REFUSED: Duration = Duration::from_millis(1500);
const LEAD: &str = "lead";
const USER: &str = "user";

/// A part in a team: what it is called, the agent that plays it, and what it is to do.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub(super) struct Role {
    pub name: String,
    /// `codex`, or another agent's id.
    pub agent: String,
    pub model: Option<String>,
    /// Its part, in the reader's words.
    pub brief: String,
}

/// What one thing the reader said has led to: members pass work on within it.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Chain {
    id: String,
    depth: u32,
}

/// Something asked of a member: by the reader (`user`), the lead (`lead`) or another member.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
pub(super) struct Ask {
    /// One for all the members a message addresses, so that it is shown once.
    id: String,
    by: String,
    text: String,
    chain: Chain,
}

#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Member {
    name: String,
    agent: String,
    agent_name: String,
    model: Option<String>,
    brief: String,
    /// Its own conversation: none until it is first addressed.
    store: String,
    thread: String,
    /// `idle`, `starting`, `running`, `waiting` (on the reader), `failed`.
    status: String,
    turn: Option<String>,
    /// Why it could not be started, as a refusal's code.
    error: Option<String>,
    /// How much of what was said it has been told.
    told: u64,
    /// What went wrong in the native's own words, kept on the computer for whoever looks into it. Never said to a phone.
    why: Option<String>,
    chain: Option<Chain>,
    waiting: Vec<Ask>,
}

impl Member {
    fn busy(&self) -> bool {
        matches!(self.status.as_str(), "starting" | "running" | "waiting")
    }
    fn public(&self) -> Value {
        json!({"name":self.name,"agent":self.agent,"agentName":self.agent_name,"model":self.model,"brief":self.brief,
            "store":self.store,"thread":self.thread,"status":self.status,"turn":self.turn,"error":self.error,"waiting":self.waiting.len()})
    }
}

/// One thing said in the conversation: by whom, to which members, and its words.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Entry {
    seq: u64,
    by: String,
    to: Vec<String>,
    text: String,
}

#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Room {
    id: String,
    /// The conversation the team is in, whose agent leads it.
    store: String,
    thread: String,
    agent: String,
    agent_name: String,
    cwd: String,
    title: String,
    members: Vec<Member>,
    log: Vec<Entry>,
    seq: u64,
    lead_told: u64,
    /// The members as the lead was last told of them.
    lead_knows: String,
    /// The phone that last spoke in it: who a member another member asks is started for.
    device: String,
    /// `chain_limit`: members were not started because work had been passed on far enough.
    notice: Option<String>,
    created_at: u64,
    updated_at: u64,
}

impl Room {
    fn public(&self) -> Value {
        json!({"id":self.id,"lead":{"store":self.store,"thread":self.thread,"agent":self.agent,"name":self.agent_name},
            "cwd":self.cwd,"title":self.title,"members":self.members.iter().map(Member::public).collect::<Vec<_>>(),
            "notice":self.notice,"createdAt":self.created_at,"updatedAt":self.updated_at})
    }
    fn said(&mut self, by: &str, to: Vec<String>, text: &str) {
        self.seq += 1;
        self.log.push(Entry { seq: self.seq, by: by.to_owned(), to, text: clipped(text, SAID) });
        let over = self.log.len().saturating_sub(LOG);
        self.log.drain(..over);
    }
    /// The members as someone is told of them: all but `but`.
    fn others(&self, but: Option<&str>) -> String {
        let listed = self.members.iter().filter(|member| Some(member.name.as_str()) != but).map(|member| {
            let part = member.brief.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or("");
            if part.is_empty() { format!("- \u{300c}{}\u{300d} ({})", member.name, member.agent_name) } else { format!("- \u{300c}{}\u{300d} ({}): {}", member.name, member.agent_name, clipped(part, 300)) }
        });
        listed.collect::<Vec<_>>().join("\n")
    }
    /// What was said after `told` by anyone but `me`, newest kept where it is too much; `skip` is
    /// what the reader says in the very message this goes ahead of.
    fn since(&self, told: u64, me: &str, skip: Option<&str>) -> Option<String> {
        let mut lines = Vec::new();
        let mut room = SINCE;
        // What the reader said to the lead is the lead's own conversation: it is not told of it again.
        let own = |entry: &Entry| entry.by == me || (me == LEAD && entry.by == USER && entry.to.is_empty()) || (entry.by == USER && skip == Some(entry.text.as_str()));
        for entry in self.log.iter().rev().filter(|entry| entry.seq > told && !own(entry)) {
            let who = match entry.by.as_str() {
                USER if entry.to.is_empty() => "User (to the lead)".to_owned(),
                USER => format!("User (to {})", entry.to.join(", ")),
                LEAD => "Lead".to_owned(),
                name => format!("\u{300c}{name}\u{300d}"),
            };
            let line = format!("{who}: {}", clipped(&entry.text, room.min(SAID)));
            room = room.saturating_sub(line.len());
            lines.push(line);
            if room == 0 {
                break;
            }
        }
        lines.reverse();
        (!lines.is_empty()).then(|| lines.join("\n\n"))
    }
}

const HOW: &str = "All of you work in this same folder at the same time: keep to your own part and never undo what another changed. \
Your final answer is what the user and the others read, so say there briefly what you did or found. \
To have another member do something, begin a line of its own in your final answer with `@name` and say what you need; that member is then started with it. \
Do so only when the work needs it.";

/// What Pocket puts ahead of what is asked of a member: who it is, who the others are, and what was said meanwhile.
fn opening(room: &Room, member: &Member, ask: &Ask) -> String {
    let part = if member.brief.is_empty() { "not set out: go by your name".to_owned() } else { member.brief.clone() };
    let mut body = format!(
        "You are \u{300c}{}\u{300d}, one member of a team that works in one conversation on this project folder. The user leads it from a phone and reads everything said in it.\n\
         Your part: {part}\n\nThe lead is {}, to which the user speaks when addressing no one. The other members:\n{}\n\n{HOW}",
        member.name,
        room.agent_name,
        match room.others(Some(&member.name)) { others if others.is_empty() => "(none)".to_owned(), others => others },
    );
    let skip = (ask.by == USER).then(|| clipped(&ask.text, SAID));
    if let Some(since) = room.since(member.told, &member.name, skip.as_deref()) {
        body.push_str("\n\nSaid in the conversation since you last worked:\n\n");
        body.push_str(&since);
    }
    let (from, agent, words) = match ask.by.as_str() {
        USER => ("User".to_owned(), USER.to_owned(), ask.text.clone()),
        LEAD => (room.agent_name.clone(), room.agent.clone(), format!("The lead ({}) asks you:\n{}", room.agent_name, ask.text)),
        name => {
            let agent = room.members.iter().find(|other| other.name == name).map_or(String::new(), |other| other.agent.clone());
            (name.to_owned(), agent, format!("\u{300c}{name}\u{300d} asks you:\n{}", ask.text))
        }
    };
    format!(
        "{} kind=\"team\" dispatch=\"{}\" by=\"{}\" member=\"{}\" from=\"{}\" agent=\"{}\" title=\"{}\">\n{body}\n{}\n\n{words}",
        digest::CONTEXT_OPEN,
        attribute(&ask.id),
        attribute(&ask.by),
        attribute(&member.name),
        attribute(&from),
        attribute(&agent),
        attribute(&room.title),
        digest::CONTEXT_CLOSE,
    )
}

/// A team's roles as a phone or the computer's window gives them: named apart, and none that
/// could not be addressed after an `@`.
fn roles(raw: &Value) -> Option<Vec<Role>> {
    let listed = raw.as_array()?;
    if listed.len() > MEMBERS {
        return None;
    }
    let mut found: Vec<Role> = Vec::new();
    for raw in listed {
        let known = raw.as_object()?.keys().all(|key| matches!(key.as_str(), "name" | "agent" | "model" | "brief"));
        let name = raw["name"].as_str()?.trim();
        let plain = !name.chars().any(|c| c.is_whitespace() || c.is_control() || "@`\"'<>,，、：:;；()（）[]".contains(c));
        let agent = raw["agent"].as_str().filter(|agent| *agent == "codex" || crate::agents::valid_id(agent))?;
        let model = raw["model"].as_str().map(str::trim).filter(|model| !model.is_empty());
        let brief = raw["brief"].as_str().unwrap_or("").trim();
        let reserved = [LEAD, USER].iter().any(|word| name.eq_ignore_ascii_case(word));
        if !known || !plain || reserved || !(1..=NAME).contains(&name.chars().count()) || brief.len() > BRIEF || model.is_some_and(|model| model.len() > 128)
            || found.iter().any(|other| other.name.to_lowercase() == name.to_lowercase())
        {
            return None;
        }
        found.push(Role { name: name.to_owned(), agent: agent.to_owned(), model: model.map(str::to_owned), brief: brief.to_owned() });
    }
    Some(found)
}

/// Where `text` addresses one of `names` with an `@`, and what it asks of each. A reader's message
/// (`anywhere`) addresses whom it names wherever it names them, and asks all of itself. An agent's
/// answer addresses only at the start of a line, and asks that paragraph: a name in passing is not
/// a request. Nothing inside code counts.
fn mentions(text: &str, names: &[&str], anywhere: bool) -> Vec<(String, String)> {
    let mut ordered: Vec<&str> = names.to_vec();
    ordered.sort_by_key(|name| std::cmp::Reverse(name.chars().count()));
    let named = |rest: &str| {
        ordered.iter().copied().find(|name| {
            let head: String = rest.chars().take(name.chars().count()).collect();
            let next = rest.chars().nth(name.chars().count());
            let word = name.chars().last().is_some_and(|last| last.is_ascii_alphanumeric());
            head.to_lowercase() == name.to_lowercase() && !(word && next.is_some_and(|next| next.is_ascii_alphanumeric() || next == '_' || next == '-'))
        })
    };
    let mut found: Vec<(String, String)> = Vec::new();
    let mut add = |name: &str, said: &str| match found.iter_mut().find(|(known, _)| known == name) {
        Some((_, asked)) if !anywhere => {
            asked.push_str("\n\n");
            asked.push_str(said);
        }
        Some(_) => {}
        None => found.push((name.to_owned(), said.to_owned())),
    };
    let (mut fenced, mut open): (bool, Option<(&str, Vec<&str>)>) = (false, None);
    for line in text.lines() {
        let trimmed = line.trim_start();
        if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
            fenced = !fenced;
        }
        if anywhere {
            if fenced {
                continue;
            }
            // Inline code is another's words, not an address.
            let mut code = false;
            let mut before = ' ';
            let mut rest = line;
            while let Some(c) = rest.chars().next() {
                rest = &rest[c.len_utf8()..];
                if c == '`' {
                    code = !code;
                } else if c == '@' && !code && !(before.is_ascii_alphanumeric() || "._-/\\".contains(before)) && let Some(name) = named(rest) {
                    add(name, text.trim());
                }
                before = c;
            }
            continue;
        }
        let head = trimmed.trim_start_matches(|c: char| matches!(c, '-' | '*' | '>' | ' ' | '\t'));
        let addressed = (!fenced).then(|| head.strip_prefix('@').and_then(named)).flatten();
        if let Some(name) = addressed {
            if let Some((name, lines)) = open.take() {
                add(name, lines.join("\n").trim());
            }
            open = Some((name, vec![head]));
        } else if trimmed.is_empty() && !fenced {
            if let Some((name, lines)) = open.take() {
                add(name, lines.join("\n").trim());
            }
        } else if let Some((_, lines)) = open.as_mut() {
            lines.push(line);
        }
    }
    if let Some((name, lines)) = open.take() {
        add(name, lines.join("\n").trim());
    }
    found
}

#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct Template {
    id: String,
    name: String,
    /// The project it is the team of, where it is one project's.
    cwd: Option<String>,
    roles: Vec<Role>,
    updated_at: u64,
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Saved {
    rooms: Vec<Room>,
    templates: Vec<Template>,
    /// How many members each chain has started.
    chains: BTreeMap<String, u32>,
}

impl Saved {
    /// The room a conversation is in, and which member it is of it: none for the lead.
    fn find(&self, store: &str, thread: &str) -> Option<(usize, Option<usize>)> {
        self.rooms.iter().enumerate().find_map(|(at, room)| {
            if room.store == store && room.thread == thread {
                return Some((at, None));
            }
            let member = room.members.iter().position(|member| !member.thread.is_empty() && member.thread == thread && member.store == store)?;
            Some((at, Some(member)))
        })
    }
}

/// Counts one more member started in `chain`, unless work has been passed on far enough in it.
fn started(chains: &mut BTreeMap<String, u32>, chain: &Chain) -> bool {
    if chains.len() > 2048 {
        chains.clear();
    }
    let count = chains.entry(chain.id.clone()).or_default();
    if chain.depth > DEPTH || *count >= CHAIN {
        return false;
    }
    *count += 1;
    true
}

/// What a native's event came to: the room as it now stands, and whom to start next.
pub(super) struct Observed {
    pub room: Value,
    id: String,
    asks: Vec<(String, Ask)>,
    device: String,
}

pub(super) struct Teams {
    path: PathBuf,
    saved: std::sync::Mutex<Saved>,
    /// The latest answer of each conversation's running turn.
    answers: std::sync::Mutex<BTreeMap<String, String>>,
    /// What was answered to the sends last asked for, by their command.
    sent: std::sync::Mutex<VecDeque<(String, Value)>>,
}

fn place(store: &str, thread: &str) -> String {
    format!("{store}\n{thread}")
}

impl Teams {
    pub(super) fn open(state: &Path) -> Self {
        let path = state.join(FILE);
        let mut saved: Saved = storage::read_physical(&path, 32 * 1024 * 1024).ok().and_then(|bytes| serde_json::from_slice(&bytes).ok()).unwrap_or_default();
        // Nothing is at work that this process did not start or has not heard of since.
        for member in saved.rooms.iter_mut().flat_map(|room| room.members.iter_mut()) {
            if member.status == "starting" {
                member.status = "idle".into();
            }
        }
        Self { path, saved: std::sync::Mutex::new(saved), answers: Default::default(), sent: Default::default() }
    }
    fn held(&self) -> std::sync::MutexGuard<'_, Saved> {
        self.saved.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn save(&self, saved: &Saved) {
        let _ = serde_json::to_vec(saved).map_err(Into::into).and_then(|bytes| storage::atomic_write(&self.path, &bytes));
    }
    fn list(&self) -> Value {
        let saved = self.held();
        json!({"rooms":saved.rooms.iter().map(Room::public).collect::<Vec<_>>(),"templates":saved.templates})
    }
    /// What a native said of a conversation that leads a team or is a member's: how the member
    /// stands, what it answered, and whom that answer addresses.
    pub(super) fn observe(&self, store: &str, event: &Value) -> Option<Observed> {
        let method = event["method"].as_str()?;
        let asks = method.ends_with("/requestApproval") || method == "item/tool/requestUserInput" || method == "mcpServer/elicitation/request";
        if !asks && !matches!(method, "turn/started" | "turn/completed" | "item/completed" | "serverRequest/resolved") {
            return None;
        }
        let params = &event["params"];
        let thread = params["threadId"].as_str()?;
        let mut saved = self.held();
        let (at, member) = saved.find(store, thread)?;
        let key = place(store, thread);
        let mut answers = self.answers.lock().unwrap_or_else(|e| e.into_inner());
        if method == "item/completed" {
            let item = &params["item"];
            if let Some(text) = item["text"].as_str().filter(|text| item["type"] == "agentMessage" && item["phase"] != "commentary" && !text.trim().is_empty()) {
                answers.insert(key, text.to_owned());
            }
            return None;
        }
        let Saved { rooms, chains, .. } = &mut *saved;
        let room = &mut rooms[at];
        let ended = (method == "turn/completed").then(|| params["turn"]["status"].as_str().unwrap_or("completed"));
        let (mut changed, mut answered, mut follow) = (false, None, Vec::new());
        match member {
            Some(member) => {
                let member = &mut room.members[member];
                let before = (member.status.clone(), member.turn.clone());
                match method {
                    "turn/started" => {
                        answers.remove(&key);
                        member.status = "running".into();
                        member.turn = params["turn"]["id"].as_str().map(str::to_owned);
                        member.error = None;
                    }
                    "turn/completed" => {
                        member.status = if ended == Some("failed") { "failed" } else { "idle" }.into();
                        member.error = (ended == Some("failed")).then(|| "turn_failed".to_owned());
                        member.turn = None;
                        let chain = member.chain.take();
                        if let Some(text) = answers.remove(&key).filter(|_| ended == Some("completed")) {
                            answered = Some((member.name.clone(), text, chain));
                        }
                        if !member.waiting.is_empty() {
                            follow.push((member.name.clone(), member.waiting.remove(0)));
                        }
                    }
                    "serverRequest/resolved" if member.status == "waiting" => member.status = "running".into(),
                    _ if asks => member.status = "waiting".into(),
                    _ => {}
                }
                changed = before != (member.status.clone(), member.turn.clone()) || !follow.is_empty();
            }
            None => match method {
                "turn/started" => {
                    answers.remove(&key);
                }
                "turn/completed" => {
                    if let Some(text) = answers.remove(&key).filter(|_| ended == Some("completed")) {
                        answered = Some((LEAD.to_owned(), text, None));
                    }
                }
                _ => {}
            },
        }
        if let Some((by, text, chain)) = answered {
            let names: Vec<&str> = room.members.iter().map(|member| member.name.as_str()).filter(|name| *name != by).collect();
            let addressed = mentions(&text, &names, false);
            let chain = chain.unwrap_or_else(|| Chain { id: uuid::Uuid::new_v4().to_string(), depth: 0 });
            let next = Chain { id: chain.id.clone(), depth: chain.depth + 1 };
            let id = uuid::Uuid::new_v4().to_string();
            let mut to = Vec::new();
            for (name, asked) in addressed {
                if !started(chains, &next) {
                    room.notice = Some("chain_limit".into());
                    continue;
                }
                follow.push((name.clone(), Ask { id: id.clone(), by: by.clone(), text: clipped(&asked, ASK), chain: next.clone() }));
                to.push(name);
            }
            room.said(&by, to, &text);
            changed = true;
        }
        if !changed {
            return None;
        }
        room.updated_at = storage::now();
        let observed = Observed { room: room.public(), id: room.id.clone(), asks: follow, device: room.device.clone() };
        drop(answers);
        self.save(&saved);
        Some(observed)
    }
}

impl Broker {
    fn team_changed(&self, room: &Value) {
        let _ = self.notifications.send(json!({"method":"team/changed","params":{"room":room}}));
    }
    fn team_invalid() -> anyhow::Error {
        classify(anyhow::anyhow!("Invalid team request"), Code::InvalidParams)
    }
    fn team_missing() -> anyhow::Error {
        classify(anyhow::anyhow!("No such team"), Code::NotFound)
    }
    /// Every conversation with a team, and the teams kept to be used again.
    pub(super) fn team_list(&self, p: &Value) -> Result<Value> {
        if p.as_object().is_none_or(|o| !o.is_empty()) {
            return Err(Self::team_invalid());
        }
        Ok(self.teams.list())
    }
    /// The roles with the name each one's agent goes by.
    async fn team_named(&self, listed: Vec<Role>) -> Vec<Member> {
        let mut members = Vec::new();
        for role in listed {
            let agent_name = self.collab_name(&role.agent).await;
            members.push(Member { name: role.name, agent: role.agent, agent_name, model: role.model, brief: role.brief, status: "idle".into(), ..Member::default() });
        }
        members
    }
    /// Puts `members` in room `at`: one of the same name keeps its conversation and where it
    /// stands, unless another agent is to play it now.
    fn team_seat(room: &mut Room, members: Vec<Member>) {
        let before = std::mem::take(&mut room.members);
        room.members = members
            .into_iter()
            .map(|new| match before.iter().find(|old| old.name.to_lowercase() == new.name.to_lowercase()) {
                Some(old) if old.agent == new.agent => Member { name: new.name, model: new.model, brief: new.brief, ..old.clone() },
                _ => new,
            })
            .collect();
        room.updated_at = storage::now();
    }
    /// `{runtimeId, threadId, members}` from a phone: the conversation in front of it has these
    /// members from now on. None, and it is an ordinary conversation again; what its members
    /// said stays where it is, each in a conversation of its own.
    pub(super) async fn team_save(&self, device: &str, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "runtimeId" | "threadId" | "members")));
        let (runtime, thread) = (field(p, "runtimeId")?, field(p, "threadId")?);
        let listed = roles(&p["members"]).filter(|_| known && crate::settings::valid_thread(thread)).ok_or_else(Self::team_invalid)?;
        let source = self.collab_source(runtime).await?;
        self.reject_coordinator_access(&source, Some(thread)).await?;
        let (store, agent, agent_name) = self.collab_owner(&source).await?;
        let members = self.team_named(listed).await;
        let found = self.teams.held().find(&store, thread);
        if matches!(found, Some((_, Some(_)))) {
            return Err(classify(anyhow::anyhow!("A member's own conversation cannot have a team"), Code::Rejected));
        }
        let fresh = if found.is_none() && !members.is_empty() {
            let read = self.native_request(device, &json!({"runtimeId":source,"method":"thread/read","params":{"threadId":thread,"includeTurns":false}})).await?;
            let cwd = super::collab::plain_folder(read["thread"]["cwd"].as_str().filter(|cwd| !cwd.is_empty()).context("Conversation has no folder")?);
            let now = storage::now();
            Some(Room { id: uuid::Uuid::new_v4().to_string(), store: store.clone(), thread: thread.to_owned(), agent, agent_name, cwd, title: titled(&read["thread"]),
                device: device.to_owned(), created_at: now, updated_at: now, ..Room::default() })
        } else {
            None
        };
        let room = {
            let mut saved = self.teams.held();
            let at = match (saved.find(&store, thread), fresh) {
                (Some((at, _)), _) => at,
                (None, Some(room)) => {
                    saved.rooms.push(room);
                    if saved.rooms.len() > ROOMS && let Some(oldest) = saved.rooms.iter().enumerate().min_by_key(|(_, room)| room.updated_at).map(|(at, _)| at) {
                        saved.rooms.remove(oldest);
                    }
                    saved.find(&store, thread).map(|(at, _)| at).ok_or_else(Self::team_missing)?
                }
                (None, None) => return Ok(json!({"room":null})),
            };
            let room = if members.is_empty() {
                let gone = saved.rooms.remove(at);
                json!({"id":gone.id,"lead":{"store":gone.store,"thread":gone.thread},"removed":true})
            } else {
                Self::team_seat(&mut saved.rooms[at], members);
                saved.rooms[at].device = device.to_owned();
                saved.rooms[at].public()
            };
            self.teams.save(&saved);
            room
        };
        self.team_changed(&room);
        Ok(json!({"room":room}))
    }
    /// `{runtimeId, threadId, text}` from a phone: what it says in the conversation in front of
    /// it, to the members it addresses. Each is started with it, or is given it when it is free.
    pub(super) async fn team_send(&self, device: &str, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "runtimeId" | "threadId" | "text" | "commandId")));
        let (runtime, thread) = (field(p, "runtimeId")?, field(p, "threadId")?);
        let text = p["text"].as_str().map(str::trim).filter(|text| known && !text.is_empty() && text.len() <= ASK).ok_or_else(Self::team_invalid)?;
        let command = p["commandId"].as_str().filter(|command| !command.is_empty() && command.len() <= 128);
        if let Some(answer) = command.and_then(|command| self.teams.sent.lock().unwrap_or_else(|e| e.into_inner()).iter().find(|(known, _)| known == command).map(|(_, answer)| answer.clone())) {
            return Ok(answer);
        }
        let source = self.collab_source(runtime).await?;
        let store = self.collab_owner(&source).await?.0;
        let ask = Ask { id: uuid::Uuid::new_v4().to_string(), by: USER.into(), text: text.to_owned(), chain: Chain { id: uuid::Uuid::new_v4().to_string(), depth: 0 } };
        let (id, to) = {
            let mut saved = self.teams.held();
            let (at, _) = saved.find(&store, thread).filter(|(_, member)| member.is_none()).ok_or_else(Self::team_missing)?;
            let names: Vec<&str> = saved.rooms[at].members.iter().map(|member| member.name.as_str()).collect();
            let to: Vec<String> = mentions(text, &names, true).into_iter().map(|(name, _)| name).collect();
            if to.is_empty() {
                return Err(classify(anyhow::anyhow!("The message addresses no member"), Code::InvalidParams));
            }
            for _ in &to {
                started(&mut saved.chains, &ask.chain);
            }
            let room = &mut saved.rooms[at];
            room.said(USER, to.clone(), text);
            room.device = device.to_owned();
            room.notice = None;
            room.updated_at = storage::now();
            let id = room.id.clone();
            self.teams.save(&saved);
            (id, to)
        };
        // One after another: a conversation begun changes what a runtime holds, which a start beside it would trip over.
        for name in &to {
            self.team_ask(&id, name, ask.clone(), device).await;
        }
        let room = self.teams.held().rooms.iter().find(|room| room.id == id).map(Room::public).ok_or_else(Self::team_missing)?;
        let answer = json!({"room":room,"dispatch":ask.id,"members":to});
        if let Some(command) = command {
            let mut sent = self.teams.sent.lock().unwrap_or_else(|e| e.into_inner());
            if sent.len() >= 64 {
                sent.pop_front();
            }
            sent.push_back((command.to_owned(), answer.clone()));
        }
        Ok(answer)
    }
    /// The runtime a member's conversation is in now, started where it has to be.
    async fn team_runtime(&self, agent: &str, store: &str, thread: &str) -> Result<String> {
        if agent != "codex" {
            return Ok(self.ensure_agent(agent).await?["runtimeId"].as_str().context("Agent runtime unavailable")?.to_owned());
        }
        if !thread.is_empty() && let Ok(found) = self.collab_runtime(&End { store: store.to_owned(), thread: thread.to_owned(), ..End::default() }).await {
            return Ok(found);
        }
        self.collab_codex("").await
    }
    /// Gives `ask` to member `to` of room `id`: starts it with that, in a conversation of its own
    /// begun now if it has none, or leaves it waiting where the member is at work.
    async fn team_ask(&self, id: &str, to: &str, ask: Ask, device: &str) {
        let (begun, room) = {
            let mut saved = self.teams.held();
            let Some(room) = saved.rooms.iter_mut().find(|room| room.id == id) else { return };
            let Some(at) = room.members.iter().position(|member| member.name == to) else { return };
            let begun = if room.members[at].busy() {
                if room.members[at].waiting.len() < WAITING {
                    room.members[at].waiting.push(ask);
                }
                None
            } else {
                let words = opening(room, &room.members[at], &ask);
                // What it is told if it has to begin again in a new conversation: all that was said.
                let whole = opening(room, &Member { told: 0, ..room.members[at].clone() }, &ask);
                let seq = room.seq;
                let member = &mut room.members[at];
                member.status = "starting".into();
                member.error = None;
                member.told = seq;
                member.chain = Some(ask.chain.clone());
                Some((words, whole, member.clone(), room.cwd.clone(), room.title.clone()))
            };
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            (begun, room)
        };
        self.team_changed(&room);
        let Some((words, whole, member, cwd, title)) = begun else { return };
        let mut started = self.team_begin(id, to, device, &member, &cwd, &title, &words).await;
        // A conversation that cannot be taken up again is left where it is (Codex has nothing to resume one
        // from in which no turn ever ran): the member gets a new one, and is told all that was said.
        if let Err(error) = &started
            && !member.thread.is_empty()
            && matches!(crate::error::classification(error), None | Some(Code::NotFound | Code::Unknown | Code::Rejected))
        {
            eprintln!("Member {to} of team {id} could not go on in its conversation and is given a new one: {error:#}");
            let fresh = Member { store: String::new(), thread: String::new(), ..member.clone() };
            started = self.team_begin(id, to, device, &fresh, &cwd, &title, &whole).await;
        }
        let room = {
            let mut saved = self.teams.held();
            let Some(room) = saved.rooms.iter_mut().find(|room| room.id == id) else { return };
            if let Some(known) = room.members.iter_mut().find(|known| known.name == to) {
                match started {
                    Ok((store, thread, turn)) => {
                        known.store = store;
                        known.thread = thread;
                        known.why = None;
                        // What it has done since it began is the observer's to say.
                        if known.status == "starting" {
                            known.status = "running".into();
                            known.turn = turn;
                        }
                    }
                    Err(error) => {
                        eprintln!("Member {to} of team {id} could not be started: {error:#}");
                        known.status = "failed".into();
                        known.error = Some(crate::error::code(&error).as_str().into());
                        known.why = Some(clipped(&format!("{error:#}"), 600));
                        known.chain = None;
                        known.waiting.clear();
                    }
                }
            }
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            room
        };
        self.team_changed(&room);
    }
    /// Begins a turn of `member` with `words`: in its own conversation, or in one begun for it now. A new
    /// conversation is named once its first turn is under way: the work is not kept waiting for a name,
    /// and a conversation that could not begin is left without one.
    #[allow(clippy::too_many_arguments)]
    async fn team_begin(&self, id: &str, to: &str, device: &str, member: &Member, cwd: &str, title: &str, words: &str) -> Result<(String, String, Option<String>)> {
        let native = |runtime: &str, method: &str, params: Value| json!({"runtimeId":runtime,"method":method,"params":params});
        let runtime = self.team_runtime(&member.agent, &member.store, &member.thread).await?;
        let store = self.collab_owner(&runtime).await?.0;
        let fresh = member.thread.is_empty();
        let thread = if fresh {
            let mut start = json!({"cwd":cwd});
            if let Some(model) = &member.model {
                start["model"] = json!(model);
            }
            let started = self.native_request(device, &native(&runtime, "thread/start", start)).await?;
            let thread = started["thread"]["id"].as_str().filter(|id| !id.is_empty()).context("The member's conversation has no identity")?.to_owned();
            // Known at once, and said at once: what it does from its first moment is the member's.
            let room = {
                let mut saved = self.teams.held();
                let room = saved.rooms.iter_mut().find(|room| room.id == id).map(|room| {
                    if let Some(known) = room.members.iter_mut().find(|known| known.name == to) {
                        known.store = store.clone();
                        known.thread = thread.clone();
                    }
                    room.public()
                });
                self.teams.save(&saved);
                room
            };
            if let Some(room) = room {
                self.team_changed(&room);
            }
            thread
        } else {
            let loaded = self.state.lock().await.runtimes.get(&runtime).is_some_and(|r| r.loaded.contains(&member.thread));
            if !loaded {
                self.native_request(device, &native(&runtime, "thread/resume", json!({"threadId":member.thread}))).await?;
            }
            member.thread.clone()
        };
        let sent = json!({"threadId":thread,"input":[{"type":"text","text":words}],"clientUserMessageId":uuid::Uuid::new_v4().to_string()});
        let begin = native(&runtime, "turn/start", sent);
        let turn = match self.native_request(device, &begin).await {
            // A refusal means nothing was begun. Some pass by themselves (the assistant's own records read while
            // they are being written: "retry after reconciliation"), so the turn is asked for once more, a moment on.
            Err(refused) if matches!(crate::error::classification(&refused), Some(Code::Rejected | Code::OperationInProgress)) => {
                tokio::time::sleep(REFUSED).await;
                self.native_request(device, &begin).await?
            }
            turn => turn?,
        };
        if fresh {
            let name: String = format!("{} \u{b7} {}", if title.is_empty() { "Team" } else { title }, member.name).chars().take(120).collect();
            let _ = self.native_request(device, &native(&runtime, "thread/name/set", json!({"threadId":thread,"name":name}))).await;
        }
        Ok((store, thread, turn["turn"]["id"].as_str().map(str::to_owned)))
    }
    /// Starts the members an answer addressed, and the member whose turn is over with what waited for it.
    pub(super) async fn team_follow(self: Arc<Self>, observed: Observed) {
        if observed.asks.is_empty() || !self.device_exists(&observed.device).await {
            return;
        }
        for (to, ask) in observed.asks {
            self.team_ask(&observed.id, &to, ask, &observed.device).await;
        }
    }
    /// A turn a phone begins in a conversation that leads a team: what the reader says is kept
    /// for the members to be told, and the lead is told ahead of it who the members are (once,
    /// and again when they change) and what they said since its last turn.
    pub(super) async fn team_lead_turn(&self, runtime: &str, thread: &str, device: &str, params: &mut Value) {
        let Some(store) = self.state.lock().await.runtimes.get(runtime).map(|r| r.store.clone()) else { return };
        let mut saved = self.teams.held();
        let Some((at, None)) = saved.find(&store, thread) else { return };
        let room = &mut saved.rooms[at];
        let said: Vec<&str> = params["input"].as_array().into_iter().flatten().filter(|item| item["type"] == "text").filter_map(|item| item["text"].as_str()).collect();
        let said = digest::without_context(&said.join("\n")).trim().to_owned();
        let since = room.since(room.lead_told, LEAD, None);
        let members = room.others(None);
        let mut body = String::new();
        if room.lead_knows != members {
            body.push_str(&format!(
                "This conversation has a team, and you lead it: what the user says without addressing anyone comes to you. \
                 The members, each an AI coding agent with a context of its own, at work in this same folder:\n{members}\n\n\
                 The user addresses a member with `@name`. You can too: begin a line of its own in your final answer with `@name` and say what you need, \
                 and that member is started with it. Do so when the user asks or the work calls for it, and do the rest yourself. \
                 What members answer is told to you ahead of your next turn; never undo what one of them changed."
            ));
        }
        if let Some(since) = &since {
            if !body.is_empty() {
                body.push_str("\n\n");
            }
            body.push_str("Said in the conversation since your last turn:\n\n");
            body.push_str(since);
        }
        if !said.is_empty() {
            room.said(USER, Vec::new(), &said);
        }
        room.lead_told = room.seq;
        room.lead_knows = members;
        room.device = device.to_owned();
        room.notice = None;
        let title = attribute(&room.title);
        self.teams.save(&saved);
        drop(saved);
        if body.is_empty() {
            return;
        }
        let context = format!("{} kind=\"team\" by=\"user\" member=\"\" from=\"User\" agent=\"user\" title=\"{title}\">\n{body}\n{}\n\n", digest::CONTEXT_OPEN, digest::CONTEXT_CLOSE);
        if let Some(input) = params["input"].as_array_mut() {
            input.insert(0, json!({"type":"text","text":context}));
        }
    }
    /// `{roomId, member?}`: stops what a member is doing, or what all of them are, and forgets what waited for them.
    pub(super) async fn team_stop(&self, device: &str, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "roomId" | "member")));
        let id = p["roomId"].as_str().filter(|id| known && !id.is_empty() && id.len() <= 64).ok_or_else(Self::team_invalid)?;
        let only = p["member"].as_str();
        let (stopping, room) = {
            let mut saved = self.teams.held();
            let room = saved.rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
            if only.is_some_and(|only| !room.members.iter().any(|member| member.name == only)) {
                return Err(Self::team_missing());
            }
            let mut stopping = Vec::new();
            for member in room.members.iter_mut().filter(|member| only.is_none_or(|only| member.name == only)) {
                member.waiting.clear();
                if member.busy() && !member.thread.is_empty() {
                    stopping.push(member.clone());
                } else if member.status == "starting" {
                    member.status = "idle".into();
                }
            }
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            (stopping, room)
        };
        for member in stopping {
            let stopped: Result<Value> = async {
                let runtime = self.team_runtime(&member.agent, &member.store, &member.thread).await?;
                let stop = json!({"threadId":member.thread,"turnId":member.turn});
                self.native_request(device, &json!({"runtimeId":runtime,"method":"turn/interrupt","params":stop})).await
            }
            .await;
            if let Err(error) = stopped {
                eprintln!("Member {} of team {id} could not be stopped: {error:#}", member.name);
            }
        }
        self.team_changed(&room);
        Ok(json!({"room":room}))
    }
    /// `{id?, name, cwd?, roles}`: a team kept to be used again, new or as it now is.
    pub(super) fn team_template_save(&self, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "id" | "name" | "cwd" | "roles")));
        let name = p["name"].as_str().map(str::trim).filter(|name| known && (1..=40).contains(&name.chars().count())).ok_or_else(Self::team_invalid)?;
        let listed = roles(&p["roles"]).filter(|listed| !listed.is_empty()).ok_or_else(Self::team_invalid)?;
        let cwd = p["cwd"].as_str().map(str::trim).filter(|cwd| !cwd.is_empty() && cwd.len() <= 4096).map(str::to_owned);
        let mut saved = self.teams.held();
        let template = Template { id: p["id"].as_str().filter(|id| !id.is_empty() && id.len() <= 64).map_or_else(|| uuid::Uuid::new_v4().to_string(), str::to_owned),
            name: name.to_owned(), cwd, roles: listed, updated_at: storage::now() };
        match saved.templates.iter().position(|known| known.id == template.id) {
            Some(at) => saved.templates[at] = template.clone(),
            None if saved.templates.len() >= TEMPLATES => return Err(classify(anyhow::anyhow!("Too many teams are kept"), Code::Rejected)),
            None => saved.templates.push(template.clone()),
        }
        self.teams.save(&saved);
        let _ = self.notifications.send(json!({"method":"team/templates/changed","params":{"templates":saved.templates}}));
        Ok(json!({"template":template,"templates":saved.templates}))
    }
    pub(super) fn team_template_delete(&self, p: &Value) -> Result<Value> {
        let id = p["id"].as_str().filter(|_| p.as_object().is_some_and(|o| o.len() == 1)).ok_or_else(Self::team_invalid)?;
        let mut saved = self.teams.held();
        saved.templates.retain(|known| known.id != id);
        self.teams.save(&saved);
        let _ = self.notifications.send(json!({"method":"team/templates/changed","params":{"templates":saved.templates}}));
        Ok(json!({"templates":saved.templates}))
    }
    /// What the computer's own window asks: the teams, a member stopped, the roles of a team
    /// changed, and the teams kept. Nothing is said to a member from here.
    pub async fn team_local(self: &Arc<Self>, method: &str, p: &Value) -> Result<Value> {
        match method {
            "team/list" => Ok(self.teams.list()),
            "team/stop" => {
                let id = p["roomId"].as_str().ok_or_else(Self::team_invalid)?;
                let device = self.teams.held().rooms.iter().find(|room| room.id == id).map(|room| room.device.clone()).ok_or_else(Self::team_missing)?;
                if !self.device_exists(&device).await {
                    return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
                }
                self.team_stop(&device, p).await
            }
            "team/members" => {
                let id = p["roomId"].as_str().ok_or_else(Self::team_invalid)?;
                let listed = roles(&p["members"]).filter(|listed| !listed.is_empty()).ok_or_else(Self::team_invalid)?;
                let members = self.team_named(listed).await;
                let room = {
                    let mut saved = self.teams.held();
                    let room = saved.rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
                    Self::team_seat(room, members);
                    let room = room.public();
                    self.teams.save(&saved);
                    room
                };
                self.team_changed(&room);
                Ok(json!({"room":room}))
            }
            "team/template/save" => self.team_template_save(p),
            "team/template/delete" => self.team_template_delete(p),
            _ => Err(classify(anyhow::anyhow!("Unsupported team request"), Code::Unsupported)),
        }
    }
}

#[cfg(test)]
#[path = "team_tests.rs"]
mod broker_tests;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_reader_addresses_anywhere_and_an_agent_only_at_the_start_of_a_line() {
        let names = ["前端", "后端", "QA", "前端测试"];
        let said = |text: &str, anywhere: bool| mentions(text, &names, anywhere).into_iter().map(|(name, _)| name).collect::<Vec<_>>();
        assert_eq!(said("@前端 做登录页，@后端 出接口", true), ["前端", "后端"]);
        assert_eq!(said("请@前端做登录页", true), ["前端"], "no space is needed after a name that is not a word");
        assert_eq!(said("@前端测试 跑一遍", true), ["前端测试"], "the longer name is the one meant");
        assert_eq!(said("@qa check it, mail me at a@QA.dev, see `@后端` and @QAs", true), ["QA"]);
        assert_eq!(said("```\n@前端\n```\n没有人", true), Vec::<String>::new());
        assert_eq!(said("@前端 @前端 两次", true), ["前端"]);
        // An agent names another in passing without asking anything of it.
        let answer = "接口按 @后端 说的改好了。\n\n- @QA 请验证 /login\n  覆盖错误密码\n\n@后端 请把 token 过期时间改成 1 小时\n\n其余没有变化。";
        let asked = mentions(answer, &names, false);
        assert_eq!(asked, [("QA".to_owned(), "@QA 请验证 /login\n  覆盖错误密码".to_owned()), ("后端".to_owned(), "@后端 请把 token 过期时间改成 1 小时".to_owned())]);
        assert_eq!(mentions("@QA one\n\n@QA two", &names, false), [("QA".to_owned(), "@QA one\n\n@QA two".to_owned())]);
        assert_eq!(mentions(answer, &names, true)[0].1, answer, "a reader's message is asked whole");
    }

    #[test]
    fn roles_are_named_apart_and_can_be_addressed() {
        let role = |name: &str, agent: &str| json!({"name":name,"agent":agent,"brief":"web/ only"});
        let listed = roles(&json!([role("前端", "claude"), role("后端", "codex")])).unwrap();
        assert_eq!(listed[0], Role { name: "前端".into(), agent: "claude".into(), model: None, brief: "web/ only".into() });
        for bad in [json!([role("前 端", "claude")]), json!([role("@前端", "claude")]), json!([role("前端", "Not An Id")]), json!([role("a", "codex"), role("A", "claude")]),
            json!([role("lead", "codex")]), json!([role("", "codex")]), json!([{"name":"x","agent":"codex","command":"rm"}]), json!({"name":"x"}),
            json!((0..9).map(|n| role(&format!("m{n}"), "codex")).collect::<Vec<_>>())] {
            assert!(roles(&bad).is_none(), "{bad}");
        }
        assert_eq!(roles(&json!([])).unwrap(), Vec::new());
    }

    #[test]
    fn a_folder_is_given_to_another_program_without_the_prefix_codex_writes_it_with() {
        use super::super::collab::plain_folder;
        assert_eq!(plain_folder(r"\\?\D:\work\shop"), r"D:\work\shop");
        for same in [r"D:\work\shop", "D:/work/shop", "/home/me/shop", r"\\?\UNC\server\share", r"\\server\share", r"\\?\", ""] {
            assert_eq!(plain_folder(same), same);
        }
    }
}
