use super::super::storage::{self as management, Context as StorageContext};
use super::*;

fn context(root: &Path) -> StorageContext {
    StorageContext {
        media: Arc::new(crate::media::MediaStore::new(root).unwrap()),
        unloaded: BTreeSet::new(),
        cache_access: None,
    }
}

#[test]
fn assistant_storage_retained_cleanup_is_idempotent_and_keeps_native_history_and_project_files() {
    let root = tempfile::tempdir().unwrap();
    let c = context(root.path());
    let project = root.path().join("project");
    std::fs::create_dir(&project).unwrap();
    std::fs::write(project.join("important.txt"), "project data").unwrap();
    let native = root.path().join("native-history.jsonl");
    std::fs::write(&native, "native history").unwrap();
    let a = retained::create_conversation(
        root.path(),
        "pc",
        "profile",
        "phone",
        &json!({"commandId":"a","title":"A","folder":project}),
    )
    .unwrap()["conversation"]
        .clone();
    let b = retained::create_conversation(
        root.path(),
        "pc",
        "profile",
        "phone",
        &json!({"commandId":"b","title":"B"}),
    )
    .unwrap()["conversation"]
        .clone();
    let path = PathBuf::from(a["storagePath"].as_str().unwrap());
    let db = messages_db(&root.path().join("messages.db")).unwrap();
    db.execute(
        "INSERT INTO messages VALUES('a-message','remove this',1)",
        [],
    )
    .unwrap();
    db.execute("INSERT INTO product_timeline(id,role,text,at_ms) VALUES('user:a-message','User','remove this',1)",[]).unwrap();
    db.execute(
        "INSERT INTO product_conversation_origins VALUES('user:a-message',?1)",
        [a["id"].as_str().unwrap()],
    )
    .unwrap();
    let p = json!({"commandId":"delete-a","conversationIds":[a["id"]],"cache":false});
    let inventory = management::read(root.path(), &c).unwrap();
    assert!(inventory["sharedDatabase"]["fileBytes"].as_u64().unwrap() > 0);
    let result = management::clean_retained(root.path(), &p, &c).unwrap();
    assert_eq!(result["deletedConversationIds"], json!([a["id"]]));
    assert!(result["removedFileBytes"].as_u64().unwrap() > 0);
    assert_eq!(result["nativeHistoryRetained"], true);
    assert!(!path.exists());
    assert_eq!(
        management::clean_retained(root.path(), &p, &c).unwrap(),
        result
    );
    assert!(
        management::clean_retained(
            root.path(),
            &json!({"commandId":"delete-a","conversationIds":[b["id"]],"cache":false}),
            &c
        )
        .is_err()
    );
    assert_eq!(
        std::fs::read_to_string(project.join("important.txt")).unwrap(),
        "project data"
    );
    assert_eq!(std::fs::read_to_string(native).unwrap(), "native history");
    assert!(
        !management::read(root.path(), &c).unwrap()["conversations"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["id"] == a["id"])
    );
    assert!(retained::snapshot(root.path(), &json!({"conversationId":a["id"]})).is_err());
    drop(db);
    let db = messages_db(&root.path().join("messages.db")).unwrap();
    assert_eq!(
        db.query_row(
            "SELECT count(*) FROM product_timeline WHERE text='remove this'",
            [],
            |r| r.get::<_, usize>(0)
        )
        .unwrap(),
        0
    );
    assert!(!root.path().join("executor.db").exists());
}

#[test]
fn assistant_storage_rejects_unknown_files_and_relative_or_reparse_parent() {
    let root = tempfile::tempdir().unwrap();
    let c = context(root.path());
    assert!(
        retained::create_conversation(
            root.path(),
            "pc",
            "profile",
            "phone",
            &json!({"commandId":"relative","folder":"../project"})
        )
        .is_err()
    );
    let reply = retained::create_conversation(
        root.path(),
        "pc",
        "profile",
        "phone",
        &json!({"commandId":"owned"}),
    )
    .unwrap();
    let id = &reply["conversation"]["id"];
    let path = PathBuf::from(reply["conversation"]["storagePath"].as_str().unwrap());
    std::fs::write(path.join("user-file.txt"), "not owned").unwrap();
    let result = management::clean_retained(
        root.path(),
        &json!({"commandId":"clean","conversationIds":[id],"cache":false}),
        &c,
    )
    .unwrap();
    assert_eq!(result["deletedConversationIds"], json!([]));
    assert_eq!(
        result["skipped"][0]["reason"],
        "storage_ownership_unverified"
    );
    assert!(path.join("user-file.txt").is_file());
    #[cfg(unix)]
    {
        let link = root.path().join("link");
        std::os::unix::fs::symlink(&path, &link).unwrap();
        assert!(
            crate::assistant::conversation_storage::validate_folder(link.to_str().unwrap())
                .is_err()
        );
    }
}

#[tokio::test]
async fn assistant_storage_live_actor_cleans_without_native_dispatch_or_deleted_stream_reimport() {
    let mut f = Fixture::new(false).await;
    let c = context(f.root.path());
    let created = f
        .call(
            "assistant/v2/conversation/create",
            json!({"title":"Disposable"}),
            "new",
            false,
        )
        .await
        .unwrap();
    let id = created["conversation"]["id"].clone();
    let p = json!({"commandId":"remove","conversationIds":[id],"cache":false});
    let result = f
        .actor
        .as_ref()
        .unwrap()
        .clean_storage(p.clone(), c.clone())
        .await
        .unwrap();
    assert_eq!(result["deletedConversationIds"], json!([id]));
    assert_eq!(
        f.actor.as_ref().unwrap().clean_storage(p, c).await.unwrap(),
        result
    );
    assert_eq!(f.io.count("turn/start"), 0);
    assert_eq!(f.io.count("thread/start"), 0);
    f.stop().await;
    f.start().await;
    assert!(
        !f.read().await["conversations"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["id"] == id)
    );
    f.stop().await;
}

#[test]
fn assistant_storage_empty_inventory_does_not_create_assistant_database() {
    let root = tempfile::tempdir().unwrap();
    let c = context(root.path());
    let assistant = root.path().join("assistant");
    let read = management::read(&assistant, &c).unwrap();
    assert_eq!(read["conversations"], json!([]));
    assert!(!assistant.exists());
    assert_eq!(read["sharedDatabase"]["fileBytes"], 0);
    assert_eq!(read["nativeHistoryRetained"], true);
}

#[cfg(windows)]
#[test]
fn assistant_storage_busy_material_reports_partial_cleanup_and_can_finish_with_new_command() {
    use std::os::windows::fs::OpenOptionsExt;
    let root = tempfile::tempdir().unwrap();
    let c = context(root.path());
    let a = retained::create_conversation(
        root.path(),
        "pc",
        "profile",
        "phone",
        &json!({"commandId":"busy"}),
    )
    .unwrap()["conversation"]
        .clone();
    let path = PathBuf::from(a["storagePath"].as_str().unwrap());
    let file = std::fs::OpenOptions::new()
        .read(true)
        .share_mode(1)
        .open(path.join("conversation.json"))
        .unwrap();
    let p = json!({"commandId":"first-clean","conversationIds":[a["id"]],"cache":false});
    let first = management::clean_retained(root.path(), &p, &c).unwrap();
    assert_eq!(first["deletedConversationIds"], json!([]));
    assert_eq!(first["skipped"][0]["reason"], "material_cleanup_pending");
    assert_eq!(first["removedFileBytes"], 0);
    assert!(path.exists());
    assert!(
        management::read(root.path(), &c).unwrap()["conversations"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["id"] == a["id"])
    );
    drop(file);
    assert_eq!(
        management::clean_retained(root.path(), &p, &c).unwrap(),
        first
    );
    let second = management::clean_retained(
        root.path(),
        &json!({"commandId":"retry-clean","conversationIds":[a["id"]],"cache":false}),
        &c,
    )
    .unwrap();
    assert_eq!(second["deletedConversationIds"], json!([a["id"]]));
    assert!(!path.exists());
}

#[test]
fn assistant_storage_completed_worker_content_stays_deleted_after_native_replay_and_reopen() {
    let root = tempfile::tempdir().unwrap();
    let io = Fake::default();
    let (frames, _) = tokio::sync::broadcast::channel(32);
    let c = context(root.path());
    let mut worker = Worker::open(
        root.path().into(),
        "computer".into(),
        "profile".into(),
        io.clone(),
        None,
        Arc::new(|| 1_000_000),
        frames.clone(),
    )
    .unwrap();
    let chat = worker.service.create_conversation("chat", None, 1).unwrap();
    worker
        .service
        .in_conversation(&chat.id, |s| s.submit("old", "private message", vec![], 2))
        .unwrap();
    worker.service.tick(3).unwrap();
    let op = worker
        .service
        .operations()
        .into_iter()
        .find(|o| worker.service.origin_conversation("operation", &o.id) == chat.id)
        .unwrap();
    let mapping = op.mapping.clone().unwrap();
    worker
        .service
        .observe(
            &op.id,
            ExecutionStatus::Completed(mapping.clone(), "private answer".into()),
            "done",
            4,
        )
        .unwrap();
    worker
        .messages
        .execute("INSERT INTO messages VALUES('old','private message',2)", [])
        .unwrap();
    worker.messages.execute("INSERT INTO product_timeline(id,role,text,at_ms,operation_id) VALUES('assistant-operation:'||?1,'Assistant','private answer',4,?1)",[&op.id]).unwrap();
    worker.sync_timeline().unwrap();
    let before = worker.service.operations().len();
    let native_calls = io.0.lock().unwrap().calls.len();
    let result = worker
        .storage_clean(
            &json!({"commandId":"clean","conversationIds":[chat.id],"cache":false}),
            &c,
        )
        .unwrap();
    assert_eq!(result["deletedConversationIds"], json!([chat.id]));
    assert_eq!(
        worker.service.operations().len(),
        before,
        "Native recovery identity must remain available"
    );
    assert_eq!(
        io.0.lock().unwrap().calls.len(),
        native_calls,
        "Cleanup must not dispatch or probe native RPC"
    );
    worker
        .service
        .observe(
            &op.id,
            ExecutionStatus::Completed(mapping, "private answer".into()),
            "replayed",
            5,
        )
        .unwrap();
    worker.sync_timeline().unwrap();
    assert!(
        !worker
            .snapshot(None)
            .unwrap()
            .to_string()
            .contains("private answer")
    );
    drop(worker);
    let mut restored = Worker::open(
        root.path().into(),
        "computer".into(),
        "profile".into(),
        io,
        None,
        Arc::new(|| 1_000_010),
        frames,
    )
    .unwrap();
    let value = restored.snapshot(None).unwrap();
    assert!(!value.to_string().contains("private answer"));
    assert!(!value.to_string().contains("private message"));
    assert_eq!(value["conversations"].as_array().unwrap().len(), 1);
}
