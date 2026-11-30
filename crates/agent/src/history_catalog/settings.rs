//! Display-only saved configuration. Never inserted into the live settings cache.
use super::*;
use std::io::{BufReader, Read, Seek, SeekFrom};

pub(crate) fn prove_thread(home: &Path, thread: &str) -> Result<()> {
    ensure!(crate::settings::valid_thread(thread), "Invalid thread identity");
    metadata(&open(home, "state_5.sqlite")?, thread)?;
    Ok(())
}

fn fields(data: &Value, cwd: &str) -> Value {
    let mut normalized = json!({});
    for (native, wire) in [
        ("model", "model"), ("effort", "effort"), ("reasoning_effort", "effort"),
        ("service_tier", "serviceTier"), ("approval_policy", "approvalPolicy"),
        ("approvals_reviewer", "approvalsReviewer"),
        ("active_permission_profile", "activePermissionProfile"),
        ("collaboration_mode", "collaborationMode"),
    ] {
        if let Some(value) = data.get(native) { normalized[wire] = value.clone(); }
    }
    if normalized.get("effort").is_none() {
        if let Some(effort) = data.pointer("/collaboration_mode/settings/reasoning_effort") {
            normalized["effort"] = effort.clone();
        }
    }
    if let Some(policy) = data.get("permission_profile").or_else(||data.get("sandbox_policy")) {
        // A custom policy that cannot be represented stays unknown. In particular,
        // never replace it with workspace/default permissions.
        if let Ok(policy) = super::resume::legacy_policy(policy, data["cwd"].as_str().unwrap_or(cwd)) {
            normalized["sandboxPolicy"] = policy;
        }
    }
    crate::settings::canonical(&normalized)
}

pub(crate) fn read(home: &Path, thread: &str) -> Result<Value> {
    ensure!(crate::settings::valid_thread(thread), "Invalid thread identity");
    let db = open(home, "state_5.sqlite")?;
    let meta = metadata(&db, thread)?;
    let cols = columns(&db, "threads", &["id"])?;
    let select = ["model", "reasoning_effort", "approval_mode", "sandbox_policy"]
        .map(|name| if cols.contains(name) { name } else { "NULL" });
    let sql = format!("SELECT {} FROM threads WHERE id=?1", select.join(","));
    let (model, effort, approval, sandbox): (Option<String>, Option<String>, Option<String>, Option<String>) =
        db.query_row(&sql, [thread], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?,r.get(3)?)))?;
    let mut index = json!({});
    if let Some(model) = model { index["model"] = json!(model); }
    if let Some(effort) = effort { index["effort"] = json!(effort); }
    if let Some(approval) = approval { index["approval_policy"] = serde_json::from_str(&approval).unwrap_or(json!(approval)); }
    if let Some(policy) = sandbox { index["sandbox_policy"] = serde_json::from_str(&policy)?; }
    let cwd = meta["cwd"].as_str().unwrap_or("");
    let mut saved = fields(&index, cwd);
    let raw_path = meta["path"].as_str().unwrap_or("");
    if !raw_path.is_empty() && Path::new(raw_path).exists() {
        let path = super::rollout_path(home, thread)?;
        if let Some(recorded) = recorded(&path, thread, cwd)? {
            saved = recorded;
        }
    }
    Ok(saved)
}

/// How far a rollout has been read for its settings, and what was found up to there.
struct Scanned {
    length: u64,
    offset: u64,
    modified: Option<std::time::SystemTime>,
    applied: bool,
    saved: Option<Value>,
}

/// A record that can carry settings names its kind within its first bytes: the envelope's
/// `type`, and for an event the payload's `type` tag, are written before anything long.
fn may_carry_settings(line: &[u8]) -> bool {
    let head = &line[..line.len().min(4096)];
    [&b"\"turn_context\""[..], b"\"thread_settings_applied\"", b"\"session_meta\""]
        .iter().any(|marker| head.windows(marker.len()).any(|window| window == *marker))
}

/// The settings a rollout records, read once. A long conversation's rollout runs to hundreds
/// of megabytes and this is asked every time the conversation is opened: only the records
/// that can carry settings are parsed, and a rollout that has only grown is read from where
/// the last read ended. One that shrank or changed its first record is read again in full.
fn recorded(path: &Path, thread: &str, cwd: &str) -> Result<Option<Value>> {
    static READ: std::sync::Mutex<Option<std::collections::HashMap<std::path::PathBuf, Scanned>>> = std::sync::Mutex::new(None);
    let file = std::fs::File::open(path)?;
    crate::storage::verify_physical_file(path, &file)?;
    let metadata = file.metadata()?;
    let length = metadata.len();
    let modified = metadata.modified().ok();
    let known = READ.lock().unwrap_or_else(|e| e.into_inner()).as_mut().and_then(|read| read.remove(path));
    if let Some(known) = known.as_ref().filter(|known| known.length == length && known.modified == modified && modified.is_some()) {
        let saved = known.saved.clone();
        remember(&READ, path, length, known.offset, modified, known.applied, saved.clone());
        return Ok(saved);
    }
    let mut reader = BufReader::with_capacity(256 * 1024, file.take(length));
    let mut line = Vec::new();
    let first = super::resume::read_settings_line(&mut reader, &mut line)? as u64;
    let header: Value = serde_json::from_slice(&line)?;
    ensure!(line.ends_with(b"\n") && header["type"] == "session_meta" && header["payload"]["id"] == thread,
        "Settings rollout identity mismatch");
    let (mut offset, mut applied, mut saved) = match known.filter(|known| known.offset >= first && known.offset <= length) {
        Some(known) => {
            reader.seek(SeekFrom::Start(known.offset))?;
            (known.offset, known.applied, known.saved)
        }
        None => (first, false, None),
    };
    loop {
        line.clear();
        let count = super::resume::read_settings_line(&mut reader, &mut line)?;
        // A record still being written is read once it is complete.
        if count == 0 || !line.ends_with(b"\n") { break; }
        offset += count as u64;
        if !may_carry_settings(&line) { continue; }
        let Ok(record) = serde_json::from_slice::<Value>(&line) else { continue };
        if record["type"] == "session_meta" {
            ensure!(record["payload"]["id"] == thread, "Settings rollout owner changed");
        }
        let is_applied = record["type"] == "event_msg" && record["payload"]["type"] == "thread_settings_applied";
        let data = if is_applied { &record["payload"]["thread_settings"] }
            else if record["type"] == "turn_context" && !applied { &record["payload"] }
            else { continue };
        let owner = if is_applied { record["payload"].get("thread_id") } else { data.get("thread_id") };
        if owner.is_some_and(|id| !id.is_null() && id != thread) { continue; }
        // Applied snapshots describe future turns; a later turn_context may
        // still describe an in-flight turn. Do not roll back the snapshot.
        if is_applied { applied = true; }
        saved = Some(fields(data, cwd));
    }
    remember(&READ, path, length, offset, modified, applied, saved.clone());
    Ok(saved)
}

fn remember(read: &std::sync::Mutex<Option<std::collections::HashMap<std::path::PathBuf, Scanned>>>, path: &Path, length: u64, offset: u64,
    modified: Option<std::time::SystemTime>, applied: bool, saved: Option<Value>) {
    let mut read = read.lock().unwrap_or_else(|e| e.into_inner());
    let read = read.get_or_insert_with(Default::default);
    if read.len() >= 256 && !read.contains_key(path) { read.clear(); }
    read.insert(path.to_owned(), Scanned { length, offset, modified, applied, saved });
}
