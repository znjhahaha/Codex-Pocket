//! Local maintenance uses the live worker or its existing retained owner lock.
//! No path from the client is a deletion target; IDs resolve through durable ownership.
use super::*;
use crate::assistant::conversation_storage::{self as files, Usage};
use anyhow::Context as _;

#[derive(Clone)]
pub(crate) struct Context {
    pub media: Arc<crate::media::MediaStore>,
    pub unloaded: BTreeSet<(String, String, String)>,
    pub cache_access: Option<Arc<dyn Fn(bool) -> Result<Value> + Send + Sync>>,
}
impl Context {
    fn cache(&self, clean: bool) -> Result<Value> {
        if let Some(access) = &self.cache_access {
            access(clean)
        } else {
            self.media.storage_cache(clean, &self.unloaded)
        }
    }
}
pub(crate) fn validate(p: &Value) -> Result<(String, Vec<String>, bool)> {
    ensure!(
        p.as_object().is_some_and(|o| o.len() == 3
            && o.keys()
                .all(|k| ["commandId", "conversationIds", "cache"].contains(&k.as_str()))),
        "Invalid storage cleanup request"
    );
    let command = text(p, "commandId")?;
    ensure!(
        command.len() <= 128 && !command.chars().any(char::is_control),
        "Invalid cleanup command ID"
    );
    let ids = p["conversationIds"]
        .as_array()
        .context("Missing conversation IDs")?;
    ensure!(ids.len() <= 256, "Too many conversations");
    let ids = ids
        .iter()
        .map(|id| {
            let id = id.as_str().context("Invalid conversation ID")?;
            ensure!(
                !id.is_empty() && id.len() <= 256 && !id.chars().any(char::is_control),
                "Invalid conversation ID"
            );
            Ok(id.to_owned())
        })
        .collect::<Result<Vec<_>>>()?;
    ensure!(
        ids.iter().collect::<BTreeSet<_>>().len() == ids.len(),
        "Duplicate conversation ID"
    );
    Ok((
        command.into(),
        ids,
        p["cache"].as_bool().context("Missing cache choice")?,
    ))
}
pub(crate) fn read(root: &Path, context: &Context) -> Result<Value> {
    let mut value = RetainedStorage::read(root)?;
    let mut shared = Usage::zero();
    for name in ["assistant.db", "messages.db", "executor.db"] {
        for suffix in ["", "-wal", "-shm"] {
            shared.add(files::file_usage(&root.join(format!("{name}{suffix}")))?);
        }
    }
    value["sharedDatabase"] = serde_json::to_value(shared)?;
    value["cache"] = context.cache(false)?;
    let path = root.join("messages.db");
    if path.try_exists()? {
        files::physical(&path)?;
        let db = Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        db.busy_timeout(Duration::from_millis(500))?;
        if table(&db, "product_conversation_origins")? {
            for c in value["conversations"].as_array_mut().into_iter().flatten() {
                let bytes:u64=db.query_row("SELECT coalesce(sum(length(CAST(t.text AS BLOB))),0) FROM product_timeline t JOIN product_conversation_origins o ON o.id=t.id WHERE o.conversation_id=?1",[c["id"].as_str().unwrap_or("")],|r|r.get(0))?;
                c["recordBytes"] = json!(c["recordBytes"].as_u64().unwrap_or(0) + bytes);
            }
        }
    }
    Ok(value)
}
fn table(db: &Connection, name: &str) -> Result<bool> {
    Ok(db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1)",
        [name],
        |r| r.get(0),
    )?)
}
fn reserve(db: &Connection, p: &Value) -> Result<Option<Value>> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS product_storage_commands(command_id TEXT PRIMARY KEY,fingerprint TEXT NOT NULL,result TEXT)")?;
    let (id, _, _) = validate(p)?;
    let fingerprint = serde_json::to_string(p)?;
    // Only IDs and the cache choice are retained in this receipt, never transcripts.
    db.execute(
        "INSERT OR IGNORE INTO product_storage_commands(command_id,fingerprint) VALUES(?1,?2)",
        params![id, fingerprint],
    )?;
    let (old, result): (String, Option<String>) = db.query_row(
        "SELECT fingerprint,result FROM product_storage_commands WHERE command_id=?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    ensure!(
        old == fingerprint,
        "Command ID reused with different content"
    );
    result.map(|v| Ok(serde_json::from_str(&v)?)).transpose()
}
fn complete(db: &Connection, p: &Value, result: &Value) -> Result<()> {
    db.execute(
        "UPDATE product_storage_commands SET result=?2 WHERE command_id=?1",
        params![p["commandId"].as_str(), serde_json::to_string(result)?],
    )?;
    Ok(())
}
fn completed_ids(result: &Value) -> Vec<String> {
    result["deletedConversationIds"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect()
}
fn remove_file(root: &Path, path: &Path) -> Result<Usage> {
    files::physical(path)?;
    let parent = path.parent().context("Missing storage parent")?;
    ensure!(
        [root.join("artifacts"), root.join("input-images")].contains(&parent.to_path_buf()),
        "Unowned material path"
    );
    if !path.try_exists()? {
        return Ok(Usage::zero());
    }
    let usage = files::file_usage(path)?;
    std::fs::remove_file(path)?;
    Ok(usage)
}
fn reap(root: &Path, db: &Connection, d: &StorageDeletion, removed: &mut Usage) -> Result<u64> {
    // Artifacts can be shared by several conversations. Remove a blob only when
    // every saved reference belongs to this selected conversation.
    let artifacts = if table(db, "product_artifacts")? {
        db.prepare("SELECT id,data FROM product_artifacts")?
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?
    } else {
        vec![]
    };
    let artifacts = artifacts
        .into_iter()
        .map(|(id, raw)| Ok((id, serde_json::from_str::<Value>(&raw)?)))
        .collect::<Result<Vec<_>>>()?;
    let own = |v: &Value| {
        v["operationId"]
            .as_str()
            .is_some_and(|id| d.operations.contains(id))
            || v["attemptId"]
                .as_str()
                .is_some_and(|id| d.operations.contains(id))
    };
    for (_, a) in artifacts.iter().filter(|(_, a)| own(a)) {
        if let Some(hash) = a["sha256"]
            .as_str()
            .filter(|h| h.len() == 64 && h.bytes().all(|b| b.is_ascii_hexdigit()))
        {
            if !artifacts
                .iter()
                .any(|(_, other)| !own(other) && other["sha256"] == hash)
            {
                removed.add(remove_file(root, &root.join("artifacts").join(hash))?);
            }
        }
    }
    for path in &d.input_files {
        removed.add(remove_file(root, path)?);
    }
    if let Some(path) = &d.storage_path {
        files::remove_owned(root, &d.id, path, removed)?;
    }
    let tx = db.unchecked_transaction()?;
    let mut records = 0u64;
    if table(&tx, "product_timeline")? {
        let rows = tx
            .prepare("SELECT id,operation_id,text FROM product_timeline")?
            .query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, Option<String>>(1)?,
                    r.get::<_, String>(2)?,
                ))
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (id, op, body) in rows {
            let bound = if table(&tx, "product_conversation_origins")? {
                tx.query_row(
                    "SELECT conversation_id FROM product_conversation_origins WHERE id=?1",
                    [&id],
                    |r| r.get::<_, String>(0),
                )
                .optional()?
            } else {
                None
            };
            if bound.as_deref() == Some(&d.id)
                || d.messages.contains(&id)
                || op.is_some_and(|o| d.operations.contains(&o))
            {
                records += body.len() as u64;
                tx.execute("DELETE FROM product_timeline WHERE id=?1", [&id])?;
                if let Some(raw) = id.strip_prefix("user:") {
                    tx.execute("DELETE FROM messages WHERE id=?1", [raw])?;
                }
            }
        }
    }
    if table(&tx, "messages")? {
        for id in &d.messages {
            if let Some(raw) = id.strip_prefix("user:") {
                let bytes: Option<u64> = tx
                    .query_row(
                        "SELECT length(CAST(text AS BLOB)) FROM messages WHERE id=?1",
                        [raw],
                        |r| r.get(0),
                    )
                    .optional()?;
                records += bytes.unwrap_or(0);
                tx.execute("DELETE FROM messages WHERE id=?1", [raw])?;
            }
        }
    }
    if table(&tx, "product_question_history")? {
        for id in &d.operations {
            tx.execute(
                "DELETE FROM product_question_history WHERE json_extract(data,'$.operationId')=?1",
                [id],
            )?;
        }
    }
    for (id, a) in &artifacts {
        if own(a) {
            tx.execute("DELETE FROM product_artifacts WHERE id=?1", [id])?;
        }
    }
    // Origins and command fingerprints are small durable tombstones, preventing
    // a delayed native event or an older client retry from recreating deleted text.
    tx.commit()?;
    Ok(records)
}
fn finish(
    root: &Path,
    db: &Connection,
    p: &Value,
    mut receipt: Value,
    deletions: &[StorageDeletion],
    context: &Context,
) -> Result<Value> {
    let (_, _, cache) = validate(p)?;
    let ids = receipt["deletedConversationIds"]
        .as_array()
        .cloned()
        .unwrap_or_default();
    let mut removed = Usage::zero();
    let mut successful = Vec::new();
    for id in ids {
        let Some(d) = deletions.iter().find(|d| id == d.id) else {
            continue;
        };
        match reap(root, db, d, &mut removed) {
            Ok(bytes) => {
                receipt["removedRecordBytes"] =
                    json!(receipt["removedRecordBytes"].as_u64().unwrap_or(0) + bytes);
                successful.push(id);
            }
            Err(_) => receipt["skipped"]
                .as_array_mut()
                .unwrap()
                .push(json!({"id":id,"reason":"material_cleanup_pending"})),
        }
    }
    let cache = if cache {
        context.cache(true)?
    } else {
        json!({"deletedCount":0,"removedFileBytes":0,"freedDiskBytes":0,"skippedReason":null})
    };
    removed.add(Usage {
        file_bytes: cache["removedFileBytes"].as_u64().unwrap_or(0),
        disk_bytes: cache["freedDiskBytes"].as_u64(),
    });
    receipt["commandId"] = p["commandId"].clone();
    receipt["deletedConversationIds"] = json!(successful);
    receipt["removedFileBytes"] = json!(removed.file_bytes);
    receipt["freedDiskBytes"] = json!(removed.disk_bytes);
    receipt["cache"] = cache;
    receipt["nativeHistoryRetained"] = json!(true);
    Ok(receipt)
}
pub(crate) fn clean_retained(root: &Path, p: &Value, context: &Context) -> Result<Value> {
    let (command, ids, _) = validate(p)?;
    crate::storage::private_directory(root)?;
    let mut service = RetainedStorage::open(root)?;
    let db = messages_db(&root.join("messages.db"))?;
    if let Some(result) = reserve(&db, p)? {
        if let Some(s) = service.as_mut() {
            s.complete(&completed_ids(&result))?;
        }
        return Ok(result);
    }
    let receipt = if let Some(service) = service.as_mut() {
        service.delete(&format!("storage:{command}"), &ids)?
    } else {
        json!({"deletedConversationIds":[],"skipped":ids.iter().map(|id|json!({"id":id,"reason":"conversation_not_found"})).collect::<Vec<_>>(),"removedRecordBytes":0})
    };
    let deletions = service.as_ref().map(|s| s.deletions()).unwrap_or_default();
    let operations = deletions
        .iter()
        .flat_map(|d| d.operations.iter().cloned())
        .collect();
    forget_retained_conversation_text(&root.join("executor.db"), &operations)?;
    let result = finish(root, &db, p, receipt, &deletions, context)?;
    complete(&db, p, &result)?;
    if let Some(s) = service.as_mut() {
        s.complete(&completed_ids(&result))?;
    }
    Ok(result)
}
impl<R: RuntimeIo + Clone> Worker<R> {
    pub(super) fn storage_clean(&mut self, p: &Value, context: &Context) -> Result<Value> {
        let guard = self.handoff.as_ref().map(|h| h.admit_write()).transpose()?;
        let result = self.storage_clean_inner(p, context);
        if let Some(guard) = guard {
            guard.confirm()?;
        }
        result
    }
    fn storage_clean_inner(&mut self, p: &Value, context: &Context) -> Result<Value> {
        let (command, ids, _) = validate(p)?;
        ensure!(self.allowed(), "Computer helper updating");
        if let Some(result) = reserve(&self.messages, p)? {
            self.service.storage_complete(&completed_ids(&result))?;
            return Ok(result);
        }
        let pending = self.executor.pending_requests()?;
        let pending = pending
            .iter()
            .map(|p| {
                self.service
                    .origin_conversation("operation", &p.operation_id)
            })
            .collect();
        let result = self.service.storage_delete_with_pending(
            &format!("storage:{command}"),
            &ids,
            &pending,
        )?;
        let deletions = self.service.storage_deletions();
        let operations = deletions
            .iter()
            .flat_map(|d| d.operations.iter().cloned())
            .collect();
        self.executor.forget_conversation_text(&operations)?;
        self.stream.forget(&operations);
        let root = self.workspace.parent().context("Assistant root missing")?;
        let result = finish(root, &self.messages, p, result, &deletions, context)?;
        complete(&self.messages, p, &result)?;
        self.service.storage_complete(&completed_ids(&result))?;
        Ok(result)
    }
}
