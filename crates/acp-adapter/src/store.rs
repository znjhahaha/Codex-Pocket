//! What the adapter keeps in its home. `threads/<id>.jsonl` is one conversation: a journal that
//! is only ever appended to, whose records are its header (`meta`, the last one counts), the
//! start of a turn, an item as it finished, and the end of a turn. `index.json` is a cache of
//! the headers and nothing more: an entry is believed only while its journal still has the
//! length the entry was written for, so a missing, stale or damaged index costs a re-read and
//! never a conversation. `catalog.json` is the last list of models an agent reported.
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, HashSet},
    fs,
    io::{BufRead, BufReader, Read, Seek, SeekFrom, Write},
    path::{Path, PathBuf},
};

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Meta {
    pub id: String,
    pub cwd: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub name: Option<String>,
    /// The name was given by the reader; a title the agent proposes later does not replace it.
    pub named: bool,
    pub preview: String,
    pub archived: bool,
    pub session_id: Option<String>,
    pub model: Option<String>,
    pub effort: Option<String>,
    /// The agent's mode the thread was last in (how far it acts without asking, or that it
    /// only plans): what a new session for it is put back in.
    pub mode: Option<String>,
    pub usage: Option<Usage>,
    /// The conversation this one was forked from, and whether it is a side conversation of it.
    pub forked_from: Option<String>,
    pub side: bool,
    /// The agent's session knows nothing of the conversation so far (a fork, a session the
    /// agent lost, a compaction done here): the next prompt is led by what was said.
    pub carry: bool,
    /// Brought in from a session the agent kept of a conversation begun elsewhere (`thread/import`).
    pub imported: bool,
}

/// A message waiting for the running turn to end. One that steers goes first, and goes
/// however the turn ended.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Queued {
    pub id: String,
    pub input: Value,
    pub client_id: Option<String>,
    pub created_at: i64,
    pub steer: bool,
}

impl Queued {
    /// As `thread/queue/list` gives it.
    pub fn row(&self) -> Value {
        json!({"id":self.id,"input":self.input,"clientUserMessageId":self.client_id,"createdAt":self.created_at})
    }
}

/// What an agent says of a session's tokens: the context in use and its limit (`usage_update`),
/// and what each finished prompt reported having spent, added up.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Usage {
    pub used: u64,
    pub size: u64,
    pub input: u64,
    pub cached: u64,
    pub output: u64,
    pub reasoning: u64,
}

impl Usage {
    /// Codex's `ThreadTokenUsage`: `last` is the context now, `total` never less than it.
    pub fn token_usage(&self) -> Value {
        let input = self.input.max(self.used);
        json!({
            "total":{"inputTokens":input,"cachedInputTokens":self.cached,"outputTokens":self.output,
                "reasoningOutputTokens":self.reasoning,"totalTokens":input + self.output},
            "last":{"inputTokens":self.used,"cachedInputTokens":0,"outputTokens":0,
                "reasoningOutputTokens":0,"totalTokens":self.used},
            "modelContextWindow":(self.size > 0).then_some(self.size)
        })
    }
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Choice {
    pub id: String,
    pub name: String,
    pub description: String,
}

/// The models, reasoning efforts and modes an agent last offered, kept so that they can be
/// listed before any session exists.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Catalog {
    pub known: bool,
    pub models: Vec<Choice>,
    pub default_model: Option<String>,
    pub efforts: Vec<Choice>,
    pub default_effort: Option<String>,
    pub modes: Vec<Choice>,
    pub default_mode: Option<String>,
    pub image: bool,
    pub agent_name: Option<String>,
    pub agent_version: Option<String>,
    /// The commands a session of the agent last listed: what a thread with no session yet is shown.
    pub commands: Vec<Value>,
}

impl Catalog {
    pub fn load(home: &Path) -> Self {
        fs::read(home.join("catalog.json"))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default()
    }
    pub fn save(&self, home: &Path) {
        if let Ok(bytes) = serde_json::to_vec(self) {
            let _ = write_atomic(&home.join("catalog.json"), &bytes);
        }
    }
}

/// The whole file or the old one: written beside it, synced, then renamed over it.
pub fn write_atomic(path: &Path, bytes: &[u8]) -> Result<()> {
    let temporary = path.with_extension(format!("tmp-{}", std::process::id()));
    {
        let mut file = fs::File::create(&temporary)?;
        file.write_all(bytes)?;
        file.sync_all()?;
    }
    fs::rename(&temporary, path)?;
    Ok(())
}

pub fn now() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs() as i64)
}

/// The head and the tail of a text too long to carry whole, and whether anything was left out.
pub fn clip(text: &str, limit: usize) -> (String, bool) {
    if text.len() <= limit {
        return (text.to_owned(), false);
    }
    let head = (0..=limit / 2).rev().find(|i| text.is_char_boundary(*i)).unwrap_or(0);
    let tail = (text.len() - limit / 2..=text.len()).find(|i| text.is_char_boundary(*i)).unwrap_or(text.len());
    (format!("{}\n… {} bytes omitted …\n{}", &text[..head], tail - head, &text[tail..]), true)
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct Index {
    version: u32,
    threads: BTreeMap<String, IndexEntry>,
}

#[derive(Default, Serialize, Deserialize)]
#[serde(default)]
struct IndexEntry {
    size: u64,
    meta: Meta,
}

pub struct Store {
    home: PathBuf,
    root: PathBuf,
    pub metas: BTreeMap<String, Meta>,
    /// What waits in each conversation, in the order it will be sent: `queue.json`.
    pub queues: BTreeMap<String, Vec<Queued>>,
    /// Journals whose last record has been seen to be whole since this process started.
    whole: HashSet<String>,
}

impl Store {
    pub fn open(home: &Path) -> Result<Self> {
        let root = home.join("threads");
        fs::create_dir_all(&root)?;
        let cached = fs::read(home.join("index.json"))
            .ok()
            .and_then(|bytes| serde_json::from_slice::<Index>(&bytes).ok())
            .filter(|index| index.version == 1)
            .map(|index| index.threads)
            .unwrap_or_default();
        let mut metas = BTreeMap::new();
        for entry in fs::read_dir(&root)?.flatten() {
            let path = entry.path();
            let Some(id) = path
                .file_stem()
                .and_then(|stem| stem.to_str())
                .filter(|_| path.extension().is_some_and(|ext| ext == "jsonl"))
                .filter(|stem| uuid::Uuid::parse_str(stem).is_ok_and(|id| id.to_string() == *stem))
            else {
                continue;
            };
            let size = entry.metadata().map_or(0, |file| file.len());
            let meta = match cached.get(id) {
                Some(entry) if entry.size == size && entry.meta.id == id => Some(entry.meta.clone()),
                _ => replay(&path).0.filter(|meta| meta.id == id),
            };
            if let Some(meta) = meta {
                metas.insert(id.to_owned(), meta);
            }
        }
        let mut queues: BTreeMap<String, Vec<Queued>> = fs::read(home.join("queue.json"))
            .ok()
            .and_then(|bytes| serde_json::from_slice(&bytes).ok())
            .unwrap_or_default();
        queues.retain(|thread, waiting| metas.contains_key(thread) && !waiting.is_empty());
        Ok(Self { home: home.to_path_buf(), root, metas, queues, whole: HashSet::new() })
    }

    pub fn save_queues(&self) {
        if let Ok(bytes) = serde_json::to_vec(&self.queues) {
            let _ = write_atomic(&self.home.join("queue.json"), &bytes);
        }
    }

    /// A new conversation that begins as `source` stood before the turn `before` (as it stands
    /// now, where none is named): the same turns under a header of its own.
    pub fn fork(&mut self, source: &str, meta: Meta, before: Option<&str>) -> Result<()> {
        let mut records = Vec::new();
        for mut turn in self.turns(source) {
            if before.is_some_and(|before| turn["id"] == before) {
                break;
            }
            let (id, items) = (turn["id"].clone(), turn["items"].take());
            records.push(json!({"k":"turn","turn":{"id":id,"status":"inProgress","error":null,
                "startedAt":turn["startedAt"],"completedAt":null,"durationMs":null}}));
            for item in items.as_array().into_iter().flatten() {
                records.push(json!({"k":"item","turnId":id,"item":item}));
            }
            records.push(json!({"k":"end","turnId":id,"status":turn["status"],"error":turn["error"],
                "completedAt":turn["completedAt"],"durationMs":turn["durationMs"]}));
        }
        let id = meta.id.clone();
        self.put(meta)?;
        self.append(&id, &records)
    }

    fn path(&self, id: &str) -> PathBuf {
        self.root.join(format!("{id}.jsonl"))
    }

    /// Adds records to a conversation's journal in one write. A record cut short by an earlier
    /// crash is closed off first, so that it cannot swallow the first of these.
    pub fn append(&mut self, id: &str, records: &[Value]) -> Result<()> {
        let path = self.path(id);
        let mut bytes = Vec::new();
        if self.whole.insert(id.to_owned())
            && let Ok(mut file) = fs::File::open(&path)
            && file.seek(SeekFrom::End(-1)).is_ok()
        {
            let mut last = [0u8; 1];
            if file.read_exact(&mut last).is_ok() && last[0] != b'\n' {
                bytes.push(b'\n');
            }
        }
        for record in records {
            serde_json::to_writer(&mut bytes, record)?;
            bytes.push(b'\n');
        }
        fs::OpenOptions::new().create(true).append(true).open(&path)?.write_all(&bytes)?;
        Ok(())
    }

    /// Records the header as it now is, in the journal and in memory.
    pub fn put(&mut self, meta: Meta) -> Result<()> {
        self.append(&meta.id.clone(), &[json!({"k":"meta","meta":meta})])?;
        self.metas.insert(meta.id.clone(), meta);
        Ok(())
    }

    /// The turns on disk, in the shape `thread/read` gives them. One with no end was running
    /// when its process died: nothing is running it now.
    pub fn turns(&self, id: &str) -> Vec<Value> {
        replay(&self.path(id)).1
    }

    pub fn save_index(&self) {
        let threads = self
            .metas
            .iter()
            .map(|(id, meta)| {
                let size = fs::metadata(self.path(id)).map_or(0, |file| file.len());
                (id.clone(), IndexEntry { size, meta: meta.clone() })
            })
            .collect();
        if let Ok(bytes) = serde_json::to_vec(&Index { version: 1, threads }) {
            let _ = write_atomic(&self.home.join("index.json"), &bytes);
        }
    }
}

fn replay(path: &Path) -> (Option<Meta>, Vec<Value>) {
    let Ok(file) = fs::File::open(path) else {
        return (None, Vec::new());
    };
    let (mut meta, mut turns) = (None, Vec::<Value>::new());
    for line in BufReader::new(file).split(b'\n').map_while(Result::ok) {
        let Ok(mut record) = serde_json::from_slice::<Value>(&line) else { continue };
        let kind = record["k"].as_str().unwrap_or("").to_owned();
        if kind == "meta" {
            if let Ok(found) = serde_json::from_value::<Meta>(record["meta"].take()) {
                meta = Some(found);
            }
            continue;
        }
        if kind == "turn" {
            let mut turn = record["turn"].take();
            if turn["id"].is_string() {
                turn["items"] = json!([]);
                turns.push(turn);
            }
            continue;
        }
        let Some(turn) = turns.iter_mut().rev().find(|turn| turn["id"] == record["turnId"]) else {
            continue;
        };
        match kind.as_str() {
            "item" => {
                let item = record["item"].take();
                let Some(items) = turn["items"].as_array_mut() else { continue };
                match items.iter_mut().find(|known| known["id"] == item["id"]) {
                    Some(known) => *known = item,
                    None => items.push(item),
                }
            }
            "end" => {
                for key in ["status", "error", "completedAt", "durationMs"] {
                    turn[key] = record[key].take();
                }
            }
            _ => {}
        }
    }
    for turn in &mut turns {
        if turn["status"] != "completed" && turn["status"] != "failed" {
            turn["status"] = json!("interrupted");
        }
    }
    (meta, turns)
}

/// Makes `turns` fit in one frame: first the long outputs of the oldest turns are cut down,
/// then the oldest turns go. The newest turn always stays.
pub fn fit(turns: &mut Vec<Value>, budget: usize) {
    let size = |turn: &Value| serde_json::to_vec(turn).map_or(0, |bytes| bytes.len() + 1);
    let mut sizes: Vec<usize> = turns.iter().map(size).collect();
    let mut total: usize = sizes.iter().sum();
    for index in 0..turns.len() {
        if total <= budget {
            return;
        }
        for item in turns[index]["items"].as_array_mut().into_iter().flatten() {
            shorten(item);
        }
        total -= sizes[index];
        sizes[index] = size(&turns[index]);
        total += sizes[index];
    }
    let mut dropped = 0;
    while total > budget && dropped + 1 < turns.len() {
        total -= sizes[dropped];
        dropped += 1;
    }
    turns.drain(..dropped);
}

fn shorten(item: &mut Value) {
    const KEPT: usize = 2048;
    let cut = |text: &mut Value| -> bool {
        let Some((short, true)) = text.as_str().map(|text| clip(text, KEPT)) else { return false };
        *text = json!(short);
        true
    };
    match item["type"].as_str() {
        Some("commandExecution") => {
            if item.get_mut("aggregatedOutput").is_some_and(cut) {
                item["pocketOutputTruncated"] = json!(true);
            }
        }
        Some("mcpToolCall") => {
            let parts = item.pointer_mut("/result/content").and_then(Value::as_array_mut);
            for part in parts.into_iter().flatten() {
                part.get_mut("text").map(cut);
            }
            item.pointer_mut("/error/message").map(cut);
        }
        Some("fileChange") => {
            for change in item.get_mut("changes").and_then(Value::as_array_mut).into_iter().flatten() {
                change.get_mut("diff").map(cut);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn meta(id: &str) -> Meta {
        Meta { id: id.into(), cwd: "C:/work".into(), created_at: 1, updated_at: 2, ..Meta::default() }
    }

    #[test]
    fn a_record_cut_short_and_a_damaged_index_cost_nothing_but_a_reread() {
        let home = tempfile::tempdir().unwrap();
        let id = uuid::Uuid::new_v4().to_string();
        let mut store = Store::open(home.path()).unwrap();
        store.put(meta(&id)).unwrap();
        store
            .append(&id, &[
                json!({"k":"turn","turn":{"id":"t1","status":"inProgress","error":null}}),
                json!({"k":"item","turnId":"t1","item":{"id":"i1","type":"agentMessage","text":"first"}}),
            ])
            .unwrap();
        store.save_index();
        let journal = home.path().join("threads").join(format!("{id}.jsonl"));
        // The process dies in the middle of a record, and the index is left half written.
        fs::OpenOptions::new().append(true).open(&journal).unwrap().write_all(b"{\"k\":\"item\",\"turnId\":\"t1\",\"it").unwrap();
        fs::write(home.path().join("index.json"), b"{\"version\":1,\"threads\":{\"").unwrap();

        let mut store = Store::open(home.path()).unwrap();
        assert_eq!(store.metas[&id], meta(&id));
        let turns = store.turns(&id);
        assert_eq!(turns.len(), 1);
        assert_eq!(turns[0]["status"], "interrupted");
        assert_eq!(turns[0]["items"], json!([{"id":"i1","type":"agentMessage","text":"first"}]));

        store.append(&id, &[json!({"k":"item","turnId":"t1","item":{"id":"i2","type":"agentMessage","text":"second"}})]).unwrap();
        store.append(&id, &[json!({"k":"end","turnId":"t1","status":"completed","error":null,"completedAt":9,"durationMs":5})]).unwrap();
        let turns = store.turns(&id);
        assert_eq!(turns[0]["items"].as_array().unwrap().len(), 2, "the record after the torn one was kept");
        assert_eq!(turns[0]["status"], "completed");
        assert_eq!(turns[0]["durationMs"], 5);
    }

    #[test]
    fn a_fork_begins_as_its_source_stood_and_what_waits_is_kept_across_a_restart() {
        let home = tempfile::tempdir().unwrap();
        let (source, fork, other) = (uuid::Uuid::new_v4().to_string(), uuid::Uuid::new_v4().to_string(), uuid::Uuid::new_v4().to_string());
        let mut store = Store::open(home.path()).unwrap();
        store.put(meta(&source)).unwrap();
        for turn in ["t1", "t2", "t3"] {
            store
                .append(&source, &[
                    json!({"k":"turn","turn":{"id":turn,"status":"inProgress","error":null,"startedAt":5}}),
                    json!({"k":"item","turnId":turn,"item":{"id":format!("{turn}-said"),"type":"agentMessage","text":turn}}),
                    json!({"k":"end","turnId":turn,"status":"completed","error":null,"completedAt":9,"durationMs":5}),
                ])
                .unwrap();
        }
        store.fork(&source, Meta { forked_from: Some(source.clone()), carry: true, ..meta(&fork) }, Some("t3")).unwrap();
        store.fork(&source, meta(&other), None).unwrap();
        assert_eq!(store.turns(&fork), store.turns(&source)[..2], "the turns before the one named, as they were");
        assert_eq!(store.turns(&other), store.turns(&source));
        store.queues.insert(fork.clone(), vec![Queued { id: "q1".into(), input: json!([{"type":"text","text":"next"}]), ..Queued::default() }]);
        store.queues.insert("gone".into(), vec![Queued::default()]);
        store.save_queues();

        let store = Store::open(home.path()).unwrap();
        assert!(store.metas[&fork].carry && store.metas[&fork].forked_from.as_deref() == Some(source.as_str()));
        assert_eq!(store.queues.keys().collect::<Vec<_>>(), [&fork], "what waits for no conversation is dropped");
        assert_eq!(store.queues[&fork][0].row(), json!({"id":"q1","input":[{"type":"text","text":"next"}],"clientUserMessageId":null,"createdAt":0}));
    }

    #[test]
    fn the_index_is_believed_only_for_a_journal_of_the_length_it_recorded() {
        let home = tempfile::tempdir().unwrap();
        let id = uuid::Uuid::new_v4().to_string();
        let mut store = Store::open(home.path()).unwrap();
        store.put(meta(&id)).unwrap();
        store.save_index();
        store.put(Meta { name: Some("renamed".into()), ..meta(&id) }).unwrap();
        // No index was written after the rename: the stale entry must lose to the journal.
        assert_eq!(Store::open(home.path()).unwrap().metas[&id].name.as_deref(), Some("renamed"));
        fs::write(home.path().join("threads").join("notes.jsonl"), b"{}\n").unwrap();
        assert_eq!(Store::open(home.path()).unwrap().metas.len(), 1);
    }

    #[test]
    fn a_long_history_is_cut_from_its_oldest_end_to_fit_a_frame() {
        let turn = |n: usize| json!({"id":format!("t{n}"),"status":"completed","items":[
            {"id":format!("c{n}"),"type":"commandExecution","command":"build","aggregatedOutput":"x".repeat(40_000)},
            {"id":format!("m{n}"),"type":"agentMessage","text":"y".repeat(30_000)}]});
        let mut turns: Vec<Value> = (0..10).map(turn).collect();
        fit(&mut turns, 420_000);
        assert_eq!(turns.len(), 10);
        assert_eq!(turns[0]["items"][0]["pocketOutputTruncated"], true);
        assert!(turns[0]["items"][0]["aggregatedOutput"].as_str().unwrap().len() < 2200);
        assert_eq!(turns[9]["items"][0]["aggregatedOutput"].as_str().unwrap().len(), 40_000);
        fit(&mut turns, 100_000);
        assert!(turns.len() < 10 && turns.last().unwrap()["id"] == "t9");
        assert!(serde_json::to_vec(&turns).unwrap().len() <= 100_000);
        fit(&mut turns, 10);
        assert_eq!(turns.len(), 1);
    }

    #[test]
    fn clipping_keeps_both_ends_and_whole_characters() {
        let text = "é".repeat(5000);
        let (short, cut) = clip(&text, 1000);
        assert!(cut && short.starts_with('é') && short.ends_with('é') && short.len() < 1100);
        assert_eq!(clip("short", 1000), ("short".to_owned(), false));
    }
}
