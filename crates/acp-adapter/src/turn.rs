//! One turn as the agent reports it (`session/update`), said the way Codex says a turn: items
//! that start, grow and complete.
use crate::{
    diff,
    store::{Store, clip},
};
use serde_json::{Value, json};
use std::{collections::HashMap, time::Instant};
use tokio::sync::mpsc;

/// Per output or result. A frame the Runtime Host would refuse is never made of one of these.
const OUTPUT_LIMIT: usize = 256 * 1024;
const DIFF_LIMIT: usize = 512 * 1024;
const ARGUMENTS_LIMIT: usize = 64 * 1024;

pub(crate) fn new_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as i64)
}

/// Where a turn's events and finished items go.
pub(crate) struct Ctx<'a> {
    pub out: &'a mpsc::UnboundedSender<Value>,
    pub store: &'a mut Store,
    pub thread: &'a str,
    pub cwd: &'a str,
    pub agent: &'a str,
}

impl Ctx<'_> {
    pub fn emit(&self, method: &str, mut params: Value) {
        params["threadId"] = json!(self.thread);
        let _ = self.out.send(json!({"method":method,"params":params}));
    }
    fn started(&self, turn: &str, item: &Value) {
        self.emit("item/started", json!({"turnId":turn,"item":item}));
    }
    /// A finished item is on disk before it is announced.
    fn completed(&mut self, turn: &str, item: &Value) {
        if let Err(error) = self.store.append(self.thread, &[json!({"k":"item","turnId":turn,"item":item})]) {
            eprintln!("pocket-acp-adapter: item not recorded: {error:#}");
        }
        self.emit("item/completed", json!({"turnId":turn,"item":item}));
    }
}

/// The words of a content block: text as it is, a link as a link, anything else nothing.
pub(crate) fn words(content: &Value) -> String {
    match content["type"].as_str() {
        Some("text") => content["text"].as_str().unwrap_or("").to_owned(),
        Some("resource_link") => {
            let uri = content["uri"].as_str().unwrap_or("");
            format!("[{}]({uri})", content["name"].as_str().unwrap_or(uri))
        }
        Some("resource") => content["resource"]["text"].as_str().unwrap_or("").to_owned(),
        _ => String::new(),
    }
}

/// An output that is one fenced block (Claude Code wraps a command's output in ```console) without its fence.
fn unfence(text: &str) -> String {
    let body = text
        .trim_end()
        .strip_prefix("```")
        .and_then(|rest| rest.strip_suffix("```"))
        .and_then(|rest| rest.split_once('\n'))
        .filter(|(info, body)| !info.contains('`') && !body.contains("\n```"))
        .map(|(_, body)| body);
    match body {
        Some(body) if body.trim().is_empty() => String::new(),
        Some(body) => body.to_owned(),
        None => text.to_owned(),
    }
}

/// What a tool's raw result says in words, where it has a field that is plainly its output.
fn raw_text(output: &Value) -> String {
    if let Some(text) = output.as_str() {
        return text.to_owned();
    }
    for key in ["output", "aggregated_output", "formatted_output", "content"] {
        if let Some(text) = output[key].as_str().filter(|text| !text.is_empty()) {
            return text.to_owned();
        }
    }
    let streams: Vec<&str> = ["stdout", "stderr"]
        .iter()
        .filter_map(|key| output[*key].as_str())
        .filter(|text| !text.is_empty())
        .collect();
    streams.join("\n")
}

fn exit_code(update: &Value) -> Option<i64> {
    [
        "/rawOutput/exitCode",
        "/rawOutput/exit_code",
        "/rawOutput/metadata/exit",
        "/rawOutput/metadata/exit_code",
        "/rawOutput/metadata/exitCode",
        "/_meta/terminal_exit/exit_code",
    ]
    .iter()
    .find_map(|path| update.pointer(path).and_then(Value::as_i64))
}

fn distinct_paths<'a>(parts: impl Iterator<Item = &'a Value>) -> Vec<String> {
    let mut paths: Vec<String> = Vec::new();
    for path in parts.filter_map(|part| part["path"].as_str()) {
        if !paths.iter().any(|known| known == path) {
            paths.push(path.to_owned());
        }
    }
    paths
}

#[derive(Clone, Copy, PartialEq)]
enum Shape {
    Command,
    Files,
    Tool,
}

/// One ACP tool call, and the Codex item it is shown as once it can be told which.
struct Tool {
    item: String,
    index: Option<usize>,
    shape: Shape,
    kind: String,
    title: String,
    status: String,
    input: Value,
    output: Value,
    content: Vec<Value>,
    locations: Vec<Value>,
    name: Option<String>,
    exit: Option<i64>,
    /// The output already sent, so that only what follows it goes out as a delta.
    sent: String,
    clock: Instant,
    started_ms: i64,
    declined: bool,
    /// How the turn's end closed a step the agent never finished.
    ending: Option<&'static str>,
    done: bool,
}

impl Tool {
    fn new() -> Self {
        Self {
            item: new_id(),
            index: None,
            shape: Shape::Tool,
            kind: "other".into(),
            title: String::new(),
            status: "pending".into(),
            input: Value::Null,
            output: Value::Null,
            content: Vec::new(),
            locations: Vec::new(),
            name: None,
            exit: None,
            sent: String::new(),
            clock: Instant::now(),
            started_ms: now_ms(),
            declined: false,
            ending: None,
            done: false,
        }
    }

    /// `tool_call`, `tool_call_update` and the call inside a permission request all carry the
    /// same fields; one that is absent keeps what was said before.
    fn merge(&mut self, update: &Value) {
        // The kind decides the item's type, which cannot change once the item has been announced.
        if let Some(kind) = update["kind"].as_str().filter(|_| self.index.is_none()) {
            self.kind = kind.to_owned();
        }
        if let Some(title) = update["title"].as_str() {
            self.title = title.to_owned();
        }
        if let Some(status) = update["status"].as_str() {
            self.status = status.to_owned();
        }
        if let Some(input) = update.get("rawInput").filter(|input| !input.is_null()) {
            self.input = input.clone();
        }
        if let Some(output) = update.get("rawOutput").filter(|output| !output.is_null()) {
            self.output = output.clone();
        }
        if let Some(content) = update["content"].as_array() {
            self.content = content.clone();
        }
        if let Some(locations) = update["locations"].as_array() {
            self.locations = locations.clone();
        }
        if let Some(name) = update.pointer("/_meta/claudeCode/toolName").and_then(Value::as_str) {
            self.name = Some(name.to_owned());
        }
        if let Some(code) = exit_code(update) {
            self.exit = Some(code);
        }
    }

    fn finished(&self) -> bool {
        matches!(self.status.as_str(), "completed" | "failed")
    }

    fn touches_files(&self) -> bool {
        matches!(self.kind.as_str(), "edit" | "delete" | "move")
    }

    fn diffs(&self) -> impl Iterator<Item = &Value> {
        self.content.iter().filter(|part| part["type"] == "diff")
    }

    /// Whether it can be told yet what this step is. An agent that streams announces a call
    /// before its arguments (an empty `rawInput` while still pending), and an edit before its
    /// diff: said then, a command would be named "Terminal" and an edit would not be a file change.
    fn ready(&self) -> bool {
        if self.finished() {
            return true;
        }
        if self.touches_files() {
            return self.diffs().next().is_some();
        }
        !(self.status == "pending" && self.input.as_object().is_some_and(|input| input.is_empty()))
    }

    fn shape(&self) -> Shape {
        match self.kind.as_str() {
            "execute" => Shape::Command,
            _ if self.touches_files() && self.diffs().next().is_some() => Shape::Files,
            _ => Shape::Tool,
        }
    }

    fn command(&self) -> String {
        ["command", "cmd"]
            .iter()
            .find_map(|key| match &self.input[*key] {
                Value::String(line) => Some(line.clone()),
                Value::Array(parts) => {
                    Some(parts.iter().filter_map(Value::as_str).collect::<Vec<_>>().join(" "))
                }
                _ => None,
            })
            .filter(|line| !line.trim().is_empty())
            .unwrap_or_else(|| self.title.trim().trim_matches('`').to_owned())
    }

    fn texts(&self) -> Vec<String> {
        self.content
            .iter()
            .filter(|part| part["type"] == "content")
            .map(|part| words(&part["content"]))
            .filter(|text| !text.trim().is_empty())
            .collect()
    }

    /// A command's output so far. Before it runs its content is at most what the agent says the
    /// command is for, which is not output.
    fn command_output(&self) -> String {
        if self.status == "pending" {
            return String::new();
        }
        let purpose = self.input["description"].as_str().map(str::trim);
        let said: Vec<String> =
            self.texts().into_iter().filter(|text| Some(text.trim()) != purpose).collect();
        let text = unfence(&said.join("\n"));
        if text.is_empty() && self.finished() { raw_text(&self.output) } else { text }
    }

    fn result_text(&self) -> String {
        let text = self.texts().join("\n");
        if text.is_empty() && self.finished() { raw_text(&self.output) } else { text }
    }

    fn label(&self) -> String {
        [self.name.as_deref().unwrap_or(""), self.title.trim(), self.kind.as_str(), "tool"]
            .into_iter()
            .find(|text| !text.is_empty())
            .unwrap_or("tool")
            .to_owned()
    }

    /// The files a step is about: those it shows a diff for, else those it points at.
    fn paths(&self) -> Vec<String> {
        let shown = distinct_paths(self.diffs());
        if shown.is_empty() { distinct_paths(self.locations.iter()) } else { shown }
    }

    fn changes(&self) -> Vec<Value> {
        self.diffs()
            .map(|part| {
                let old = part["oldText"].as_str();
                let new = part["newText"].as_str().unwrap_or("");
                let kind = match old {
                    None => json!({"type":"add"}),
                    Some(_) if self.kind == "delete" && new.is_empty() => json!({"type":"delete"}),
                    Some(_) => json!({"type":"update","move_path":null}),
                };
                let diff = clip(&diff::unified(old.unwrap_or(""), new), DIFF_LIMIT).0;
                json!({"path":part["path"].as_str().unwrap_or(""),"kind":kind,"diff":diff})
            })
            .collect()
    }

    /// The item as it stands. `status` is Codex's: `inProgress`, then how it ended.
    fn item(&self, ctx: &Ctx, status: &str) -> Value {
        let ended = status != "inProgress";
        let status = if self.declined && ended && status != "completed" { "declined" } else { status };
        let duration = ended.then(|| self.clock.elapsed().as_millis() as u64);
        let mut item = match self.shape {
            Shape::Command => {
                let (output, cut) = clip(&self.command_output(), OUTPUT_LIMIT);
                let cwd = ["cwd", "workdir"].iter().find_map(|key| self.input[*key].as_str());
                let mut item = json!({
                    "type":"commandExecution","command":self.command(),"cwd":cwd.unwrap_or(ctx.cwd),
                    "processId":null,"commandActions":[],"exitCode":self.exit,"durationMs":duration,
                    "aggregatedOutput":(!output.is_empty()).then_some(output)
                });
                if cut {
                    item["pocketOutputTruncated"] = json!(true);
                }
                item
            }
            Shape::Files => json!({"type":"fileChange","changes":self.changes()}),
            Shape::Tool => {
                let text = clip(&self.result_text(), OUTPUT_LIMIT).0;
                let failed = matches!(status, "failed" | "declined");
                let content = if text.is_empty() { json!([]) } else { json!([{"type":"text","text":text}]) };
                let fits = |value: &Value| {
                    serde_json::to_vec(value).is_ok_and(|bytes| bytes.len() <= ARGUMENTS_LIMIT)
                };
                let unsaid = if status == "declined" { "Not allowed" } else { "The tool reported a failure" };
                json!({
                    "type":"mcpToolCall","server":ctx.agent,"tool":self.label(),"title":self.title,
                    "arguments":Some(&self.input).filter(|input| input.is_object() && fits(input)).cloned().unwrap_or_else(|| json!({})),
                    "result":(ended && !failed).then(|| json!({
                        "content":content,
                        "structuredContent":Some(&self.output).filter(|output| output.is_object() && fits(output))
                    })),
                    "error":failed.then(|| json!({"message":if text.is_empty() { unsaid } else { text.as_str() }})),
                    "durationMs":duration
                })
            }
        };
        item["id"] = json!(self.item);
        item["status"] = json!(status);
        item["startedAtMs"] = json!(self.started_ms);
        item
    }
}

/// The turn in progress: its items so far, in the order they began, each as `thread/read` gives it.
pub(crate) struct Running {
    pub id: String,
    pub started_at: i64,
    pub clock: Instant,
    pub items: Vec<Value>,
    /// The reader asked for the turn to stop; however the agent then ends it, it was interrupted.
    pub cancelled: bool,
    /// Its prompt was led by what was said before the agent's session began.
    pub carried: bool,
    /// The turn compacts the conversation: the item that says so, open until the turn ends.
    compaction: Option<usize>,
    /// The reply being written and the agent's own id for it, when it gives one.
    message: Option<(usize, Option<String>)>,
    reasoning: Option<usize>,
    tools: HashMap<String, Tool>,
    order: Vec<String>,
    plan: Value,
}

impl Running {
    pub fn new(started_at: i64) -> Self {
        Self {
            id: new_id(),
            started_at,
            clock: Instant::now(),
            items: Vec::new(),
            cancelled: false,
            carried: false,
            compaction: None,
            message: None,
            reasoning: None,
            tools: HashMap::new(),
            order: Vec::new(),
            plan: Value::Null,
        }
    }

    pub fn turn(&self) -> Value {
        json!({"id":self.id,"items":self.items,"status":"inProgress","error":null,
            "startedAt":self.started_at,"completedAt":null,"durationMs":null})
    }

    /// Makes this the turn in which the agent compacts the conversation: its first item says so.
    pub fn compact(&mut self) {
        self.items.push(json!({"type":"contextCompaction","id":new_id(),"startedAtMs":now_ms()}));
        self.compaction = Some(self.items.len() - 1);
    }

    pub fn compacts(&self) -> bool {
        self.compaction.is_some()
    }

    fn begin(&mut self, ctx: &Ctx, mut item: Value, announced: Value) -> usize {
        item["startedAtMs"] = json!(now_ms());
        let mut announced = if announced.is_null() { item.clone() } else { announced };
        announced["startedAtMs"] = item["startedAtMs"].clone();
        ctx.started(&self.id, &announced);
        self.items.push(item);
        self.items.len() - 1
    }

    fn complete(&mut self, ctx: &mut Ctx, index: usize) {
        self.items[index]["completedAtMs"] = json!(now_ms());
        ctx.completed(&self.id, &self.items[index]);
    }

    /// `phase` is Codex's: a reply a tool call follows is commentary, the one the turn ends on
    /// is the answer, and one that only a thought follows is left for the reader's app to judge.
    fn close_message(&mut self, ctx: &mut Ctx, phase: Option<&str>) {
        if let Some((index, _)) = self.message.take() {
            self.items[index]["phase"] = json!(phase);
            self.complete(ctx, index);
        }
    }

    fn close_reasoning(&mut self, ctx: &mut Ctx) {
        if let Some(index) = self.reasoning.take() {
            self.complete(ctx, index);
        }
    }

    pub fn message_chunk(&mut self, ctx: &mut Ctx, update: &Value) {
        let text = words(&update["content"]);
        if text.is_empty() {
            return;
        }
        let said = update["messageId"].as_str();
        self.close_reasoning(ctx);
        if let Some((_, Some(open))) = &self.message
            && said.is_some_and(|said| said != open)
        {
            self.close_message(ctx, None);
        }
        let index = match &self.message {
            Some((index, _)) => *index,
            None => {
                let item = json!({"type":"agentMessage","id":new_id(),"text":"","phase":null});
                let index = self.begin(ctx, item, Value::Null);
                self.message = Some((index, said.map(str::to_owned)));
                index
            }
        };
        if let Value::String(whole) = &mut self.items[index]["text"] {
            whole.push_str(&text);
        }
        ctx.emit(
            "item/agentMessage/delta",
            json!({"turnId":self.id,"itemId":self.items[index]["id"],"delta":text}),
        );
    }

    pub fn thought_chunk(&mut self, ctx: &mut Ctx, update: &Value) {
        let text = words(&update["content"]);
        if text.is_empty() {
            return;
        }
        self.close_message(ctx, None);
        let index = match self.reasoning {
            Some(index) => index,
            None => {
                let id = new_id();
                let index = self.begin(
                    ctx,
                    json!({"type":"reasoning","id":id,"summary":[""],"content":[]}),
                    json!({"type":"reasoning","id":id,"summary":[],"content":[]}),
                );
                self.reasoning = Some(index);
                ctx.emit(
                    "item/reasoning/summaryPartAdded",
                    json!({"turnId":self.id,"itemId":id,"summaryIndex":0}),
                );
                index
            }
        };
        if let Value::String(whole) = &mut self.items[index]["summary"][0] {
            whole.push_str(&text);
        }
        ctx.emit(
            "item/reasoning/summaryTextDelta",
            json!({"turnId":self.id,"itemId":self.items[index]["id"],"summaryIndex":0,"delta":text}),
        );
    }

    pub fn plan(&mut self, ctx: &Ctx, update: &Value) {
        let steps: Vec<Value> = update["entries"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|entry| {
                let status = match entry["status"].as_str() {
                    Some("in_progress") => "inProgress",
                    Some("completed") => "completed",
                    _ => "pending",
                };
                Some(json!({"step":entry["content"].as_str()?,"status":status}))
            })
            .collect();
        let plan = Value::Array(steps);
        if plan != self.plan {
            ctx.emit("turn/plan/updated", json!({"turnId":self.id,"explanation":null,"plan":plan}));
            self.plan = plan;
        }
    }

    /// A call not seen before ends whatever was being written: the reply before it was commentary.
    fn adopt(&mut self, ctx: &mut Ctx, call: &str) {
        if !self.tools.contains_key(call) {
            self.close_reasoning(ctx);
            self.close_message(ctx, Some("commentary"));
            self.tools.insert(call.to_owned(), Tool::new());
            self.order.push(call.to_owned());
        }
    }

    pub fn tool(&mut self, ctx: &mut Ctx, update: &Value) {
        let Some(call) = update["toolCallId"].as_str() else { return };
        self.adopt(ctx, call);
        if let Some(tool) = self.tools.get_mut(call).filter(|tool| !tool.done) {
            tool.merge(update);
            self.show(ctx, call, false);
        }
    }

    /// Announces the step once it can be told what it is (or at once when `force`d), then keeps
    /// its item current until it ends.
    fn show(&mut self, ctx: &mut Ctx, call: &str, force: bool) {
        let Some(tool) = self.tools.get_mut(call) else { return };
        if tool.done || !(tool.index.is_some() || force || tool.ready()) {
            return;
        }
        let index = match tool.index {
            Some(index) => index,
            None => {
                tool.shape = tool.shape();
                let item = tool.item(ctx, "inProgress");
                tool.sent = item["aggregatedOutput"].as_str().unwrap_or("").to_owned();
                ctx.started(&self.id, &item);
                self.items.push(item);
                *tool.index.insert(self.items.len() - 1)
            }
        };
        let status = tool.ending.unwrap_or(match tool.status.as_str() {
            "completed" => "completed",
            "failed" => "failed",
            _ => "inProgress",
        });
        let mut item = tool.item(ctx, status);
        if status == "inProgress" {
            let more = item["aggregatedOutput"]
                .as_str()
                .and_then(|output| output.strip_prefix(tool.sent.as_str()))
                .filter(|more| !more.is_empty());
            if let Some(more) = more {
                ctx.emit(
                    "item/commandExecution/outputDelta",
                    json!({"turnId":self.id,"itemId":tool.item,"delta":more}),
                );
                tool.sent.push_str(more);
            }
        } else {
            tool.done = true;
            item["completedAtMs"] = json!(now_ms());
            ctx.completed(&self.id, &item);
        }
        self.items[index] = item;
    }

    /// The approval Codex would ask for this step: its method, its parameters (without the
    /// thread) and the call it is about. The step is announced first, so the question has an item.
    pub fn permission(&mut self, ctx: &mut Ctx, request: &Value) -> Option<(&'static str, Value, String)> {
        let call = request["toolCall"]["toolCallId"].as_str()?.to_owned();
        self.adopt(ctx, &call);
        let tool = self.tools.get_mut(&call).filter(|tool| !tool.done)?;
        tool.merge(&request["toolCall"]);
        self.show(ctx, &call, true);
        let tool = self.tools.get(&call)?;
        let offered = |kind: &str| {
            request["options"].as_array().is_some_and(|options| options.iter().any(|o| o["kind"] == kind))
        };
        let decisions: Vec<&str> = [
            ("accept", offered("allow_once")),
            ("acceptForSession", offered("allow_always")),
            ("decline", offered("reject_once") || offered("reject_always")),
            ("cancel", true),
        ]
        .into_iter()
        .filter_map(|(decision, offered)| offered.then_some(decision))
        .collect();
        let mut params = json!({"turnId":self.id,"itemId":tool.item,"reason":null,"availableDecisions":decisions});
        let method = if tool.touches_files() {
            let changes: Vec<Value> = tool.paths().iter().map(|path| json!({"path":path})).collect();
            params["changes"] = json!(changes);
            params["grantRoot"] = Value::Null;
            "item/fileChange/requestApproval"
        } else {
            // A command is asked for as itself; any other tool by its title, which says what it
            // is about to do, with the tool's own name as the reason where that says more.
            let title = Some(tool.title.trim()).filter(|title| !title.is_empty());
            let command = match (tool.shape == Shape::Command, title) {
                (false, Some(title)) => title.to_owned(),
                (false, None) => tool.label(),
                (true, _) => tool.command(),
            };
            params["reason"] = match tool.name.as_deref().filter(|name| tool.shape == Shape::Tool && *name != command) {
                Some(name) => json!(name),
                None => tool.input["description"].clone(),
            };
            params["command"] = json!(command);
            params["cwd"] = json!(["cwd", "workdir"].iter().find_map(|key| tool.input[*key].as_str()).unwrap_or(ctx.cwd));
            "item/commandExecution/requestApproval"
        };
        Some((method, params, call))
    }

    pub fn decline(&mut self, call: &str) {
        if let Some(tool) = self.tools.get_mut(call) {
            tool.declined = true;
        }
    }

    /// Ends everything still open, because the turn ended as `status`.
    pub fn close(&mut self, ctx: &mut Ctx, status: &str) {
        if let Some(index) = self.compaction.take() {
            self.complete(ctx, index);
        }
        self.close_reasoning(ctx);
        self.close_message(ctx, (status == "completed").then_some("final_answer"));
        for call in self.order.clone() {
            if let Some(tool) = self.tools.get_mut(&call).filter(|tool| !tool.done) {
                tool.ending = Some(match status {
                    "completed" => "completed",
                    "interrupted" => "interrupted",
                    _ => "failed",
                });
                self.show(ctx, &call, true);
            }
        }
    }
}
