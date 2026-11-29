//! Trusted local management shares the phone write lane and the service owner.
use super::*;
use crate::assistant_product::storage::{self as product, Context as StorageContext};

impl Broker {
    fn storage_context(self: &Arc<Self>) -> StorageContext {
        let weak = Arc::downgrade(self);
        let handle = tokio::runtime::Handle::current();
        StorageContext {
            media: self.media.clone(),
            unloaded: BTreeSet::new(),
            cache_access: Some(Arc::new(move |clean| {
                let broker = weak.upgrade().context("Storage owner stopped")?;
                // Recheck when maintenance actually executes, not when it joined a
                // busy Actor queue. Hold the inventory lock through the file operation.
                handle.block_on(broker.storage_cache_now(clean))
            })),
        }
    }
    async fn storage_cache_now(&self, clean: bool) -> Result<Value> {
        let owners = self.media.storage_cache_owners()?;
        let state = self.state.lock().await;
        let unloaded = owners
            .into_iter()
            .filter(|owner| {
                state.runtimes.get(&owner.runtime_id).is_some_and(|r| {
                    r.connection_id == owner.connection_id
                        && r.rpc.online()
                        && r.inventory_ready
                        && !r.loaded.contains(&owner.thread_id)
                }) && !state.pending.values().any(|p| {
                    p.runtime == owner.runtime_id
                        && CoordinatorVisibility::event_thread(&p.event) == Some(&owner.thread_id)
                })
            })
            .map(|o| (o.runtime_id, o.connection_id, o.thread_id))
            .collect();
        self.media.storage_cache(clean, &unloaded)
    }
    pub(crate) async fn assistant_storage_read(self: &Arc<Self>, p: &Value) -> Result<Value> {
        anyhow::ensure!(
            p.as_object().is_some_and(|o| o.is_empty()),
            "Storage read takes an empty object"
        );
        let root = self.state_dir.join("assistant");
        let context = self.storage_context();
        tokio::task::spawn_blocking(move || product::read(&root, &context)).await?
    }
    pub(crate) async fn assistant_storage_clean(self: &Arc<Self>, p: &Value) -> Result<Value> {
        product::validate(p)?;
        let _write = self.writes.lock().await;
        self.check_write_fence()?;
        let context = self.storage_context();
        let actor = self.assistant.lock().await;
        if let Some(actor) = actor.as_ref().filter(|a| a.is_alive()) {
            return actor.clean_storage(p.clone(), context).await;
        }
        let guard = self.handoff.get().map(|h| h.admit_write()).transpose()?;
        let root = self.state_dir.join("assistant");
        let p = p.clone();
        let result = tokio::task::spawn_blocking(move || {
            let result = product::clean_retained(&root, &p, &context);
            if let Some(guard) = guard {
                guard.confirm()?;
            }
            result
        })
        .await?;
        drop(actor);
        result
    }
    pub(crate) async fn prepare_assistant_with_folder(&self, p: &Value) -> Result<()> {
        anyhow::ensure!(
            p.as_object().is_some_and(|o| o
                .keys()
                .all(|k| ["commandId", "folder"].contains(&k.as_str())))
                && p["commandId"].as_str().is_some_and(|id| !id.is_empty()
                    && id.len() <= 128
                    && !id.chars().any(char::is_control)),
            "Invalid assistant preparation request"
        );
        let _write = self.writes.lock().await;
        self.check_write_fence()?;
        self.assistant_storage_default(p)?;
        self.prepare_assistant_inner().await
    }
    pub(super) fn assistant_storage_default(&self, p: &Value) -> Result<()> {
        if let Some(folder) = p.get("folder") {
            crate::assistant::conversation_storage::set_default_folder(
                &self.state_dir.join("assistant"),
                folder.as_str().context("Invalid storage folder")?,
            )?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn assistant_storage_authenticated_local_chain_reads_and_cleans_without_starting_host() {
        let dir = tempfile::tempdir().unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        config.save(dir.path()).unwrap();
        let (broker, _) = Broker::open(config, dir.path().into()).unwrap();
        let _lock = crate::local::try_lock(dir.path()).unwrap().unwrap();
        let _server = crate::local::Server::start(dir.path(), broker.clone())
            .await
            .unwrap();
        let read = crate::local::execute_with_params(
            dir.path(),
            "assistant/storage/read",
            None,
            json!({}),
        )
        .await
        .unwrap();
        assert_eq!(read["conversations"], json!([]));
        assert!(!dir.path().join("assistant").exists());
        let root = dir.path().join("assistant");
        let created = crate::assistant_product::retained::create_conversation(
            &root,
            "pc",
            "profile",
            "phone",
            &json!({"commandId":"new"}),
        )
        .unwrap();
        let id = created["conversation"]["id"].clone();
        let p = json!({"commandId":"clean-local","conversationIds":[id],"cache":false});
        let result = crate::local::execute_with_params(
            dir.path(),
            "assistant/storage/clean",
            None,
            p.clone(),
        )
        .await
        .unwrap();
        assert_eq!(result["deletedConversationIds"], json!([id]));
        assert_eq!(
            crate::local::execute_with_params(dir.path(), "assistant/storage/clean", None, p)
                .await
                .unwrap(),
            result
        );
        assert!(
            crate::local::execute_with_params(
                dir.path(),
                "assistant/storage/clean",
                None,
                json!({"commandId":"bad","conversationIds":[],"cache":true,"path":"/"})
            )
            .await
            .is_err()
        );
        assert!(broker.assistant.lock().await.is_none());
        assert!(!root.join("executor.db").exists());
    }
    #[test]
    fn assistant_storage_phone_folder_contract_preserves_old_requests() {
        let folder = std::env::temp_dir();
        for (method, base) in [
            ("assistant/prepare", json!({"commandId":"a"})),
            ("assistant/enable", json!({"commandId":"a","runtimeId":"r"})),
            (
                "assistant/v2/conversation/create",
                json!({"commandId":"a","runtimeId":"r"}),
            ),
        ] {
            Broker::validate_assistant(method, &base).unwrap();
            let mut p = base.clone();
            p["folder"] = json!(folder);
            Broker::validate_assistant(method, &p).unwrap();
            p["folder"] = json!("relative/path");
            assert!(Broker::validate_assistant(method, &p).is_err());
        }
    }
}
