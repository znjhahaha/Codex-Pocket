//! What was said in persisted conversations, found without a native runtime.
//! Read-only like the rest of the catalog: a conversation that cannot be read
//! is passed over, and a request stops where its time runs out.
use super::*;
use crate::error::{Code, classify};
use std::{
    collections::HashSet,
    fs::File,
    io::{BufRead, BufReader, Read, Seek, SeekFrom},
    sync::atomic::{AtomicBool, Ordering},
    time::Instant,
};

/// How long one request reads before it answers with what it has.
pub(crate) const BUDGET: Duration = Duration::from_millis(2500);
/// Message text of one conversation read by one request; the rest waits for the next.
pub(crate) const THREAD_BYTES: u64 = 16 * 1024 * 1024;
/// A stored message larger than this is not read.
const ITEM_BYTES: u64 = 1024 * 1024;
const HITS: usize = 3;
const SNIPPET: usize = 120;
const LEAD: usize = 36;
const PAGE: usize = 64;

pub(crate) struct Bounds<'a> {
    pub deadline: Instant,
    pub thread_bytes: u64,
    /// Set when a newer search of the same device has taken this one's place.
    pub stop: &'a AtomicBool,
}
impl Bounds<'_> {
    fn spent(&self) -> bool {
        self.stop.load(Ordering::Relaxed) || Instant::now() >= self.deadline
    }
}

/// The query as it is matched: trimmed, 2 to 200 characters, ASCII letters folded.
pub(crate) fn needle(p: &Value) -> Option<String> {
    let query = p["query"].as_str()?.trim();
    (2..=200)
        .contains(&query.chars().count())
        .then(|| query.to_ascii_lowercase())
}

struct History {
    db: Connection,
    typed: bool,
    timed: bool,
    /// Rows of this table can be opened one by one, and read in part.
    peek: bool,
}
impl History {
    fn open(home: &Path) -> Option<Self> {
        if !home.join("thread_history_1.sqlite").is_file() {
            return None;
        }
        let db = open(home, "thread_history_1.sqlite").ok()?;
        let cols = columns(
            &db,
            "thread_items",
            &["thread_id", "turn_id", "item_id", "rollout_ordinal", "item_json"],
        )
        .ok()?;
        let peek = db
            .query_row("SELECT rowid FROM thread_items WHERE typeof(item_json) IN ('text','blob') LIMIT 1", [], |r| r.get::<_, i64>(0))
            .is_ok_and(|row| db.blob_open(rusqlite::DatabaseName::Main, "thread_items", "item_json", row, true).is_ok());
        Some(Self {
            typed: cols.contains("item_type"),
            timed: cols.contains("created_at_ms"),
            peek,
            db,
        })
    }
    fn holds(&self, segments: &[lineage::Segment]) -> Result<bool> {
        let mut stmt = self
            .db
            .prepare_cached("SELECT 1 FROM thread_items WHERE thread_id=?1 LIMIT 1")?;
        for segment in segments {
            if stmt.exists([&segment.id])? {
                return Ok(true);
            }
        }
        Ok(false)
    }
}

#[derive(Default)]
struct Found {
    hits: Vec<Value>,
    count: usize,
    /// Where this conversation is taken up again: below this rollout ordinal, or before this byte of its rollout.
    resume: Option<i64>,
}
impl Found {
    fn add(&mut self, role: &str, text: &str, needle: &str, turn: Option<&str>, item: Option<&str>, at: Option<i64>) {
        let Some(found) = text.to_ascii_lowercase().find(needle) else {
            return;
        };
        self.count += 1;
        if self.hits.len() == HITS {
            return;
        }
        let (snippet, start, end) = snippet(text, found, needle.len());
        let mut hit = json!({"role":role,"snippet":snippet,"start":start,"end":end});
        if let Some(turn) = turn.filter(|id| !id.is_empty()) {
            hit["turnId"] = json!(turn);
        }
        if let Some(item) = item.filter(|id| !id.is_empty()) {
            hit["itemId"] = json!(item);
        }
        if let Some(at) = at.filter(|at| *at > 0) {
            hit["at"] = json!(at);
        }
        self.hits.push(hit);
    }
}

/// One line of plain text around the match. `start` and `end` count the snippet's characters.
fn snippet(text: &str, at: usize, len: usize) -> (String, usize, usize) {
    let from = text[..at]
        .char_indices()
        .rev()
        .take(LEAD)
        .last()
        .map_or(at, |(index, _)| index);
    let mut out = String::new();
    let (mut count, mut start, mut end) = (0, 0, 0);
    if from > 0 {
        out.push('…');
        count = 1;
    }
    let mut spaced = true;
    let mut until = text.len();
    for (index, c) in text[from..].char_indices() {
        let index = from + index;
        if index == at {
            start = count;
        }
        if index == at + len {
            end = count;
        }
        if index >= at + len && count >= SNIPPET {
            until = index;
            break;
        }
        // A match keeps every character it has; around it runs of white space are one space.
        let inside = index >= at && index < at + len;
        let blank = c.is_whitespace() || c.is_control();
        if blank && spaced && !inside {
            continue;
        }
        out.push(if blank { ' ' } else { c });
        spaced = blank;
        count += 1;
    }
    if end == 0 {
        end = count;
    }
    if until < text.len() {
        let kept = out.trim_end().chars().count();
        out.truncate(out.trim_end().len());
        out.push('…');
        end = end.min(kept);
    }
    (out, start, end)
}

fn environment(text: &str) -> bool {
    let text = text.trim();
    text.starts_with("<environment_context>") && text.ends_with("</environment_context>")
}

/// A stored item's role and words, read the way a phone shows them.
fn message(item: &Value) -> Option<(&'static str, String)> {
    match item["type"].as_str()? {
        "agentMessage" => Some(("assistant", item["text"].as_str()?.to_owned())),
        "userMessage" => {
            let text = item["content"]
                .as_array()?
                .iter()
                .filter(|part| part["type"] == "text")
                .filter_map(|part| part["text"].as_str())
                .collect::<Vec<_>>()
                .join("\n");
            (!environment(&text)).then_some(("user", text))
        }
        _ => None,
    }
}

/// How a stored item begins: Codex writes its type first, so a row's first bytes say whether it is a message.
const TAG: &[u8] = b"{\"type\":\"";
const USER: &[u8] = b"{\"type\":\"userMessage\"";
const AGENT: &[u8] = b"{\"type\":\"agentMessage\"";

struct Reading<'a> {
    needle: &'a str,
    found: Found,
    seen: HashSet<String>,
    read: u64,
}
impl<'a> Reading<'a> {
    fn new(needle: &'a str) -> Self {
        Self { needle, found: Found::default(), seen: HashSet::new(), read: 0 }
    }
    fn item(&mut self, raw: &[u8], turn: &str, id: String, at: Option<i64>) {
        self.read += raw.len() as u64;
        let Ok(item) = serde_json::from_slice::<Value>(raw) else {
            return;
        };
        let Some((role, text)) = message(&item) else {
            return;
        };
        // A turn taken up again after a revert is in both rollouts; the newer one was read first.
        if self.seen.insert(id.clone()) {
            self.found.add(role, &text, self.needle, Some(turn), item["id"].as_str().or(Some(id.as_str())), at);
        }
    }
}

fn projected(history: &History, segments: &[lineage::Segment], needle: &str, before: i64, bounds: &Bounds) -> Result<Found> {
    if history.peek {
        peeked(history, segments, needle, before, bounds)
    } else {
        typed(history, segments, needle, before, bounds)
    }
}

/// Rows are told apart by their first bytes and only a message is read whole: a row of tool output, most of a
/// history database, then costs the page it begins on and none of the pages its output runs over.
fn peeked(history: &History, segments: &[lineage::Segment], needle: &str, before: i64, bounds: &Bounds) -> Result<Found> {
    let sql = format!(
        "SELECT rowid,turn_id,item_id,rollout_ordinal,{} FROM thread_items WHERE thread_id=?1 AND rollout_ordinal>=?2 AND rollout_ordinal<?3 AND rollout_ordinal<?4 ORDER BY rollout_ordinal DESC",
        if history.timed { "created_at_ms" } else { "NULL" },
    );
    let mut stmt = history.db.prepare_cached(&sql)?;
    let mut reading = Reading::new(needle);
    let mut blob: Option<rusqlite::blob::Blob> = None;
    let mut raw = Vec::new();
    for segment in segments {
        let mut rows = stmt.query(params![segment.id, segment.start, segment.end, before])?;
        while let Some(row) = rows.next()? {
            let ordinal: i64 = row.get(3)?;
            if reading.read >= bounds.thread_bytes || bounds.spent() {
                reading.found.resume = Some(ordinal + 1);
                return Ok(reading.found);
            }
            let rowid: i64 = row.get(0)?;
            let at = match blob.as_mut() {
                Some(open) => open.reopen(rowid).is_ok(),
                None => {
                    blob = history.db.blob_open(rusqlite::DatabaseName::Main, "thread_items", "item_json", rowid, true).ok();
                    blob.is_some()
                }
            };
            if !at {
                // A row that holds no text. The handle that failed to move to it is of no further use.
                blob = None;
                continue;
            }
            let Some(open) = blob.as_ref() else { continue };
            let mut head = [0u8; 24];
            let head = match open.read_at(&mut head, 0) {
                Ok(count) => &head[..count],
                Err(_) => continue,
            };
            if head.starts_with(TAG) && !head.starts_with(USER) && !head.starts_with(AGENT) {
                continue;
            }
            if open.len() as u64 > ITEM_BYTES {
                continue;
            }
            raw.resize(open.len(), 0);
            if open.read_at_exact(&mut raw, 0).is_ok() {
                reading.item(&raw, &row.get::<_, String>(1)?, row.get(2)?, row.get(4)?);
            }
        }
    }
    Ok(reading.found)
}

/// The same read through the rows' own columns, for a table whose rows cannot be opened one by one.
fn typed(history: &History, segments: &[lineage::Segment], needle: &str, before: i64, bounds: &Bounds) -> Result<Found> {
    let sql = format!(
        "SELECT turn_id,item_id,rollout_ordinal,CASE WHEN octet_length(item_json)<=?5 THEN item_json END,{} FROM thread_items WHERE thread_id=?1 AND rollout_ordinal>=?2 AND rollout_ordinal<?3 AND rollout_ordinal<?4{} ORDER BY rollout_ordinal DESC",
        if history.timed { "created_at_ms" } else { "NULL" },
        if history.typed { " AND item_type IN ('userMessage','agentMessage','')" } else { "" },
    );
    let mut stmt = history.db.prepare_cached(&sql)?;
    let mut reading = Reading::new(needle);
    for segment in segments {
        let mut rows = stmt.query(params![segment.id, segment.start, segment.end, before, ITEM_BYTES as i64])?;
        while let Some(row) = rows.next()? {
            let ordinal: i64 = row.get(2)?;
            if reading.read >= bounds.thread_bytes || bounds.spent() {
                reading.found.resume = Some(ordinal + 1);
                return Ok(reading.found);
            }
            if let Some(raw) = row.get::<_, Option<String>>(3)? {
                reading.item(raw.as_bytes(), &row.get::<_, String>(0)?, row.get(1)?, row.get(4)?);
            }
        }
    }
    Ok(reading.found)
}

/// A rollout no history database describes: its newest stretch first, the way `legacy::read` names its items.
fn rollout(home: &Path, thread: &str, raw: &str, needle: &str, before: Option<i64>, bounds: &Bounds) -> Result<Found> {
    let path = Path::new(raw);
    let mut found = Found::default();
    if !path.is_file() {
        return Ok(found);
    }
    let root = dunce::canonicalize(home)?;
    let resolved = dunce::canonicalize(path)?;
    ensure!(
        resolved.starts_with(root.join("sessions")) || resolved.starts_with(root.join("archived_sessions")),
        "Rollout is outside selected store"
    );
    let mut file = File::open(path)?;
    crate::storage::verify_physical_file(path, &file)?;
    let length = file.metadata()?.len();
    let mut header = Vec::new();
    BufReader::new((&mut file).take(1024 * 1024 + 1)).read_until(b'\n', &mut header)?;
    ensure!(header.len() <= 1024 * 1024, "Rollout header oversized");
    let meta: Value = serde_json::from_slice(&header)?;
    ensure!(meta["type"] == "session_meta" && meta["payload"]["id"] == thread, "Rollout identity mismatch");
    let first = header.len() as u64;
    let end = before.map_or(length, |b| (b.max(0) as u64).min(length));
    if end <= first {
        return Ok(found);
    }
    let start = end.saturating_sub(bounds.thread_bytes).max(first);
    file.seek(SeekFrom::Start(start))?;
    let mut bytes = vec![0u8; (end - start) as usize];
    file.read_exact(&mut bytes)?;
    // A window that opens inside a line leaves that line to the stretch before it.
    let skip = if start == first {
        0
    } else {
        bytes.iter().position(|b| *b == b'\n').map_or(bytes.len(), |at| at + 1)
    };
    if start > first {
        found.resume = Some((start + skip as u64) as i64);
    }
    let lines: Vec<&[u8]> = bytes[skip..].split(|b| *b == b'\n').collect();
    let records: Vec<Option<Value>> = lines
        .iter()
        .map(|line| {
            // Only what can hold a message or name a turn is parsed; tool output is not.
            let wanted = [&b"\"message\""[..], b"\"user_message\"", b"\"turn_context\"", b"\"task_started\""]
                .iter()
                .any(|mark| line.windows(mark.len()).any(|w| w == *mark));
            wanted.then(|| serde_json::from_slice::<Value>(line).ok()).flatten()
        })
        .collect();
    let authored: BTreeSet<&str> = records
        .iter()
        .flatten()
        .filter(|r| r["type"] == "event_msg" && r["payload"]["type"] == "user_message")
        .filter_map(|r| r["payload"]["message"].as_str())
        .collect();
    let mut turn: Option<&str> = None;
    let mut matches = Vec::new();
    for (ordinal, record) in records.iter().enumerate() {
        let Some(record) = record else { continue };
        let p = &record["payload"];
        if record["type"] == "turn_context" || (record["type"] == "event_msg" && p["type"] == "task_started") {
            if let Some(next) = p["turn_id"].as_str() {
                turn = Some(next);
            }
            continue;
        }
        if record["type"] != "response_item" || p["type"] != "message" {
            continue;
        }
        let role = match p["role"].as_str() {
            Some("user") => "user",
            Some("assistant") => "assistant",
            _ => continue,
        };
        let wanted = if role == "user" { "input_text" } else { "" };
        let text = p["content"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|part| wanted.is_empty() || part["type"] == wanted)
            .filter_map(|part| part["text"].as_str())
            .collect::<Vec<_>>()
            .join("\n");
        if role == "user" && environment(&text) && !authored.contains(text.as_str()) {
            continue;
        }
        // Positions count from the line after the header, so they are known only when the stretch begins there.
        let id = p["id"]
            .as_str()
            .map(str::to_owned)
            .or_else(|| (start == first).then(|| format!("rollout-{ordinal}")));
        let at = record["timestamp"]
            .as_str()
            .and_then(|stamp| chrono::DateTime::parse_from_rfc3339(stamp).ok())
            .map(|time| time.timestamp_millis());
        matches.push((role, text, turn, id, at));
    }
    for (role, text, turn, id, at) in matches.into_iter().rev() {
        found.add(role, &text, needle, turn, id.as_deref(), at);
    }
    Ok(found)
}

fn thread(
    home: &Path,
    state: &Connection,
    history: Option<&History>,
    meta: &Value,
    needle: &str,
    before: Option<i64>,
    bounds: &Bounds,
) -> Result<Found> {
    let id = meta["id"].as_str().context("Thread identity missing")?;
    let path = meta["path"].as_str().unwrap_or("");
    if let Some(history) = history {
        let segments = if meta["historyMode"] == "paginated" {
            lineage::resolve(home, state, id, path).unwrap_or_else(|_| vec![lineage::own(id, path)])
        } else {
            vec![lineage::Segment { id: id.into(), start: 0, end: i64::MAX }]
        };
        if history.holds(&segments)? {
            return projected(history, &segments, needle, before.unwrap_or(i64::MAX), bounds);
        }
    }
    rollout(home, id, path, needle, before, bounds)
}

/// `{query, limit?, archived?, cursor?}` -> `{data, nextCursor, truncated, skipped}` for one profile.
/// Conversations come newest first; one that cannot be read is counted in `skipped` and passed over.
pub(crate) fn search(home: &Path, p: &Value, bounds: &Bounds) -> Result<Value> {
    let needle = needle(p).context("Search needs 2 to 200 characters")?;
    let db = open(home, "state_5.sqlite")?;
    let names = titles::read(home).unwrap_or_default();
    let cols = columns(&db, "threads", &["id", "source", "title", "preview", "cwd", "updated_at", "archived", "rollout_path"])?;
    let sqlite_name = cols.contains("name") && cols.contains("history_mode");
    let archived = p["archived"].as_bool().unwrap_or(false);
    let limit = p["limit"].as_u64().unwrap_or(30).clamp(1, 100) as usize;
    let scope = json!([crate::storage::config_store(home)?, archived, needle]);
    let cursor = p["cursor"]
        .as_str()
        .map(decode)
        .transpose()
        .ok()
        .filter(|cursor| {
            cursor.as_ref().is_none_or(|c| {
                c["scope"] == scope && c["at"].is_i64() && c["id"].is_string() && (c["before"].is_null() || c["before"].is_i64())
            })
        })
        .ok_or_else(|| classify(anyhow::anyhow!("Search cursor does not match query"), Code::InvalidParams))?;
    let mut at = cursor.as_ref().and_then(|c| c["at"].as_i64()).unwrap_or(i64::MAX);
    let mut after = cursor.as_ref().and_then(|c| c["id"].as_str()).unwrap_or("\u{10ffff}").to_owned();
    // A conversation left half read is the first one read again, from where it stopped.
    let mut before = cursor.as_ref().and_then(|c| c["before"].as_i64());
    let history = History::open(home);
    let mut stmt = db.prepare("SELECT id,updated_at FROM threads WHERE archived=?1 AND source IN ('cli','vscode','appServer','unknown','desktop') AND (updated_at<?2 OR (updated_at=?2 AND (id<?3 OR (?4 AND id=?3)))) ORDER BY updated_at DESC,id DESC LIMIT ?5")?;
    let mut data = Vec::new();
    let (mut skipped, mut truncated, mut more) = (0usize, false, false);
    let mut resume = None;
    'pages: loop {
        let ids = stmt
            .query_map(params![archived, at, after, before.is_some(), PAGE as i64], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (id, updated) in &ids {
            if data.len() == limit {
                more = true;
                break 'pages;
            }
            if bounds.spent() {
                truncated = true;
                more = true;
                break 'pages;
            }
            let from = before.take().filter(|_| *id == after);
            at = *updated;
            after = id.clone();
            let Ok(mut meta) = metadata(&db, id) else {
                skipped += 1;
                continue;
            };
            titles::apply(&mut meta, &names, sqlite_name);
            let Ok(found) = thread(home, &db, history.as_ref(), &meta, &needle, from, bounds) else {
                skipped += 1;
                continue;
            };
            if found.count > 0 {
                data.push(json!({"id":id,"source":meta["source"],"name":meta["name"],"cwd":meta["cwd"],"updatedAt":meta["updatedAt"],
                    "archived":meta["archived"],"hits":found.hits,"hitCount":found.count}));
            }
            if found.resume.is_some() {
                resume = found.resume;
                truncated = true;
                more = true;
                break 'pages;
            }
        }
        if ids.len() < PAGE {
            break;
        }
    }
    let next = more.then(|| {
        let mut place = json!({"scope":scope,"at":at,"id":after});
        if let Some(resume) = resume {
            place["before"] = json!(resume);
        }
        token(place)
    });
    Ok(json!({"data":data,"nextCursor":next,"truncated":truncated,"skipped":skipped}))
}

/// The same search over the conversations of another agent: its adapter's own journals in
/// `home`, newest conversation first. The cursor is the place of the last conversation read.
pub(crate) fn search_agent(home: &Path, p: &Value, bounds: &Bounds) -> Result<Value> {
    let needle = needle(p).context("Search needs 2 to 200 characters")?;
    let archived = p["archived"].as_bool().unwrap_or(false);
    let limit = p["limit"].as_u64().unwrap_or(30).clamp(1, 100) as usize;
    let after = match p["cursor"].as_str() {
        None => None,
        Some(cursor) => Some(
            cursor
                .split_once(':')
                .and_then(|(at, id)| Some((at.parse::<i64>().ok()?, id.to_owned())))
                .ok_or_else(|| classify(anyhow::anyhow!("Search cursor does not match query"), Code::InvalidParams))?,
        ),
    };
    let store = pocket_acp_adapter::store::Store::open(home)?;
    let mut metas: Vec<_> = store.metas.values().filter(|meta| meta.archived == archived).collect();
    metas.sort_by(|a, b| (b.updated_at, &b.id).cmp(&(a.updated_at, &a.id)));
    let mut data = Vec::new();
    let (mut next, mut truncated, mut last) = (None, false, None);
    for meta in metas {
        if after.as_ref().is_some_and(|(at, id)| (meta.updated_at, meta.id.as_str()) >= (*at, id.as_str())) {
            continue;
        }
        if data.len() == limit || bounds.spent() {
            truncated = data.len() < limit;
            next = last.or_else(|| after.as_ref().map(|(at, id)| format!("{at}:{id}"))).or(Some(format!("{}:{}", i64::MAX, "\u{10ffff}")));
            break;
        }
        last = Some(format!("{}:{}", meta.updated_at, meta.id));
        let mut found = Found::default();
        for turn in store.turns(&meta.id) {
            for item in turn["items"].as_array().into_iter().flatten() {
                let Some((role, text)) = message(item) else { continue };
                let text = pocket_acp_adapter::digest::without_context(&text);
                let at = item["completedAtMs"].as_i64().or(item["startedAtMs"].as_i64());
                found.add(role, text, &needle, turn["id"].as_str(), item["id"].as_str(), at);
            }
        }
        if found.count > 0 {
            data.push(json!({"id":meta.id,"source":"cli","name":meta.name,"cwd":meta.cwd,"updatedAt":meta.updated_at,
                "archived":meta.archived,"hits":found.hits,"hitCount":found.count}));
        }
    }
    Ok(json!({"data":data,"nextCursor":next,"truncated":truncated,"skipped":0}))
}

#[cfg(test)]
#[path = "search_tests.rs"]
mod tests;
