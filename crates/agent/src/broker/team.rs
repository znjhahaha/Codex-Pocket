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
//!
//! How far a team works by itself is the room's own (`Rules`): whether the lead, and whether a
//! member, may start another, how deep work is passed on, and whether the lead is given a turn to
//! conclude what it gave out once all of it is done. What a rule kept from being started is held
//! for the reader to start after all, or to forget.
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
/// How many members, and turns of the lead to conclude, one thing the reader said starts in all.
/// How many steps deep work is passed on within that is the room's own rule (`Rules::depth`).
const CHAIN: u32 = 10;
/// What may wait for one member that is at work.
const WAITING: usize = 4;
/// Asks kept that were not started, and chains kept for the lead to conclude: the oldest go first.
const HELD: usize = 8;
const GIVEN: usize = 8;
/// How much a room says of what a member was asked, of what it answered or was not started with,
/// and of what waits for it, in characters.
const ASKED: usize = 280;
const ANSWERED: usize = 400;
const QUEUED: usize = 200;
/// How long after a refusal a member's turn is asked for once more.
const REFUSED: Duration = Duration::from_millis(1500);
const LEAD: &str = "lead";
const USER: &str = "user";
const REVIEW: &str = "review";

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
    /// `review`: the member is to look at what others did, not to build.
    intent: Option<String>,
    /// Whose work a review is of, members by name and `lead`: everyone's where none is named.
    of: Vec<String>,
}

/// How far a team works by itself. A room kept before it had rules works as teams did then.
#[derive(Clone, Debug, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Rules {
    /// The lead may start members by itself.
    delegate: bool,
    /// A member may start another member.
    relay: bool,
    /// The lead is given a turn of its own once the members it started have finished.
    conclude: bool,
    /// How many steps deep work is passed on from one thing the reader said.
    depth: u32,
}

impl Default for Rules {
    fn default() -> Self {
        Self { delegate: true, relay: true, conclude: true, depth: 2 }
    }
}

impl Rules {
    /// These rules with what `raw` says of them changed: as they are where it says nothing, and
    /// none where it says something that is no rule.
    fn with(&self, raw: &Value) -> Option<Self> {
        let mut rules = self.clone();
        if raw.is_null() {
            return Some(rules);
        }
        for (key, value) in raw.as_object()? {
            match key.as_str() {
                "delegate" => rules.delegate = value.as_bool()?,
                "relay" => rules.relay = value.as_bool()?,
                "conclude" => rules.conclude = value.as_bool()?,
                "depth" => rules.depth = value.as_u64().filter(|depth| (1..=3).contains(depth))? as u32,
                _ => return None,
            }
        }
        Some(rules)
    }
}

/// The head of `text`, for a room to say of itself: at most `limit` characters, the last of them
/// an ellipsis where it was cut.
fn head(text: &str, limit: usize) -> String {
    let text = text.trim();
    match text.char_indices().nth(limit) {
        Some(_) => text.chars().take(limit.saturating_sub(1)).chain(['\u{2026}']).collect(),
        None => text.to_owned(),
    }
}

/// A moment kept here (in seconds, as everything this helper keeps) as a room says it: in
/// milliseconds, which is what a clock counting up from it on a phone or in the window reads.
fn millis(at: u64) -> u64 {
    at.saturating_mul(1000)
}

/// An ask that was not started: a rule of the room said so, or work had been passed on far
/// enough. It is the reader's to start after all, in the chain kept with it: a new one, the same
/// for all that one answer asked, so that what they come to is concluded together.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Held {
    id: String,
    to: String,
    /// `chain_limit`, `delegate_off`, `relay_off`.
    reason: String,
    at: u64,
    ask: Ask,
}

impl Held {
    fn public(&self) -> Value {
        json!({"id":self.id,"by":self.ask.by,"to":self.to,"text":head(&self.ask.text, ANSWERED),"reason":self.reason,"at":millis(self.at)})
    }
}

/// A member's last final answer, in brief.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Said {
    text: String,
    at: u64,
}

/// Work the lead gave out by itself, which it is to conclude once all of it is done.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize, serde::Deserialize)]
#[serde(default)]
struct Given {
    chain: String,
    /// A member it went to has answered: there is something to conclude.
    answered: bool,
    /// The members whose turn in it ended, or never began, with nothing answered.
    unanswered: Vec<String>,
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
    /// What it was last started with, kept whole so that it can be asked again, and when.
    asked: Option<Ask>,
    asked_at: u64,
    said: Option<Said>,
    /// When what it is doing now began.
    started_at: Option<u64>,
    /// How many turns of it have ended.
    turns: u64,
}

impl Member {
    fn busy(&self) -> bool {
        matches!(self.status.as_str(), "starting" | "running" | "waiting")
    }
    /// Is at work in `chain`, or has something of it waiting.
    fn within(&self, chain: &str) -> bool {
        (self.busy() && self.chain.as_ref().is_some_and(|own| own.id == chain)) || self.waiting.iter().any(|ask| ask.chain.id == chain)
    }
    fn public(&self) -> Value {
        let asked = self.asked.as_ref().map(|ask| json!({"id":ask.id,"by":ask.by,"text":head(&ask.text, ASKED),"at":millis(self.asked_at),"intent":ask.intent,"chain":ask.chain.id}));
        let said = self.said.as_ref().map(|said| json!({"text":said.text,"at":millis(said.at)}));
        let queued: Vec<Value> = self.waiting.iter().map(|ask| json!({"id":ask.id,"by":ask.by,"text":head(&ask.text, QUEUED)})).collect();
        json!({"name":self.name,"agent":self.agent,"agentName":self.agent_name,"model":self.model,"brief":self.brief,
            "store":self.store,"thread":self.thread,"status":self.status,"turn":self.turn,"error":self.error,"waiting":self.waiting.len(),
            "asked":asked,"said":said,"queued":queued,"startedAt":self.started_at.map(millis),"turns":self.turns})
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
    rules: Rules,
    /// What the lead and members asked that was not started, until the reader next speaks.
    held: Vec<Held>,
    /// The chains the lead gave out that it has yet to conclude.
    given: Vec<Given>,
    /// The lead is at work, by its own events. Not kept: what this process has not heard of is not at work.
    #[serde(skip)]
    lead_busy: bool,
    /// The chain a turn the helper began for the lead goes on in: whom it addresses there is asked within it.
    #[serde(skip)]
    lead_chain: Option<Chain>,
    /// The chains of asks on their way to a member: decided on, and not yet the member's.
    #[serde(skip)]
    pending: Vec<String>,
    created_at: u64,
    updated_at: u64,
}

impl Room {
    fn public(&self) -> Value {
        json!({"id":self.id,"lead":{"store":self.store,"thread":self.thread,"agent":self.agent,"name":self.agent_name},
            "cwd":self.cwd,"title":self.title,"members":self.members.iter().map(Member::public).collect::<Vec<_>>(),
            "notice":self.notice,"rules":self.rules,"held":self.held.iter().map(Held::public).collect::<Vec<_>>(),
            "createdAt":self.created_at,"updatedAt":self.updated_at})
    }
    /// Keeps an ask that was not started, for the reader to start after all or to forget.
    fn hold(&mut self, to: &str, ask: Ask, reason: &str) {
        self.held.push(Held { id: uuid::Uuid::new_v4().to_string(), to: to.to_owned(), reason: reason.to_owned(), at: storage::now(), ask });
        let over = self.held.len().saturating_sub(HELD);
        self.held.drain(..over);
    }
    /// `chain` is work the lead gave out: the lead's to conclude, where the room has it do so.
    fn give(&mut self, chain: &str) {
        if !self.rules.conclude || self.given.iter().any(|given| given.chain == chain) {
            return;
        }
        self.given.push(Given { chain: chain.to_owned(), ..Given::default() });
        let over = self.given.len().saturating_sub(GIVEN);
        self.given.drain(..over);
    }
    /// The reader took work of these chains in hand (stopped it, took it out of what waits): what
    /// comes of them is the reader's to ask about, not the lead's to conclude.
    fn taken(&mut self, chains: &[String]) {
        self.given.retain(|given| !chains.contains(&given.chain));
    }
    /// An ask of `chain` has reached its member, or will not.
    fn arrived(&mut self, chain: &str) {
        if let Some(at) = self.pending.iter().position(|pending| pending == chain) {
            self.pending.swap_remove(at);
        }
    }
    /// An ask the reader starts after all, or again: counted in its chain, on its way to its member
    /// for `device`, and the lead's to conclude where the lead asked it.
    fn allowed(&mut self, chains: &mut BTreeMap<String, u32>, ask: &mut Ask, device: &str) {
        // The reader's word starts it whatever its chain has come to: it goes on in a new one where that is used up.
        if !started(chains, &ask.chain, u32::MAX) {
            ask.chain.id = uuid::Uuid::new_v4().to_string();
            started(chains, &ask.chain, u32::MAX);
        }
        if ask.by == LEAD {
            self.give(&ask.chain.id);
        }
        self.pending.push(ask.chain.id.clone());
        self.device = device.to_owned();
        self.updated_at = storage::now();
    }
    /// A chain the lead gave out in which nothing is left to do and something was answered, taken
    /// off the record for the lead to conclude. One that came to nothing, or ended while the lead was
    /// at work, is let go: the lead is told of it ahead of its next turn as it always was.
    fn concluded(&mut self) -> Option<Given> {
        loop {
            let at = self.given.iter().position(|given| !self.pending.contains(&given.chain) && !self.members.iter().any(|member| member.within(&given.chain)))?;
            let given = self.given.remove(at);
            if self.rules.conclude && !self.lead_busy && given.answered {
                return Some(given);
            }
        }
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

/// How a member asked to review writes what it finds, so that a phone shows each finding at its place in the code.
const FINDINGS: &str = "Write each finding as one line of its own, the most serious first, in exactly this form:\n\
::code-comment{title=\"short title\" body=\"what is wrong and what to do\" file=\"relative/path\" start=12 end=14 priority=1}\n\
`priority` is 0 (must fix) to 3 (nice to have). `start` and `end` are the lines a finding is about and may be left out. \
Inside a value, put a backslash before a double quote or a backslash. One line for each finding.\n\
End your answer with one line of its own: `::review{verdict=\"pass\"}` when nothing must be fixed, else `::review{verdict=\"changes\"}`.";

/// What the lead is asked for in a turn begun for it to conclude.
const CONCLUDE: &str = "Check what they did, and tell the user what came of it. \
If something is missing, ask a member again: begin a line of its own in your final answer with `@name` and say what you need.";

/// What a member asked to review is told, inside what Pocket puts ahead: whose work, where to look, and how to say what it finds.
fn reviewing(room: &Room, ask: &Ask) -> String {
    let whose = match ask.of.as_slice() {
        [] => "everyone in this conversation".to_owned(),
        of => of.iter().map(|name| if name == LEAD { format!("the lead ({})", room.agent_name) } else { format!("\u{300c}{name}\u{300d}") }).collect::<Vec<_>>().join(", "),
    };
    format!(
        "This time you are asked to review, not to build. Review the work of {whose}: look at what changed in this folder (`git status`, `git diff`) \
         and at what was said in the conversation. Do not change any file.\n{FINDINGS}"
    )
}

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
    let review = ask.intent.as_deref() == Some(REVIEW);
    if review {
        body.push_str("\n\n");
        body.push_str(&reviewing(room, ask));
    }
    let (from, agent, words) = match ask.by.as_str() {
        USER => ("User".to_owned(), USER.to_owned(), ask.text.clone()),
        LEAD => (room.agent_name.clone(), room.agent.clone(), format!("The lead ({}) asks you:\n{}", room.agent_name, ask.text)),
        name => {
            let agent = room.members.iter().find(|other| other.name == name).map_or(String::new(), |other| other.agent.clone());
            (name.to_owned(), agent, format!("\u{300c}{name}\u{300d} asks you:\n{}", ask.text))
        }
    };
    // Whose work a review is of is names that hold nothing an attribute cannot: they are said whole.
    let more = match (review, ask.of.is_empty()) {
        (false, _) => String::new(),
        (true, true) => " intent=\"review\"".to_owned(),
        (true, false) => format!(" intent=\"review\" of=\"{}\"", ask.of.join(",")),
    };
    format!(
        "{} kind=\"team\" dispatch=\"{}\" by=\"{}\" member=\"{}\" from=\"{}\" agent=\"{}\" title=\"{}\" chain=\"{}\" depth=\"{}\"{more}>\n{body}\n{}\n\n{words}",
        digest::CONTEXT_OPEN,
        attribute(&ask.id),
        attribute(&ask.by),
        attribute(&member.name),
        attribute(&from),
        attribute(&agent),
        attribute(&room.title),
        attribute(&ask.chain.id),
        ask.chain.depth,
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

/// Counts one more start in `chain` (a member's, or a turn of the lead to conclude), unless work
/// has been passed on far enough in it: more than `depth` steps deep, or as often as a chain may.
fn started(chains: &mut BTreeMap<String, u32>, chain: &Chain, depth: u32) -> bool {
    if chains.len() > 2048 {
        chains.clear();
    }
    let count = chains.entry(chain.id.clone()).or_default();
    if chain.depth > depth || *count >= CHAIN {
        return false;
    }
    *count += 1;
    true
}

/// What a native's event came to: the room as it now stands, whom to start next, and what the
/// lead gave out that is now done with and its to conclude.
pub(super) struct Observed {
    pub room: Value,
    id: String,
    asks: Vec<(String, Ask)>,
    concluded: Option<Given>,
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
        for room in &mut saved.rooms {
            room.rules.depth = room.rules.depth.clamp(1, 3);
            for member in room.members.iter_mut().filter(|member| member.status == "starting") {
                member.status = "idle".into();
                member.chain = None;
                member.started_at = None;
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
        let now = storage::now();
        let (mut changed, mut answered, mut follow) = (false, None, Vec::new());
        match member {
            Some(member) => {
                let member = &mut room.members[member];
                let before = (member.status.clone(), member.turn.clone(), member.started_at);
                match method {
                    "turn/started" => {
                        answers.remove(&key);
                        member.status = "running".into();
                        member.turn = params["turn"]["id"].as_str().map(str::to_owned);
                        member.error = None;
                        member.started_at.get_or_insert(now);
                    }
                    "turn/completed" => {
                        member.status = if ended == Some("failed") { "failed" } else { "idle" }.into();
                        member.error = (ended == Some("failed")).then(|| "turn_failed".to_owned());
                        member.turn = None;
                        member.started_at = None;
                        member.turns += 1;
                        let chain = member.chain.take();
                        let text = answers.remove(&key).filter(|_| ended == Some("completed"));
                        if let Some(chain) = &chain {
                            // A turn that was stopped is work the reader took in hand: its chain is no longer the lead's to conclude.
                            if ended == Some("interrupted") {
                                room.given.retain(|given| given.chain != chain.id);
                            } else if let Some(given) = room.given.iter_mut().find(|given| given.chain == chain.id) {
                                match text {
                                    Some(_) => given.answered = true,
                                    None => given.unanswered.push(member.name.clone()),
                                }
                            }
                        }
                        if let Some(text) = text {
                            member.said = Some(Said { text: head(&text, ANSWERED), at: now });
                            answered = Some((member.name.clone(), text, chain));
                        }
                        if !member.waiting.is_empty() {
                            let next = member.waiting.remove(0);
                            room.pending.push(next.chain.id.clone());
                            follow.push((member.name.clone(), next));
                        }
                        changed = true;
                    }
                    "serverRequest/resolved" if member.status == "waiting" => member.status = "running".into(),
                    _ if asks => member.status = "waiting".into(),
                    _ => {}
                }
                changed |= before != (member.status.clone(), member.turn.clone(), member.started_at);
            }
            None => match method {
                "turn/started" => {
                    answers.remove(&key);
                    room.lead_busy = true;
                }
                "turn/completed" => {
                    room.lead_busy = false;
                    // A turn begun for it to conclude goes on in the chain it concludes; any other begins one.
                    let chain = room.lead_chain.take();
                    if let Some(text) = answers.remove(&key).filter(|_| ended == Some("completed")) {
                        answered = Some((LEAD.to_owned(), text, chain));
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
            // What is not started may be started by the reader after all: in a chain of its own, one for all this answer asked.
            let fresh = Chain { id: uuid::Uuid::new_v4().to_string(), depth: 1 };
            let id = uuid::Uuid::new_v4().to_string();
            let rule = if by == LEAD { (!room.rules.delegate).then_some("delegate_off") } else { (!room.rules.relay).then_some("relay_off") };
            let mut to = Vec::new();
            for (name, asked) in addressed {
                let ask = Ask { id: id.clone(), by: by.clone(), text: clipped(&asked, ASK), chain: next.clone(), ..Ask::default() };
                match rule.or_else(|| (!started(chains, &next, room.rules.depth)).then_some("chain_limit")) {
                    Some(reason) => {
                        if reason == "chain_limit" {
                            room.notice = Some(reason.into());
                        }
                        room.hold(&name, Ask { chain: fresh.clone(), ..ask }, reason);
                    }
                    None => {
                        room.pending.push(next.id.clone());
                        follow.push((name.clone(), ask));
                        to.push(name);
                    }
                }
            }
            if by == LEAD && !to.is_empty() {
                room.give(&next.id);
            }
            room.said(&by, to, &text);
            changed = true;
        }
        if !changed {
            return None;
        }
        // Only the end of a member's turn leaves a chain with nothing more to do in it.
        let concluded = if ended.is_some() && member.is_some() { room.concluded() } else { None };
        room.updated_at = now;
        let observed = Observed { room: room.public(), id: room.id.clone(), asks: follow, concluded, device: room.device.clone() };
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
        // What was held for a member that is no longer here is no one's to start.
        room.held.retain(|held| room.members.iter().any(|member| member.name == held.to));
        room.updated_at = storage::now();
    }
    /// `{runtimeId, threadId, members, rules?}` from a phone: the conversation in front of it has
    /// these members from now on, and works by these rules where any are given. No members, and it
    /// is an ordinary conversation again; what its members said stays where it is, each in a
    /// conversation of its own.
    pub(super) async fn team_save(&self, device: &str, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "runtimeId" | "threadId" | "members" | "rules")));
        let (runtime, thread) = (field(p, "runtimeId")?, field(p, "threadId")?);
        let ruled = Rules::default().with(&p["rules"]).is_some();
        let listed = roles(&p["members"]).filter(|_| known && ruled && crate::settings::valid_thread(thread)).ok_or_else(Self::team_invalid)?;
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
                let room = &mut saved.rooms[at];
                Self::team_seat(room, members);
                // A rule that is given is the room's from now on; one that is not stays as it is.
                if let Some(rules) = room.rules.with(&p["rules"]) {
                    room.rules = rules;
                }
                room.device = device.to_owned();
                room.public()
            };
            self.teams.save(&saved);
            room
        };
        self.team_changed(&room);
        Ok(json!({"room":room}))
    }
    /// `{runtimeId, threadId, text, to?, intent?, of?}` from a phone: what it says in the conversation
    /// in front of it, to the members it addresses there and the ones named beside it (`to`). Each is
    /// started with it, or is given it when it is free. With `intent: "review"` they are told, ahead
    /// of the words and never in them, to review the work of `of` (everyone's where no one is named).
    pub(super) async fn team_send(&self, device: &str, p: &Value) -> Result<Value> {
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "runtimeId" | "threadId" | "text" | "commandId" | "to" | "intent" | "of")));
        let (runtime, thread) = (field(p, "runtimeId")?, field(p, "threadId")?);
        let text = p["text"].as_str().map(str::trim).filter(|text| known && !text.is_empty() && text.len() <= ASK).ok_or_else(Self::team_invalid)?;
        let named = |raw: &Value, most: usize| -> Option<Vec<String>> {
            if raw.is_null() {
                return Some(Vec::new());
            }
            raw.as_array().filter(|listed| listed.len() <= most)?.iter().map(|name| name.as_str().filter(|name| !name.is_empty()).map(str::to_owned)).collect()
        };
        let review = match p["intent"].as_str() {
            None if p["intent"].is_null() => false,
            Some(REVIEW) => true,
            _ => return Err(Self::team_invalid()),
        };
        // Whose work it is says something only of a review.
        let (also, of) = named(&p["to"], MEMBERS).zip(named(&p["of"], MEMBERS + 1)).filter(|(_, of)| review || of.is_empty()).ok_or_else(Self::team_invalid)?;
        let command = p["commandId"].as_str().filter(|command| !command.is_empty() && command.len() <= 128);
        if let Some(answer) = command.and_then(|command| self.teams.sent.lock().unwrap_or_else(|e| e.into_inner()).iter().find(|(known, _)| known == command).map(|(_, answer)| answer.clone())) {
            return Ok(answer);
        }
        let source = self.collab_source(runtime).await?;
        let store = self.collab_owner(&source).await?.0;
        let (id, to, ask) = {
            let mut saved = self.teams.held();
            let (at, _) = saved.find(&store, thread).filter(|(_, member)| member.is_none()).ok_or_else(Self::team_missing)?;
            let Saved { rooms, chains, .. } = &mut *saved;
            let room = &mut rooms[at];
            let names: Vec<&str> = room.members.iter().map(|member| member.name.as_str()).collect();
            // A name given beside the text is a member's as the room has it, whatever its case.
            let member = |name: &String| names.iter().find(|known| known.to_lowercase() == name.to_lowercase()).map(|known| (*known).to_owned());
            // The ones the text addresses come first, as they were named in it.
            let mut to: Vec<String> = mentions(text, &names, true).into_iter().map(|(name, _)| name).collect();
            for name in &also {
                let name = member(name).ok_or_else(Self::team_invalid)?;
                if !to.contains(&name) {
                    to.push(name);
                }
            }
            let of = of.iter().map(|name| if name == LEAD { Some(LEAD.to_owned()) } else { member(name) }).collect::<Option<Vec<_>>>().ok_or_else(Self::team_invalid)?;
            if to.is_empty() {
                return Err(classify(anyhow::anyhow!("The message addresses no member"), Code::InvalidParams));
            }
            let ask = Ask { id: uuid::Uuid::new_v4().to_string(), by: USER.into(), text: text.to_owned(), chain: Chain { id: uuid::Uuid::new_v4().to_string(), depth: 0 },
                intent: review.then(|| REVIEW.to_owned()), of };
            for _ in &to {
                started(chains, &ask.chain, room.rules.depth);
                room.pending.push(ask.chain.id.clone());
            }
            room.said(USER, to.clone(), text);
            room.device = device.to_owned();
            // The reader has spoken: what was not started before it did is behind it.
            room.notice = None;
            room.held.clear();
            room.updated_at = storage::now();
            let id = room.id.clone();
            self.teams.save(&saved);
            (id, to, ask)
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
            // From here on it is the member's, or no one's.
            room.arrived(&ask.chain.id);
            let Some(at) = room.members.iter().position(|member| member.name == to) else { return };
            let now = storage::now();
            let begun = if room.members[at].busy() {
                if room.members[at].waiting.len() < WAITING {
                    room.members[at].waiting.push(ask.clone());
                }
                None
            } else {
                let words = opening(room, &room.members[at], &ask);
                // What it is told if it has to begin again in a new conversation: all that was said.
                let whole = opening(room, &Member { told: 0, ..room.members[at].clone() }, &ask);
                let seq = room.seq;
                let member = &mut room.members[at];
                let told = member.told;
                member.status = "starting".into();
                member.error = None;
                member.told = seq;
                member.chain = Some(ask.chain.clone());
                member.asked = Some(ask.clone());
                member.asked_at = now;
                member.started_at = Some(now);
                Some((words, whole, member.clone(), told, room.cwd.clone(), room.title.clone()))
            };
            room.updated_at = now;
            let room = room.public();
            self.teams.save(&saved);
            (begun, room)
        };
        self.team_changed(&room);
        let Some((words, whole, member, told, cwd, title)) = begun else { return };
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
                        known.started_at = None;
                        // It heard nothing: what was said is still to be told it.
                        known.told = told;
                        known.waiting.clear();
                        // The lead, if this was its to conclude, is told that nothing came of it.
                        if let Some(given) = room.given.iter_mut().find(|given| given.chain == ask.chain.id) {
                            given.unanswered.push(to.to_owned());
                        }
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
            self.team_resume(device, &runtime, &member.thread).await?;
            member.thread.clone()
        };
        let turn = self.team_turn(device, &runtime, &thread, words).await?;
        if fresh {
            let name: String = format!("{} \u{b7} {}", if title.is_empty() { "Team" } else { title }, member.name).chars().take(120).collect();
            let _ = self.native_request(device, &native(&runtime, "thread/name/set", json!({"threadId":thread,"name":name}))).await;
        }
        Ok((store, thread, turn["turn"]["id"].as_str().map(str::to_owned)))
    }
    /// Has `runtime` take up a conversation it does not hold.
    async fn team_resume(&self, device: &str, runtime: &str, thread: &str) -> Result<()> {
        let loaded = self.state.lock().await.runtimes.get(runtime).is_some_and(|r| r.loaded.contains(thread));
        if !loaded {
            self.native_request(device, &json!({"runtimeId":runtime,"method":"thread/resume","params":{"threadId":thread}})).await?;
        }
        Ok(())
    }
    /// Begins a turn of `thread` whose one input is `words`, as a phone would begin it.
    async fn team_turn(&self, device: &str, runtime: &str, thread: &str, words: &str) -> Result<Value> {
        let sent = json!({"threadId":thread,"input":[{"type":"text","text":words}],"clientUserMessageId":uuid::Uuid::new_v4().to_string()});
        let begin = json!({"runtimeId":runtime,"method":"turn/start","params":sent});
        match self.native_request(device, &begin).await {
            // A refusal means nothing was begun. Some pass by themselves (the assistant's own records read while
            // they are being written: "retry after reconciliation"), so the turn is asked for once more, a moment on.
            Err(refused) if matches!(crate::error::classification(&refused), Some(Code::Rejected | Code::OperationInProgress)) => {
                tokio::time::sleep(REFUSED).await;
                self.native_request(device, &begin).await
            }
            turn => turn,
        }
    }
    /// Starts the members an answer addressed and the member whose turn is over with what waited for
    /// it, then has the lead conclude what it gave out, where that is now done with.
    pub(super) async fn team_follow(self: Arc<Self>, observed: Observed) {
        if observed.asks.is_empty() && observed.concluded.is_none() {
            return;
        }
        if !self.device_exists(&observed.device).await {
            // There is no one to start them for: they are no longer on their way.
            if let Some(room) = self.teams.held().rooms.iter_mut().find(|room| room.id == observed.id) {
                observed.asks.iter().for_each(|(_, ask)| room.arrived(&ask.chain.id));
            }
            return;
        }
        let asked = !observed.asks.is_empty();
        for (to, ask) in observed.asks {
            self.team_ask(&observed.id, &to, ask, &observed.device).await;
        }
        match observed.concluded {
            Some(given) => self.team_conclude(&observed.id, given, &observed.device).await,
            // One that could not be started may have been the last the lead was waiting for.
            None if asked => self.team_settle(&observed.id, &observed.device).await,
            None => {}
        }
    }
    /// Has the lead conclude what it gave out where that came to its end without a turn ending:
    /// the last member it went to could not be started, or is no longer in the room.
    async fn team_settle(&self, id: &str, device: &str) {
        let concluded = {
            let mut saved = self.teams.held();
            let Some(room) = saved.rooms.iter_mut().find(|room| room.id == id) else { return };
            let before = room.given.len();
            let concluded = room.concluded();
            if room.given.len() != before {
                self.teams.save(&saved);
            }
            concluded
        };
        if let Some(given) = concluded {
            self.team_conclude(id, given, device).await;
        }
    }
    /// Gives the lead a turn of its own to say what came of the work it gave out: begun for the
    /// room's device as a member's turn is, with what the members said since its last turn and
    /// nothing of the reader's. What it answers there goes on in the same chain, so whom it then
    /// asks again is counted with the rest.
    async fn team_conclude(&self, id: &str, given: Given, device: &str) {
        let (begun, room) = {
            let mut saved = self.teams.held();
            let Saved { rooms, chains, .. } = &mut *saved;
            let Some(room) = rooms.iter_mut().find(|room| room.id == id) else { return };
            // The reader may have spoken to the lead meanwhile: then it has been told, or is at work and will be.
            let Some(since) = room.since(room.lead_told, LEAD, None).filter(|_| room.rules.conclude && !room.lead_busy) else { return };
            let chain = Chain { id: given.chain, depth: 0 };
            let begun = if started(chains, &chain, room.rules.depth) {
                let mut body = format!("The members you asked have finished. Said in the conversation since your last turn:\n\n{since}\n\n");
                let mut silent: Vec<String> = Vec::new();
                for name in given.unanswered {
                    if !silent.contains(&name) {
                        silent.push(name);
                    }
                }
                if !silent.is_empty() {
                    let names: Vec<String> = silent.iter().map(|name| format!("\u{300c}{name}\u{300d}")).collect();
                    body.push_str(&format!("Ended without an answer: {}.\n\n", names.join(", ")));
                }
                body.push_str(CONCLUDE);
                let words = format!(
                    "{} kind=\"team\" by=\"team\" member=\"\" intent=\"conclude\" chain=\"{}\" from=\"Pocket\" agent=\"pocket\" title=\"{}\">\n{body}\n{}",
                    digest::CONTEXT_OPEN,
                    attribute(&chain.id),
                    attribute(&room.title),
                    digest::CONTEXT_CLOSE,
                );
                let told = room.lead_told;
                room.lead_told = room.seq;
                room.lead_chain = Some(chain.clone());
                Some((words, told, room.seq, chain, room.agent.clone(), room.store.clone(), room.thread.clone()))
            } else {
                // The lead has had its turns of this chain: the reader is told that it stopped here.
                room.notice = Some("chain_limit".into());
                room.updated_at = storage::now();
                None
            };
            let room = room.public();
            self.teams.save(&saved);
            (begun, room)
        };
        let Some((words, told, seq, chain, agent, store, thread)) = begun else { return self.team_changed(&room) };
        let turn: Result<Value> = async {
            let runtime = self.team_runtime(&agent, &store, &thread).await?;
            self.team_resume(device, &runtime, &thread).await?;
            self.team_turn(device, &runtime, &thread, &words).await
        }
        .await;
        if let Err(error) = turn {
            // Nothing was begun, so nothing was told: it is told the same ahead of its next turn.
            eprintln!("The lead of team {id} was not given its turn to conclude: {error:#}");
            let mut saved = self.teams.held();
            if let Some(room) = saved.rooms.iter_mut().find(|room| room.id == id) {
                if room.lead_told == seq {
                    room.lead_told = told;
                }
                if room.lead_chain.as_ref() == Some(&chain) {
                    room.lead_chain = None;
                }
                self.teams.save(&saved);
            }
        }
    }
    /// A turn a phone begins in a conversation that leads a team: what the reader says is kept
    /// for the members to be told, and the lead is told ahead of it who the members are (once,
    /// and again when they change) and what they said since its last turn.
    pub(super) async fn team_lead_turn(&self, runtime: &str, thread: &str, device: &str, params: &mut Value) {
        let Some(store) = self.state.lock().await.runtimes.get(runtime).map(|r| r.store.clone()) else { return };
        // A turn the helper begins for the lead to conclude says all there is to say, and is not the reader speaking.
        let concluding = format!("{} kind=\"team\" by=\"team\"", digest::CONTEXT_OPEN);
        if params["input"][0]["text"].as_str().is_some_and(|text| text.starts_with(&concluding)) {
            return;
        }
        let mut saved = self.teams.held();
        let Some((at, None)) = saved.find(&store, thread) else { return };
        let room = &mut saved.rooms[at];
        let said: Vec<&str> = params["input"].as_array().into_iter().flatten().filter(|item| item["type"] == "text").filter_map(|item| item["text"].as_str()).collect();
        let said = digest::without_context(&said.join("\n")).trim().to_owned();
        let since = room.since(room.lead_told, LEAD, None);
        let members = room.others(None);
        // A lead that is given a turn when its members are done has no reason to sit out theirs in its own.
        let wait = if room.rules.conclude {
            " When the members you asked have all finished, you are given a turn of your own to check what they did and tell the user: end your turn once you have asked them, and do not wait for them in it."
        } else {
            ""
        };
        let mut body = String::new();
        if room.lead_knows != members {
            body.push_str(&format!(
                "This conversation has a team, and you lead it: what the user says without addressing anyone comes to you. \
                 The members, each an AI coding agent with a context of its own, at work in this same folder:\n{members}\n\n\
                 The user addresses a member with `@name`. You can too: begin a line of its own in your final answer with `@name` and say what you need, \
                 and that member is started with it. Do so when the user asks or the work calls for it, and do the rest yourself. \
                 What members answer is told to you ahead of your next turn; never undo what one of them changed.{wait}"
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
        // The reader has spoken: what was not started before it did is behind it, and what the lead answers begins anew.
        let forgot = room.notice.take().is_some() | !std::mem::take(&mut room.held).is_empty();
        room.lead_chain = None;
        let public = forgot.then(|| room.public());
        let title = attribute(&room.title);
        self.teams.save(&saved);
        drop(saved);
        if let Some(room) = public {
            self.team_changed(&room);
        }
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
            // What is stopped is work the reader took in hand: the lead is not to conclude it by itself.
            let mut taken = Vec::new();
            for member in room.members.iter_mut().filter(|member| only.is_none_or(|only| member.name == only)) {
                taken.extend(member.waiting.drain(..).map(|ask| ask.chain.id).chain(member.chain.iter().map(|chain| chain.id.clone())));
                if member.busy() && !member.thread.is_empty() {
                    stopping.push(member.clone());
                } else if member.status == "starting" {
                    member.status = "idle".into();
                    member.chain = None;
                    member.started_at = None;
                }
            }
            room.taken(&taken);
            if only.is_none() {
                room.given.clear();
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
    /// The room and the member of it a request names, and the one thing of theirs it is about, where it names one.
    fn team_about<'a>(p: &'a Value, keys: &[&str]) -> Result<(&'a str, &'a str, Option<&'a str>)> {
        let short = |raw: &'a Value| raw.as_str().filter(|text| !text.is_empty() && text.len() <= 128);
        let known = p.as_object().is_some_and(|o| o.keys().all(|key| keys.contains(&key.as_str())));
        let only = match &p["id"] {
            Value::Null => None,
            id => Some(short(id).ok_or_else(Self::team_invalid)?),
        };
        let member = if keys.contains(&"member") { short(&p["member"]) } else { Some("") };
        short(&p["roomId"]).zip(member).filter(|_| known).map(|(id, member)| (id, member, only)).ok_or_else(Self::team_invalid)
    }
    fn team_busy() -> anyhow::Error {
        classify(anyhow::anyhow!("The member is at work"), Code::Rejected)
    }
    /// The room as it stands now, for the answer to a request that started something.
    fn team_room(&self, id: &str) -> Result<Value> {
        let room = self.teams.held().rooms.iter().find(|room| room.id == id).map(Room::public).ok_or_else(Self::team_missing)?;
        Ok(json!({"room":room}))
    }
    /// `{roomId, member}` from a phone: the member is started again with what it was last asked, by
    /// whom it was asked, as work of its own: a new chain, and shown as said anew.
    pub(super) async fn team_retry(&self, device: &str, p: &Value) -> Result<Value> {
        let (id, name, _) = Self::team_about(p, &["roomId", "member"])?;
        let ask = {
            let mut saved = self.teams.held();
            let Saved { rooms, chains, .. } = &mut *saved;
            let room = rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
            let member = room.members.iter().find(|member| member.name == name).ok_or_else(Self::team_missing)?;
            if member.busy() {
                return Err(Self::team_busy());
            }
            let asked = member.asked.clone().ok_or_else(|| classify(anyhow::anyhow!("The member was never asked"), Code::Rejected))?;
            // What the reader said is no step passed on; what the lead or a member asked is one.
            let chain = Chain { id: uuid::Uuid::new_v4().to_string(), depth: u32::from(asked.by != USER) };
            let mut ask = Ask { id: uuid::Uuid::new_v4().to_string(), chain, ..asked };
            room.allowed(chains, &mut ask, device);
            self.teams.save(&saved);
            ask
        };
        self.team_ask(id, name, ask, device).await;
        self.team_settle(id, device).await;
        self.team_room(id)
    }
    /// `{roomId, member, id?}`: forgets one thing that waits for the member to be free, or all of it.
    pub(super) fn team_unqueue(&self, p: &Value) -> Result<Value> {
        let (id, name, only) = Self::team_about(p, &["roomId", "member", "id"])?;
        let room = {
            let mut saved = self.teams.held();
            let room = saved.rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
            let member = room.members.iter_mut().find(|member| member.name == name).ok_or_else(Self::team_missing)?;
            let (gone, kept): (Vec<Ask>, Vec<Ask>) = std::mem::take(&mut member.waiting).into_iter().partition(|ask| only.is_none_or(|only| ask.id == only));
            member.waiting = kept;
            // What was taken out of what waits is work taken in hand: the lead is not to conclude it by itself.
            let taken: Vec<String> = gone.into_iter().map(|ask| ask.chain.id).collect();
            room.taken(&taken);
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            room
        };
        self.team_changed(&room);
        Ok(json!({"room":room}))
    }
    /// `{roomId, member}` from a phone: the member begins anew the next time it is asked, in a
    /// conversation yet to be begun and told all that was said. The one it had is put away.
    pub(super) async fn team_reset(&self, device: &str, p: &Value) -> Result<Value> {
        let (id, name, _) = Self::team_about(p, &["roomId", "member"])?;
        let ((store, thread), room) = {
            let mut saved = self.teams.held();
            let room = saved.rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
            let member = room.members.iter_mut().find(|member| member.name == name).ok_or_else(Self::team_missing)?;
            if member.busy() {
                return Err(Self::team_busy());
            }
            let old = (std::mem::take(&mut member.store), std::mem::take(&mut member.thread));
            (member.status, member.turn, member.error, member.why, member.chain, member.started_at) = ("idle".into(), None, None, None, None, None);
            // What it was last asked stays, to be asked of it again; what it answered was said in the conversation it had.
            (member.told, member.turns, member.said) = (0, 0, None);
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            (old, room)
        };
        self.team_changed(&room);
        // Put away where a runtime that holds it is at hand: nothing is started for that, and it is no failure of the request.
        if !thread.is_empty() {
            let archived: Result<Value> = async {
                let runtime = self.collab_runtime(&End { store, thread: thread.clone(), ..End::default() }).await?;
                self.native_request(device, &json!({"runtimeId":runtime,"method":"thread/archive","params":{"threadId":thread}})).await
            }
            .await;
            if let Err(error) = archived {
                eprintln!("Member {name} of team {id} begins anew, and the conversation it had was not put away: {error:#}");
            }
        }
        Ok(json!({"room":room}))
    }
    /// `{roomId, id?, start}`: what was not started is started after all, as if the reader had
    /// allowed it (`start`), or is forgotten: the one named, or all of it. Only a phone starts
    /// anything: the computer's own window has no `device`, and may only forget.
    pub(super) async fn team_held(&self, device: Option<&str>, p: &Value) -> Result<Value> {
        let (id, _, only) = Self::team_about(p, &["roomId", "id", "start"])?;
        let device = match (p["start"].as_bool().ok_or_else(Self::team_invalid)?, device) {
            (true, None) => return Err(classify(anyhow::anyhow!("Unsupported team request"), Code::Unsupported)),
            (true, device) => device,
            (false, _) => None,
        };
        let (asks, room) = {
            let mut saved = self.teams.held();
            let Saved { rooms, chains, .. } = &mut *saved;
            let room = rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
            let (taken, kept): (Vec<Held>, Vec<Held>) = std::mem::take(&mut room.held).into_iter().partition(|held| only.is_none_or(|only| held.id == only));
            room.held = kept;
            // Forgetting what is already gone is done; starting it is not.
            if device.is_some() && only.is_some() && taken.is_empty() {
                return Err(classify(anyhow::anyhow!("No such ask is held"), Code::NotFound));
            }
            let mut asks = Vec::new();
            for mut held in taken {
                if let Some(device) = device {
                    room.allowed(chains, &mut held.ask, device);
                    asks.push((held.to, held.ask));
                }
            }
            // With nothing left that was not started there is nothing left to say of it.
            if room.held.is_empty() {
                room.notice = None;
            }
            room.updated_at = storage::now();
            let room = room.public();
            self.teams.save(&saved);
            (asks, room)
        };
        self.team_changed(&room);
        let Some(device) = device.filter(|_| !asks.is_empty()) else { return Ok(json!({"room":room})) };
        // One after another, as the members a message addresses are.
        for (to, ask) in asks {
            self.team_ask(id, &to, ask, device).await;
        }
        self.team_settle(id, device).await;
        self.team_room(id)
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
    /// What the computer's own window asks: the teams, a member stopped, the roles and the rules of
    /// a team changed, what waits or was not started forgotten, and the teams kept. Nothing is said
    /// to a member from here, and nothing is started.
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
                let known = p.as_object().is_some_and(|o| o.keys().all(|key| matches!(key.as_str(), "roomId" | "members" | "rules")));
                let id = p["roomId"].as_str().filter(|_| known && Rules::default().with(&p["rules"]).is_some()).ok_or_else(Self::team_invalid)?;
                let listed = roles(&p["members"]).filter(|listed| !listed.is_empty()).ok_or_else(Self::team_invalid)?;
                let members = self.team_named(listed).await;
                let room = {
                    let mut saved = self.teams.held();
                    let room = saved.rooms.iter_mut().find(|room| room.id == id).ok_or_else(Self::team_missing)?;
                    Self::team_seat(room, members);
                    if let Some(rules) = room.rules.with(&p["rules"]) {
                        room.rules = rules;
                    }
                    let room = room.public();
                    self.teams.save(&saved);
                    room
                };
                self.team_changed(&room);
                Ok(json!({"room":room}))
            }
            "team/unqueue" => self.team_unqueue(p),
            "team/held" => self.team_held(None, p).await,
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

    #[test]
    fn rules_change_only_where_something_is_said_of_them_and_a_room_kept_before_them_works_as_it_did() {
        let rules = Rules::default();
        assert_eq!(json!(rules), json!({"delegate":true,"relay":true,"conclude":true,"depth":2}));
        assert_eq!(rules.with(&Value::Null), Some(rules.clone()));
        assert_eq!(rules.with(&json!({})), Some(rules.clone()));
        let quiet = rules.with(&json!({"relay":false,"depth":1})).unwrap();
        assert_eq!(quiet, Rules { relay: false, depth: 1, ..Rules::default() });
        assert_eq!(quiet.with(&json!({"conclude":false})).unwrap(), Rules { relay: false, conclude: false, depth: 1, ..Rules::default() }, "what is not named stays");
        for bad in [json!({"depth":0}), json!({"depth":4}), json!({"depth":"2"}), json!({"relay":1}), json!({"lead":true}), json!([]), json!("all")] {
            assert!(rules.with(&bad).is_none(), "{bad}");
        }
        // A file written before rooms had rules, or members what they were asked.
        let old = json!({"rooms":[{"id":"r","store":"s","thread":"t","members":[{"name":"QA","agent":"codex","status":"running","waiting":[{"id":"a","by":"user","text":"x","chain":{"id":"c","depth":0}}]}]}]});
        let saved: Saved = serde_json::from_value(old).unwrap();
        let room = saved.rooms[0].public();
        assert_eq!((&room["rules"], &room["held"]), (&json!(rules), &json!([])));
        assert_eq!(room["members"][0]["queued"], json!([{"id":"a","by":"user","text":"x"}]));
        assert_eq!((&room["members"][0]["asked"], &room["members"][0]["said"], &room["members"][0]["startedAt"], &room["members"][0]["turns"]), (&Value::Null, &Value::Null, &Value::Null, &json!(0)));
        // What is only this process's to know is not written down.
        let kept = serde_json::to_value(&Room { lead_busy: true, pending: vec!["c".into()], lead_chain: Some(Chain::default()), ..Room::default() }).unwrap();
        assert!(["leadBusy", "leadChain", "pending"].iter().all(|key| kept.get(key).is_none()), "{kept}");
    }

    #[test]
    fn what_a_room_says_of_itself_is_the_head_of_what_was_said() {
        assert_eq!(head("  short  ", 5), "short");
        assert_eq!(head("exactly", 7), "exactly");
        assert_eq!(head("too long by far", 8), "too lon\u{2026}");
        assert_eq!(head(&"字".repeat(300), ASKED).chars().count(), ASKED);
    }

    #[test]
    fn a_chain_the_lead_gave_out_is_its_to_conclude_once_nothing_of_it_is_left_and_something_was_answered() {
        let at = |status: &str, chain: &str| Member { name: "m".into(), status: status.into(), chain: Some(Chain { id: chain.into(), depth: 1 }), ..Member::default() };
        let mut room = Room { members: vec![at("running", "x")], ..Room::default() };
        room.give("x");
        room.give("x");
        assert_eq!(room.given.len(), 1);
        assert_eq!(room.concluded(), None, "a member is still at work in it");
        room.members[0].status = "idle".into();
        room.pending.push("x".into());
        assert_eq!(room.concluded(), None, "an ask of it is on its way to a member");
        room.arrived("x");
        room.members[0].waiting.push(Ask { chain: Chain { id: "x".into(), depth: 2 }, ..Ask::default() });
        assert_eq!(room.concluded(), None, "something of it waits for a member");
        room.members[0].waiting.clear();
        assert_eq!((room.concluded(), room.given.len()), (None, 0), "nothing came of it: it is let go");
        room.give("y");
        room.given[0].answered = true;
        room.lead_busy = true;
        assert_eq!((room.concluded(), room.given.len()), (None, 0), "the lead is at work: it is told ahead of its next turn");
        room.lead_busy = false;
        room.give("z");
        room.given[0].answered = true;
        assert_eq!(room.concluded().map(|given| given.chain), Some("z".to_owned()));
        // Work the reader took in hand, and a room that has the lead conclude nothing.
        room.give("w");
        room.taken(&["w".to_owned()]);
        room.rules.conclude = false;
        room.give("v");
        assert!(room.given.is_empty());
    }

    #[test]
    fn what_was_not_started_is_kept_only_so_far_and_goes_with_the_member_it_was_for() {
        let seat = |name: &str| Member { name: name.into(), agent: "codex".into(), ..Member::default() };
        let mut room = Room { members: vec![seat("a"), seat("b")], ..Room::default() };
        room.hold("a", Ask { by: LEAD.into(), text: "@a x".into(), ..Ask::default() }, "delegate_off");
        room.hold("b", Ask { by: "a".into(), text: "@b y".into(), ..Ask::default() }, "relay_off");
        let said = room.public()["held"].clone();
        assert_eq!((&said[0]["by"], &said[0]["to"], &said[0]["text"], &said[0]["reason"]), (&json!("lead"), &json!("a"), &json!("@a x"), &json!("delegate_off")));
        assert!(said[0]["id"] != said[1]["id"] && said[0].get("ask").is_none(), "{said}");
        Broker::team_seat(&mut room, vec![seat("b"), seat("c")]);
        assert_eq!(room.held.iter().map(|held| held.to.as_str()).collect::<Vec<_>>(), ["b"]);
        for n in 0..12 {
            room.hold("b", Ask { text: n.to_string(), ..Ask::default() }, "chain_limit");
        }
        assert_eq!((room.held.len(), room.held[HELD - 1].ask.text.as_str(), room.held[0].ask.text.as_str()), (HELD, "11", "4"), "the oldest go first");
    }
}
