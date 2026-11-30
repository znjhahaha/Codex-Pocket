use super::*;

#[test]
fn permission_mode_full_access_coordinator_unknown_stays_unresolved_after_restart() {
    let mut f = Fixture::new();
    let settings = f.service.settings().updated(&serde_json::json!({"patch":{"permission_mode":"full_access"}})).unwrap();
    f.service.update_settings("permissions", settings, 0).unwrap();
    let op = f.submit();
    f.observe(&op, ExecutionStatus::Unknown, "lost", 1);
    // The policy at dispatch matters even after the user switches back to ask.
    f.service.update_settings("ask-again", Settings::default(), 2).unwrap();
    let Fixture { root, service } = f;
    let native = service.executor.clone();
    let requests = native.requests.len();
    drop(service);
    let mut service = AssistantService::open(&root.path().join("service.db"), "pc", "profile", "host-2", native).unwrap();
    service.release_ended_resources(&["host-1".to_string()].into()).unwrap();
    assert!(service.ended_read_only_unknowns().is_empty());
    assert!(service.abandon_ended_unknown(&op.id, 3).is_err());
    service.tick(4).unwrap();
    assert_eq!(service.state.operations[&op.id].phase, OperationPhase::Unknown);
    assert_eq!(service.executor.requests.len(), requests);
}

#[test]
fn permission_mode_service_prompt_and_requests_keep_task_scope() {
    let mut f = Fixture::new();
    f.service.update_settings("permissions", Settings {permission_mode: PermissionMode::FullAccess, ..Settings::default()}, 0).unwrap();
    let op = f.submit();
    let request = f.service.executor.requests.last().unwrap();
    assert_eq!(request.settings.permission_mode, PermissionMode::FullAccess);
    assert!(request.instructions.contains("simple native commands"));
    assert!(!request.instructions.contains("Use only registered assistant tools; do not run commands"));
    assert!(request.instructions.contains("external app consent"));
    assert!(request.instructions.contains("Task scope"));
    f.observe(&op, ExecutionStatus::Completed(op.mapping.clone().unwrap(), "Done".into()), "done", 1);
    let task = f.task("read-only-task", false);
    f.service.tick(2).unwrap();
    let request = f.service.executor.requests.iter().find(|r| r.role == Role::Execution).unwrap();
    assert_eq!(request.settings.permission_mode, PermissionMode::FullAccess);
    assert!(!request.writes);
    assert_eq!(request.directory.as_ref(), Some(&task.directory));
    assert!(request.instructions.contains("Project writes are not authorized"));
    assert!(!request.instructions.contains("Ask the human for approvals."));
}

#[test]
fn permission_mode_narrowed_conversation_goes_on_in_a_fresh_thread() {
    let mut f = Fixture::new();
    f.service.update_settings("full", Settings {permission_mode: PermissionMode::FullAccess, ..Settings::default()}, 0).unwrap();
    let first = f.submit();
    let thread = first.mapping.clone().unwrap().thread_id;
    f.observe(&first, ExecutionStatus::Completed(first.mapping.clone().unwrap(), "Done".into()), "done", 1);
    // Allowed more, the same conversation keeps its thread.
    f.service.submit("phone-2", "Second", vec![f.root.path().join("work")], 2).unwrap();
    f.service.tick(3).unwrap();
    let second = f.op(Role::Coordinator);
    assert_eq!(f.service.executor.requests.last().unwrap().thread_id.as_deref(), Some(thread.as_str()));
    f.observe(&second, ExecutionStatus::Completed(second.mapping.clone().unwrap(), "Done".into()), "done-2", 4);
    // Asked to be asked again, it does not resume a thread that ran with full access.
    f.service.update_settings("ask", Settings::default(), 5).unwrap();
    f.service.submit("phone-3", "Third", vec![f.root.path().join("work")], 6).unwrap();
    f.service.tick(7).unwrap();
    let request = f.service.executor.requests.last().unwrap();
    assert_eq!(request.settings.permission_mode, PermissionMode::Ask);
    assert!(request.thread_id.is_none(), "a fresh thread, held to the stricter policy from its start");
    let third = f.op(Role::Coordinator);
    assert_ne!(third.mapping.clone().unwrap().thread_id, thread);
    f.observe(&third, ExecutionStatus::Completed(third.mapping.clone().unwrap(), "Done".into()), "done-3", 8);
    // And from then on it stays in that thread.
    f.service.submit("phone-4", "Fourth", vec![f.root.path().join("work")], 9).unwrap();
    f.service.tick(10).unwrap();
    assert_eq!(f.service.executor.requests.last().unwrap().thread_id, third.mapping.map(|m| m.thread_id));
}
