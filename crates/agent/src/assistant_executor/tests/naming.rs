use super::*;

fn name_calls(f: &Fixture) -> Vec<(Value, Value)> {
    f.executor
        .runtime
        .calls
        .iter()
        .filter(|(_, method, _)| method == "thread/name/set")
        .map(|(id, _, params)| (id.clone(), params.clone()))
        .collect()
}

#[test]
fn naming_new_unnamed_execution_uses_real_name_and_never_changes_turn_or_permissions() {
    for name in [Value::Null, json!("")] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        f.executor
            .runtime
            .thread_names
            .insert(m.thread_id.clone(), name);
        f.executor.replace_directory_grants(vec![]).unwrap();
        let before = serde_json::to_value(&f.executor.state).unwrap();
        let turns = f.executor.runtime.turns.clone();
        let calls = f.executor.runtime.calls.len();
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "项目概览报告")
            .unwrap();
        assert_eq!(
            f.executor.runtime.thread_names[&m.thread_id],
            "项目概览报告"
        );
        assert_eq!(name_calls(&f).len(), 1);
        assert_eq!(f.executor.runtime.calls[calls].1, "thread/read");
        assert_eq!(
            f.executor.runtime.calls[calls].2,
            json!({"threadId":m.thread_id,"includeTurns":false})
        );
        assert_eq!(f.executor.runtime.calls.len(), calls + 2);
        assert_eq!(f.executor.runtime.turns, turns);
        assert!(f.executor.policy.grants.is_empty());
        let after = serde_json::to_value(&f.executor.state).unwrap();
        for field in ["operations", "threads", "effects", "answers", "generation"] {
            assert_eq!(after[field], before[field], "{field}");
        }
        let mut f = generation_reopen(f, "host-1");
        f.executor
            .runtime
            .thread_names
            .insert(m.thread_id.clone(), json!("用户后来修改"));
        let calls = f.executor.runtime.calls.len();
        f.executor.runtime.online = false;
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "另一个标题")
            .unwrap();
        assert_eq!(f.executor.runtime.calls.len(), calls);
        assert_eq!(
            f.executor.runtime.thread_names[&m.thread_id],
            "用户后来修改"
        );
    }
}

#[test]
fn naming_preserves_any_nonempty_native_name_and_remembers_completion_after_restart() {
    for name in ["用户命名", "thread", " "] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        f.executor
            .runtime
            .thread_names
            .insert(m.thread_id.clone(), json!(name));
        f.executor.runtime.unsupported_method = Some("thread/name/set".into());
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "任务标题")
            .unwrap();
        assert!(name_calls(&f).is_empty());
        assert_eq!(f.executor.runtime.thread_names[&m.thread_id], name);
        let mut f = generation_reopen(f, "host-1");
        f.executor.runtime.thread_names.remove(&m.thread_id);
        let calls = f.executor.runtime.calls.len();
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "不要重新命名")
            .unwrap();
        assert_eq!(f.executor.runtime.calls.len(), calls);
    }
}

#[test]
fn naming_rejects_coordinator_and_foreign_threads_without_even_reading_them() {
    let mut f = Fixture::new();
    let lead = f.start("lead", Role::Coordinator);
    let before = f.executor.runtime.calls.len();
    for thread in [&lead.thread_id, "unmanaged-thread"] {
        assert!(f.executor.name_thread_if_unnamed(thread, "标题").is_err());
    }
    assert_eq!(f.executor.runtime.calls.len(), before);
}

#[test]
fn naming_requires_exact_thread_identity_and_explicit_name_field_never_preview() {
    for defect in ["id", "missing_name", "number", "object", "missing_thread"] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        let mut response = json!({"thread":{"id":m.thread_id,"name":null,"preview":""}});
        match defect {
            "id" => response["thread"]["id"] = json!("foreign-thread"),
            "missing_name" => {
                response["thread"].as_object_mut().unwrap().remove("name");
            }
            "number" => response["thread"]["name"] = json!(0),
            "object" => response["thread"]["name"] = json!({}),
            _ => response = json!({}),
        }
        f.executor.runtime.thread_read = Some(response);
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "标题")
                .is_err(),
            "{defect}"
        );
        assert!(name_calls(&f).is_empty(), "{defect}");
        f.executor.runtime.thread_read = None;
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .unwrap();
        assert_eq!(name_calls(&f).len(), 1);
    }
}

#[test]
fn naming_capability_or_read_failure_is_retryable_without_global_start_requirement() {
    for method in ["thread/read", "thread/name/set"] {
        let mut f = Fixture::new();
        f.executor.runtime.unsupported_method = Some(method.into());
        let m = f.start("job", Role::Execution);
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "标题")
                .is_err()
        );
        assert!(name_calls(&f).is_empty());
        f.executor.runtime.unsupported_method = None;
        f.executor.runtime.lose_method = Some("thread/read".into());
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "标题")
                .is_err()
        );
        assert!(name_calls(&f).is_empty());
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .unwrap();
        assert_eq!(name_calls(&f).len(), 1);
    }
}

#[test]
fn naming_old_generation_execution_without_live_turn_or_directory_grant_can_be_named() {
    let mut f = Fixture::new();
    let m = f.start("old-job", Role::Execution);
    f.executor.runtime.turns.clear();
    f.executor
        .state
        .threads
        .get_mut(&m.thread_id)
        .unwrap()
        .current_operation = None;
    f.executor.replace_directory_grants(vec![]).unwrap();
    f.executor.save().unwrap();
    let mut f = generation_reopen(f, "host-2");
    let calls = f.executor.runtime.calls.len();
    f.executor
        .name_thread_if_unnamed(&m.thread_id, "旧任务标题")
        .unwrap();
    assert_eq!(name_calls(&f).len(), 1);
    assert!(
        f.executor.runtime.calls[calls..]
            .iter()
            .all(|(_, method, _)| matches!(method.as_str(), "thread/read" | "thread/name/set"))
    );
    assert_eq!(f.executor.state.generation, "host-1");
    assert_eq!(f.executor.state.threads[&m.thread_id].generation, "host-1");
    assert!(f.executor.policy.grants.is_empty());
}

#[test]
fn naming_lost_reply_reconciles_original_receipt_after_restart_without_resubmission() {
    for generation in ["host-1", "host-2"] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        f.executor.runtime.lose_method = Some("thread/name/set".into());
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "最初标题")
                .is_err()
        );
        let id = name_calls(&f)[0].0.clone();
        f.executor.runtime.thread_names.remove(&m.thread_id);
        let mut f = generation_reopen(f, generation);
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "不同标题")
            .unwrap();
        assert_eq!(
            name_calls(&f),
            vec![(
                id.clone(),
                json!({"threadId":m.thread_id,"name":"最初标题"})
            )]
        );
        assert!(f.executor.runtime.receipt_queries.contains(&id));
        if generation == "host-2" {
            assert_eq!(
                f.executor.runtime.historical_receipt_queries,
                vec![(id.clone(), "host-1".into())]
            );
        }
        let calls = f.executor.runtime.calls.len();
        let receipts = f.executor.runtime.receipt_queries.len();
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "不同标题")
            .unwrap();
        assert_eq!(f.executor.runtime.calls.len(), calls);
        assert_eq!(f.executor.runtime.receipt_queries.len(), receipts);
    }
}

#[test]
fn naming_unknown_or_rejected_receipt_keeps_original_identity_and_never_replays() {
    for state in [
        "unknown",
        "missing",
        "submitted",
        "rejected",
        "wrong_generation",
        "wrong_id",
        "invalid_result",
    ] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        f.executor.runtime.lose_method = Some("thread/name/set".into());
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "最初标题")
                .is_err()
        );
        let id = name_calls(&f)[0].0.clone();
        let receipt = f
            .executor
            .runtime
            .receipts
            .get_mut(&native_key(&id).unwrap())
            .unwrap();
        match state {
            "rejected" => receipt.response = Some(json!({"id":id,"error":{"code":-1}})),
            "wrong_generation" => receipt.generation = "foreign".into(),
            "wrong_id" => receipt.response = Some(json!({"id":"foreign","result":{}})),
            "invalid_result" => receipt.response = Some(json!({"id":id,"result":null})),
            _ => {
                receipt.state = state.into();
                receipt.response = None;
            }
        }
        f.executor.runtime.thread_names.remove(&m.thread_id);
        let mut f = generation_reopen(f, "host-2");
        for _ in 0..2 {
            assert!(
                f.executor
                    .name_thread_if_unnamed(&m.thread_id, "另一个标题")
                    .is_err(),
                "{state}"
            );
            assert_eq!(name_calls(&f).len(), 1, "{state}");
            assert_eq!(f.executor.runtime.receipt_queries.last(), Some(&id));
        }
        f.executor
            .runtime
            .thread_names
            .insert(m.thread_id.clone(), json!("用户已命名"));
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "另一个标题")
            .unwrap();
        assert_eq!(name_calls(&f).len(), 1);
        assert_eq!(f.executor.runtime.thread_names[&m.thread_id], "用户已命名");
    }
}

#[test]
fn naming_failed_intent_save_never_submits_and_retries_after_storage_recovers() {
    let mut f = Fixture::new();
    let m = f.start("job", Role::Execution);
    f.executor.db.execute_batch("CREATE TRIGGER fail_name BEFORE UPDATE ON assistant_executor_state BEGIN SELECT RAISE(FAIL,'save failed'); END").unwrap();
    assert!(
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .is_err()
    );
    assert!(name_calls(&f).is_empty());
    f.executor
        .db
        .execute_batch("DROP TRIGGER fail_name")
        .unwrap();
    f.executor
        .name_thread_if_unnamed(&m.thread_id, "标题")
        .unwrap();
    assert_eq!(name_calls(&f).len(), 1);
}

#[test]
fn naming_native_rejection_is_metadata_failure_and_never_restarts_or_resubmits() {
    let mut f = Fixture::new();
    let m = f.start("job", Role::Execution);
    let operations = serde_json::to_value(&f.executor.state.operations).unwrap();
    let turns = f.executor.runtime.turns.clone();
    f.executor.runtime.reject_name = true;
    assert!(
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .is_err()
    );
    let mut f = generation_reopen(f, "host-1");
    f.executor.runtime.reject_name = false;
    assert!(
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "另一个标题")
            .is_err()
    );
    assert_eq!(name_calls(&f).len(), 1);
    assert_eq!(
        serde_json::to_value(&f.executor.state.operations).unwrap(),
        operations
    );
    assert_eq!(f.executor.runtime.turns, turns);
    assert_eq!(
        f.executor
            .runtime
            .calls
            .iter()
            .filter(|(_, method, _)| method == "turn/start")
            .count(),
        1
    );
}

#[test]
fn naming_completion_save_failure_keeps_pending_receipt_and_reconciles_without_replay() {
    let mut f = Fixture::new();
    let m = f.start("job", Role::Execution);
    // Fail the second journal update: native accepted, local completion missing.
    f.executor
        .db
        .execute_batch(&format!(
            "CREATE TRIGGER fail_name_complete BEFORE UPDATE ON assistant_executor_state \
         WHEN json_extract(NEW.data, '$.thread_names.\"{}\".complete') = 1 \
         BEGIN SELECT RAISE(FAIL,'completion save failed'); END",
            m.thread_id
        ))
        .unwrap();
    assert!(
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .is_err()
    );
    assert_eq!(name_calls(&f).len(), 1);
    assert!(
        f.executor
            .name_thread_if_unnamed(&m.thread_id, "标题")
            .is_err()
    );
    f.executor
        .db
        .execute_batch("DROP TRIGGER fail_name_complete")
        .unwrap();
    let mut f = generation_reopen(f, "host-1");
    f.executor
        .name_thread_if_unnamed(&m.thread_id, "标题")
        .unwrap();
    assert_eq!(name_calls(&f).len(), 1);
}

#[test]
fn naming_checks_live_host_before_dispatch_and_never_uses_a_read_from_another_generation() {
    for defect in ["offline", "profile", "reconciliation", "read_race"] {
        let mut f = Fixture::new();
        let m = f.start("job", Role::Execution);
        match defect {
            "offline" => f.executor.runtime.online = false,
            "profile" => f.executor.state.runtime_id = "foreign".into(),
            "reconciliation" => f.executor.runtime.reconciliation_required = true,
            _ => f.executor.runtime.generation_after_thread_read = Some("host-2".into()),
        }
        assert!(
            f.executor
                .name_thread_if_unnamed(&m.thread_id, "标题")
                .is_err(),
            "{defect}"
        );
        assert!(name_calls(&f).is_empty(), "{defect}");
    }
}

#[test]
fn naming_legacy_state_defaults_to_unprocessed_and_shared_executor_forwards() {
    let mut f = Fixture::new();
    let m = f.start("job", Role::Execution);
    let mut legacy = serde_json::to_value(&f.executor.state).unwrap();
    legacy.as_object_mut().unwrap().remove("thread_names");
    f.executor.state = serde_json::from_value(legacy).unwrap();
    assert!(f.executor.state.thread_names.is_empty());
    f.executor.save().unwrap();
    let f = generation_reopen(f, "host-1");
    let Fixture { root, executor } = f;
    let mut shared = SharedHostExecutor::new(executor);
    shared
        .name_thread_if_unnamed(&m.thread_id, "旧任务标题")
        .unwrap();
    let db = Connection::open(root.path().join("adapter.db")).unwrap();
    let saved: String = db
        .query_row("SELECT data FROM assistant_executor_state", [], |r| {
            r.get(0)
        })
        .unwrap();
    let saved: Value = serde_json::from_str(&saved).unwrap();
    assert_eq!(saved["thread_names"][&m.thread_id]["complete"], true);
    assert_eq!(
        saved["thread_names"][&m.thread_id]["attempt"]["name"],
        "旧任务标题"
    );
}

#[test]
fn naming_completion_survives_explicit_job_continuation_on_the_same_thread() {
    let mut f = Fixture::new();
    let m = f.start("first-job", Role::Execution);
    f.executor
        .name_thread_if_unnamed(&m.thread_id, "最早任务标题")
        .unwrap();
    f.executor.runtime.turns.get_mut(&m.thread_id).unwrap()[0]["status"] = json!("completed");
    let mut request = f.req("continued-job", Role::Execution);
    request.thread_id = Some(m.thread_id.clone());
    f.executor.resume(request).unwrap();
    let calls = f.executor.runtime.calls.len();
    f.executor
        .name_thread_if_unnamed(&m.thread_id, "续接任务标题")
        .unwrap();
    assert_eq!(f.executor.runtime.calls.len(), calls);
    assert_eq!(name_calls(&f).len(), 1);
    assert_eq!(
        f.executor.runtime.thread_names[&m.thread_id],
        "最早任务标题"
    );
}
