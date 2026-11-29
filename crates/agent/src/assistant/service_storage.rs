//! Maintenance through the same typed service state and exclusive profile owner.
use super::super::conversation_storage as files;
use super::*;
use serde_json::{Value, json};

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct StorageDeletion {
    pub id: String,
    pub storage_path: Option<PathBuf>,
    pub operations: BTreeSet<String>,
    pub tasks: BTreeSet<String>,
    pub messages: BTreeSet<String>,
    pub record_bytes: u64,
    #[serde(default)]
    pub input_files: BTreeSet<PathBuf>,
    #[serde(default)]
    pub complete: bool,
}

pub(super) fn sync_materials(root: &Path, state: &State) -> Result<()> {
    for c in state.conversations.values() {
        sync_conversation(root, state, c)?;
    }
    Ok(())
}
pub(super) fn sync_conversation(root: &Path, state: &State, c: &Conversation) -> Result<()> {
    if let Some(path) = &c.storage_path {
        let entries = state
            .collaboration
            .conversation
            .iter()
            .filter(|m| state.origin("message", &m.id, "") == c.id)
            .collect::<Vec<_>>();
        files::export(
            root,
            &c.id,
            path,
            &json!({"schema":1,"conversation":c,"messages":entries}),
        )?;
    }
    Ok(())
}
pub(super) fn initialize_materials(root: &Path, state: &mut State) -> Result<()> {
    for conversation in state.conversations.values_mut() {
        let (folder, path) = files::create(root, &conversation.id, None)?;
        conversation.folder = Some(folder);
        conversation.storage_path = Some(path);
    }
    sync_materials(root, state)
}
fn blocked(state: &State, owner: &str, tasks: &[Task], id: &str) -> Option<&'static str> {
    let main = format!("main:{owner}");
    if !state.conversations.contains_key(id) {
        return Some("conversation_not_found");
    }
    if state.default_conversation.as_deref().unwrap_or(&main) == id
        && !state.coordinator.inbox.is_empty()
    {
        return Some("queued_input");
    }
    if state
        .conversation_coordinators
        .get(id)
        .is_some_and(|c| !c.inbox.is_empty())
    {
        return Some("queued_input");
    }
    for op in state
        .operations
        .values()
        .filter(|o| state.origin("operation", &o.id, &main) == id)
    {
        if op.phase == OperationPhase::Unknown {
            return Some("pending_confirmation");
        }
        if op.phase.live()
            || op
                .held_inputs
                .iter()
                .any(|i| i.resolution == HeldInputResolution::Unresolved)
        {
            return Some("running_or_waiting");
        }
    }
    let own = tasks
        .iter()
        .filter(|t| state.origin("task", &t.id, &main) == id)
        .map(|t| t.id.as_str())
        .collect::<BTreeSet<_>>();
    if tasks
        .iter()
        .filter(|t| own.contains(t.id.as_str()))
        .any(|t| {
            t.reconciliation_required
                || t.active_run_id.is_some()
                || !matches!(t.status, TaskStatus::Done | TaskStatus::Failed)
        })
    {
        return Some("unfinished_task");
    }
    if state
        .schedules
        .keys()
        .any(|s| state.origin("schedule", s, &main) == id)
    {
        return Some("scheduled_work");
    }
    if state.scheduled_commands.iter().any(|(command, _)| {
        state
            .schedule_runs
            .get(command)
            .is_some_and(|r| state.origin("schedule", &r.schedule_id, &main) == id)
    }) {
        return Some("scheduled_work");
    }
    if state.collaboration.deliveries.values().any(|d| {
        state.origin("delivery", &d.id, &main) == id
            && matches!(
                d.status.as_str(),
                "queued" | "sending" | "unknown" | "paused"
            )
    }) {
        return Some("pending_delivery");
    }
    if tasks
        .iter()
        .filter(|t| !own.contains(t.id.as_str()))
        .any(|t| {
            t.assignment.as_ref().is_some_and(|a| {
                a.dependencies
                    .iter()
                    .chain(a.parent_task_id.iter())
                    .chain(a.continue_from_task.iter())
                    .chain(a.lineage_root.iter())
                    .any(|id| own.contains(id.as_str()))
            })
        })
    {
        return Some("referenced_by_other_conversation");
    }
    // Worktrees are separate user work. Their explicit merge/discard flow owns removal.
    if state.jobs.iter().any(|(task, job)| {
        own.contains(task.as_str()) && job.worktree.is_some() && job.discarded_at_ms.is_none()
    }) {
        return Some("retained_worktree");
    }
    None
}
fn content(state: &State, owner: &str, tasks: &[Task], id: &str) -> Result<u64> {
    let main = format!("main:{owner}");
    let messages = state
        .collaboration
        .conversation
        .iter()
        .filter(|m| state.origin("message", &m.id, &main) == id)
        .map(|m| m.text.len())
        .sum::<usize>();
    let operations = state
        .operations
        .values()
        .filter(|o| state.origin("operation", &o.id, &main) == id)
        .map(|o| {
            o.prompt.as_ref().map_or(0, String::len)
                + o.result.as_ref().map_or(0, String::len)
                + o.question.as_ref().map_or(0, |q| q.text.len())
                + o.held_inputs
                    .iter()
                    .map(|i| i.question.text.len())
                    .sum::<usize>()
        })
        .sum::<usize>();
    let tasks = tasks
        .iter()
        .filter(|t| state.origin("task", &t.id, &main) == id)
        .map(|t| {
            t.prompt.len()
                + t.detail.as_ref().map_or(0, String::len)
                + t.assignment
                    .as_ref()
                    .map_or(0, |a| a.completion_criteria.len())
        })
        .sum::<usize>();
    let events = state
        .events
        .iter()
        .filter(|e| state.origin("event", &e.id, &main) == id)
        .map(|e| e.detail.len())
        .sum::<usize>();
    Ok((messages + operations + tasks + events) as u64)
}
fn inventory(
    root: &Path,
    db: &rusqlite::Connection,
    owner: &str,
    state: &State,
    tasks: &[Task],
) -> Result<Value> {
    let mut rows = Vec::new();
    for c in state.conversations.values() {
        let mut reason = blocked(state, owner, tasks, &c.id);
        let mut size = files::Usage::zero();
        if let Some(path) = &c.storage_path {
            match files::owned(root, &c.id, path).and_then(|paths| files::usage(&paths)) {
                Ok(usage) => size = usage,
                Err(_) => {
                    reason = Some("storage_ownership_unverified");
                    size.disk_bytes = None;
                }
            }
        }
        rows.push(
            json!({"id":c.id,"title":c.title,"folder":c.folder,"storagePath":c.storage_path,
            "legacy":c.storage_path.is_none(),"recordBytes":content(state,owner,tasks,&c.id)?,
            "fileBytes":size.file_bytes,"diskBytes":size.disk_bytes,"updatedAtMs":c.updated_at_ms,
            "canDelete":reason.is_none(),"blockedReason":reason}),
        );
    }
    for d in state.deleted_conversations.values().filter(|d| !d.complete) {
        let size = if let Some(path) = &d.storage_path {
            files::owned(root, &d.id, path)
                .and_then(|p| files::usage(&p))
                .unwrap_or_default()
        } else {
            files::Usage::zero()
        };
        rows.push(json!({"id":d.id,"title":"待完成清理的会话","folder":d.storage_path.as_ref().and_then(|p|p.parent()),"storagePath":d.storage_path,
            "legacy":d.storage_path.is_none(),"recordBytes":0,"fileBytes":size.file_bytes,"diskBytes":size.disk_bytes,"updatedAtMs":0,"canDelete":true,"blockedReason":null}));
    }
    rows.sort_by(|a, b| {
        b["updatedAtMs"]
            .as_i64()
            .cmp(&a["updatedAtMs"].as_i64())
            .then(a["id"].as_str().cmp(&b["id"].as_str()))
    });
    let _ = db;
    Ok(
        json!({"root":root,"defaultFolder":files::default_folder(root)?,"conversations":rows,"nativeHistoryRetained":true}),
    )
}
fn deletions(state: &State) -> Vec<StorageDeletion> {
    state.deleted_conversations.values().cloned().collect()
}
fn delete(
    db: &rusqlite::Connection,
    owner: &str,
    state: &mut State,
    root: &Path,
    command: &str,
    ids: &[String],
    pending: &BTreeSet<String>,
) -> Result<Value> {
    text(command, 512)?;
    let hash = fingerprint(&("storage/delete", ids))?;
    if let Some(entry) = state.journal.get(command) {
        ensure!(
            entry.fingerprint == hash,
            "Command ID reused with different content"
        );
        return Ok(entry.result.clone());
    }
    let tasks = read_tasks(db, owner)?;
    let main = format!("main:{owner}");
    let mut next = state.clone();
    let mut deleted = Vec::new();
    let mut skipped = Vec::new();
    let mut bytes = 0;
    for id in ids {
        if pending.contains(id) {
            skipped.push(json!({"id":id,"reason":"pending_native_request"}));
            continue;
        }
        if next
            .deleted_conversations
            .get(id)
            .is_some_and(|d| !d.complete)
        {
            deleted.push(id.clone());
            continue;
        }
        if let Some(reason) = blocked(&next, owner, &tasks, id) {
            skipped.push(json!({"id":id,"reason":reason}));
            continue;
        }
        let c = next.conversations[id].clone();
        if c.storage_path
            .as_ref()
            .is_some_and(|p| files::owned(root, id, p).is_err())
        {
            skipped.push(json!({"id":id,"reason":"storage_ownership_unverified"}));
            continue;
        }
        let operations = next
            .operations
            .keys()
            .filter(|op| next.origin("operation", op, &main) == id)
            .cloned()
            .collect::<BTreeSet<_>>();
        let own_tasks = tasks
            .iter()
            .filter(|t| next.origin("task", &t.id, &main) == id)
            .map(|t| t.id.clone())
            .collect::<BTreeSet<_>>();
        let messages = next
            .collaboration
            .conversation
            .iter()
            .filter(|m| next.origin("message", &m.id, &main) == id)
            .map(|m| m.id.clone())
            .collect::<BTreeSet<_>>();
        let record_bytes = content(&next, owner, &tasks, id)?;
        bytes += record_bytes;
        let mut d = StorageDeletion {
            id: id.clone(),
            storage_path: c.storage_path,
            operations,
            tasks: own_tasks,
            messages,
            record_bytes,
            input_files: BTreeSet::new(),
            complete: false,
        };
        for (key, inputs) in &next.message_inputs {
            if d.messages.contains(key) || d.messages.contains(&format!("user:{key}")) {
                for input in inputs {
                    if let AssistantInput::Image { path, .. } = input {
                        d.input_files.insert(path.clone());
                    }
                }
            }
        }
        for (key, inputs) in &next.task_inputs {
            if d.tasks.contains(key) {
                for input in inputs {
                    if let AssistantInput::Image { path, .. } = input {
                        d.input_files.insert(path.clone());
                    }
                }
            }
        }
        next.conversations.remove(id);
        next.conversation_coordinators.remove(id);
        if next.default_conversation.as_deref().unwrap_or(&main) == id {
            let replacement = format!("chat:{}", uuid::Uuid::new_v4());
            let (folder, path) = files::create(root, &replacement, None)?;
            next.conversations.insert(
                replacement.clone(),
                Conversation {
                    id: replacement.clone(),
                    title: "口袋助理".into(),
                    created_at_ms: 0,
                    updated_at_ms: 0,
                    folder: Some(folder),
                    storage_path: Some(path),
                },
            );
            sync_conversation(root, &next, &next.conversations[&replacement])?;
            next.default_conversation = Some(replacement);
            next.coordinator = CoordinatorState::default();
        }
        next.collaboration
            .conversation
            .retain(|m| !d.messages.contains(&m.id));
        next.message_inputs
            .retain(|m, _| !d.messages.contains(m) && !d.messages.contains(&format!("user:{m}")));
        next.task_inputs.retain(|t, _| !d.tasks.contains(t));
        for inputs in next
            .message_inputs
            .values()
            .chain(next.task_inputs.values())
        {
            for input in inputs {
                if let AssistantInput::Image { path, .. } = input {
                    d.input_files.remove(path);
                }
            }
        }
        d.input_files
            .retain(|path| path.parent() == Some(root.join("input-images").as_path()));
        for op in next
            .operations
            .values_mut()
            .filter(|o| d.operations.contains(&o.id))
        {
            op.prompt = None;
            op.result = None;
            op.question = None;
            op.held_inputs.clear();
            op.input_tool_call = None;
        }
        for e in next
            .events
            .iter_mut()
            .filter(|e| state.origin("event", &e.id, &main) == id)
        {
            e.detail.clear();
            e.kind = "deleted_conversation".into();
            e.notify = false;
            e.wake_coordinator = false;
        }
        next.collaboration
            .deliveries
            .retain(|key, _| state.origin("delivery", key, &main) != id);
        next.collaboration
            .operation_assignments
            .retain(|op, _| !d.operations.contains(op));
        next.collaboration
            .groups
            .retain(|_, g| !d.operations.contains(&g.origin_operation));
        if let Some(thread) = state
            .conversation_coordinators
            .get(id)
            .and_then(|c| c.coordinator_thread.as_ref())
        {
            next.collaboration
                .members
                .retain(|_, m| &m.main_thread_id != thread);
        }
        next.jobs.retain(|task, _| !d.tasks.contains(task));
        next.schedule_runs
            .retain(|_, r| r.task_id.as_ref().is_none_or(|t| !d.tasks.contains(t)));
        // Keep fingerprints and result shapes for dedup, remove copied user content.
        for (key, entry) in &mut next.journal {
            if d.operations
                .iter()
                .any(|op| key.starts_with(&format!("tool:{op}:")))
            {
                entry.result = json!({"deleted":true,"conversationId":id});
            } else {
                redact_receipt(&mut entry.result, &d);
            }
        }
        next.deleted_conversations.insert(id.clone(), d);
        deleted.push(id.clone());
    }
    let result =
        json!({"deletedConversationIds":deleted,"skipped":skipped,"removedRecordBytes":bytes});
    next.journal.insert(
        command.into(),
        JournalEntry {
            fingerprint: hash,
            result: result.clone(),
        },
    );
    db.execute_batch("SAVEPOINT assistant_storage_delete")?;
    let saved = (|| -> Result<()> {
        for id in &deleted {
            let d = &next.deleted_conversations[id];
            for task in tasks.iter().filter(|t| d.tasks.contains(&t.id)) {
                let mut task = task.clone();
                task.prompt.clear();
                task.detail = None;
                if let Some(a) = task.assignment.as_mut() {
                    a.completion_criteria.clear();
                }
                db.execute(
                    "UPDATE assistant_tasks SET data=?2 WHERE id=?1",
                    params![task.id, serde_json::to_string(&task)?],
                )?;
                db.execute(
                    "UPDATE assistant_runs SET receipt=NULL WHERE assistant_id=?1 AND task_id=?2",
                    params![owner, task.id],
                )?;
            }
            let receipts = db
                .prepare("SELECT command_id,receipt FROM assistant_commands WHERE assistant_id=?1")?
                .query_map([owner], |r| {
                    Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
                })?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            for (key, raw) in receipts {
                let mut v: Value = serde_json::from_str(&raw)?;
                redact_receipt(&mut v, d);
                if v.to_string() != raw {
                    db.execute("UPDATE assistant_commands SET receipt=?3 WHERE assistant_id=?1 AND command_id=?2",params![owner,key,v.to_string()])?;
                }
            }
            db.execute("DELETE FROM assistant_v2_entities WHERE assistant_id=?1 AND (id=?2 OR json_extract(data,'$.conversationId')=?2 OR json_extract(data,'$.attemptId') IN (SELECT value FROM json_each(?3)) OR json_extract(data,'$.operationId') IN (SELECT value FROM json_each(?3)) OR json_extract(data,'$.version') IN (SELECT value FROM json_each(?3)) OR json_extract(data,'$.taskId') IN (SELECT value FROM json_each(?4)))",params![owner,id,serde_json::to_string(&d.operations)?,serde_json::to_string(&d.tasks)?])?;
        }
        save_state(db, owner, &next)
    })();
    if saved.is_err() {
        db.execute_batch("ROLLBACK TO assistant_storage_delete")?;
    }
    db.execute_batch("RELEASE assistant_storage_delete")?;
    saved?;
    *state = next;
    Ok(result)
}
fn redact_receipt(value: &mut Value, d: &StorageDeletion) {
    match value {
        Value::Object(map) => {
            let own = map.get("id").and_then(Value::as_str).is_some_and(|id| {
                d.tasks.contains(id) || d.messages.contains(id) || d.operations.contains(id)
            });
            if own {
                for key in ["prompt", "text", "detail", "content", "completion_criteria"] {
                    if map.contains_key(key) {
                        map.insert(key.into(), json!(""));
                    }
                }
                if let Some(Value::Object(a)) = map.get_mut("assignment") {
                    if a.contains_key("completion_criteria") {
                        a.insert("completion_criteria".into(), json!(""));
                    }
                }
            }
            for v in map.values_mut() {
                redact_receipt(v, d);
            }
        }
        Value::Array(values) => {
            for v in values {
                redact_receipt(v, d);
            }
        }
        _ => {}
    }
}
fn read_tasks(db: &rusqlite::Connection, owner: &str) -> Result<Vec<Task>> {
    db.prepare("SELECT data FROM assistant_tasks WHERE assistant_id=?1")?
        .query_map([owner], |r| r.get::<_, String>(0))?
        .map(|r| Ok(serde_json::from_str(&r?)?))
        .collect()
}
impl<E: Executor> AssistantService<E> {
    #[cfg(test)]
    pub(crate) fn storage_inventory(&self) -> Result<Value> {
        inventory(
            &self.state_dir,
            &self.store.db,
            self.assistant_id(),
            &self.state,
            &self.store.tasks()?,
        )
    }
    #[cfg(test)]
    pub(crate) fn storage_delete(&mut self, command: &str, ids: &[String]) -> Result<Value> {
        self.storage_delete_with_pending(command, ids, &BTreeSet::new())
    }
    pub(crate) fn storage_delete_with_pending(
        &mut self,
        command: &str,
        ids: &[String],
        pending: &BTreeSet<String>,
    ) -> Result<Value> {
        let value = delete(
            &self.store.db,
            &self.store.assistant_id,
            &mut self.state,
            &self.state_dir,
            command,
            ids,
            pending,
        )?;
        if !self
            .state
            .conversations
            .contains_key(&self.current_conversation)
        {
            self.current_conversation = self.default_conversation_id();
        }
        Ok(value)
    }
    pub(crate) fn storage_complete(&mut self, ids: &[String]) -> Result<()> {
        for id in ids {
            if let Some(d) = self.state.deleted_conversations.get_mut(id) {
                d.complete = true;
            }
        }
        self.save()
    }
    pub(crate) fn storage_deletions(&self) -> Vec<StorageDeletion> {
        deletions(&self.state)
    }
    pub(crate) fn conversation_deleted(&self, kind: &str, id: &str) -> bool {
        self.state
            .deleted_conversations
            .contains_key(&self.origin_conversation(kind, id))
    }
}
pub(crate) struct RetainedStorage {
    db: rusqlite::Connection,
    owner: String,
    state: State,
    root: PathBuf,
    _lock: File,
}
impl RetainedStorage {
    pub fn open(root: &Path) -> Result<Option<Self>> {
        let path = root.join("assistant.db");
        if !path.try_exists()? {
            return Ok(None);
        }
        files::physical(&path)?;
        let db = rusqlite::Connection::open_with_flags(
            &path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE,
        )?;
        db.busy_timeout(std::time::Duration::from_millis(500))?;
        let (identity, owner): (String, String) = db.query_row(
            "SELECT computer_id,assistant_id FROM assistant_computers LIMIT 1",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        let lock = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(path.with_extension(format!("{identity}.assistant-lock")))?;
        fs2::FileExt::try_lock_exclusive(&lock).context("Assistant service is busy")?;
        let saved: Option<String> = db
            .query_row(
                "SELECT data FROM assistant_service_state WHERE assistant_id=?1",
                [&owner],
                |r| r.get(0),
            )
            .optional()?;
        let mut state: State = saved
            .map(|v| serde_json::from_str(&v))
            .transpose()?
            .unwrap_or_default();
        state.migrate_conversations(&owner);
        Ok(Some(Self {
            db,
            owner,
            state,
            root: root.into(),
            _lock: lock,
        }))
    }
    pub fn read(root: &Path) -> Result<Value> {
        let path = root.join("assistant.db");
        if !path.try_exists()? {
            return Ok(
                json!({"root":root,"defaultFolder":files::default_folder(root)?,"conversations":[],"nativeHistoryRetained":true}),
            );
        }
        files::physical(&path)?;
        let db = rusqlite::Connection::open_with_flags(
            &path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY,
        )?;
        db.busy_timeout(std::time::Duration::from_millis(500))?;
        let saved: Option<(String, String)> = db
            .query_row(
                "SELECT assistant_id,data FROM assistant_service_state LIMIT 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        let Some((owner, raw)) = saved else {
            return Ok(
                json!({"root":root,"defaultFolder":files::default_folder(root)?,"conversations":[],"nativeHistoryRetained":true}),
            );
        };
        let mut state: State = serde_json::from_str(&raw)?;
        state.migrate_conversations(&owner);
        inventory(root, &db, &owner, &state, &read_tasks(&db, &owner)?)
    }
    pub fn delete(&mut self, command: &str, ids: &[String]) -> Result<Value> {
        delete(
            &self.db,
            &self.owner,
            &mut self.state,
            &self.root,
            command,
            ids,
            &BTreeSet::new(),
        )
    }
    pub fn deletions(&self) -> Vec<StorageDeletion> {
        deletions(&self.state)
    }
    pub fn complete(&mut self, ids: &[String]) -> Result<()> {
        for id in ids {
            if let Some(d) = self.state.deleted_conversations.get_mut(id) {
                d.complete = true;
            }
        }
        save_state(&self.db, &self.owner, &self.state)
    }
}
