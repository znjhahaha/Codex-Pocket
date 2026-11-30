use super::*;
use crate::assistant::PermissionMode;

#[test]
fn rc84_permission_mode_coordinator_expansion_and_phone_consent_stay_separate() {
    for mode in [PermissionMode::Ask, PermissionMode::FullAccess] {
        for method in ["item/permissions/requestApproval", "mcpServer/elicitation/request"] {
            let mut f = Fixture::new();
            let mut req = f.req("approval-policy", Role::Coordinator);
            req.settings.permission_mode = mode;
            let mapping = f.executor.start(req).unwrap();
            let params = if method == "mcpServer/elicitation/request" {
                json!({"mode":"form","serverName":"node_repl","message":"Allow app access?",
                    "requestedSchema":{"type":"object","properties":{},"required":[]}})
            } else {
                json!({"itemId":"permission","startedAtMs":0,"cwd":f.root.path(),"permissions":{"network":{"enabled":true}}})
            };
            let projection = f.event(1, json!("native-consent"), method, &mapping, params);
            let ExecutionStatus::Waiting(_, question) = &projection.observations[0].status else { panic!() };
            assert!(f.executor.runtime.answers.is_empty(), "never auto-answer external consent");
            let response = ResponseRequest {operation_id:"approval-policy".into(), command_id:"phone".into(),
                mapping, request_id:question.request_id.clone(), response:HumanResponse::Approval {approved:true}};
            let allowed = method == "mcpServer/elicitation/request" || mode == PermissionMode::FullAccess;
            assert_eq!(f.executor.respond(response).is_ok(), allowed);
            assert_eq!(f.executor.runtime.answers.len(), usize::from(allowed));
        }
    }
}

#[test]
fn permission_mode_native_start_resume_and_turn_follow_current_selection() {
    for role in [Role::Coordinator, Role::Execution] {
        for writes in [false, true] {
            if role == Role::Coordinator && writes { continue; }
            let mut f = Fixture::new();
            let mut previous: Option<NativeMapping> = None;
            for (index, mode) in [PermissionMode::Ask, PermissionMode::FullAccess, PermissionMode::Ask].into_iter().enumerate() {
                let mut req = f.req(&format!("policy-{index}"), role);
                req.writes = writes;
                req.settings.permission_mode = mode;
                if let Some(mapping) = &previous {
                    f.executor.runtime.turns.get_mut(&mapping.thread_id).unwrap().last_mut().unwrap()["status"] = json!("completed");
                    req.thread_id = Some(mapping.thread_id.clone());
                }
                let mapping = if index == 0 { f.executor.start(req.clone()) } else { f.executor.resume(req.clone()) }.unwrap();
                let thread = &f.executor.runtime.calls.iter().rev().find(|(_, method, _)| matches!(method.as_str(), "thread/start" | "thread/resume")).unwrap().2;
                let turn = &f.executor.runtime.calls.iter().rev().find(|(_, method, _)| method == "turn/start").unwrap().2;
                let full = mode == PermissionMode::FullAccess;
                assert_eq!(thread["approvalPolicy"], if full { "never" } else { "on-request" });
                assert_eq!(turn["approvalPolicy"], thread["approvalPolicy"]);
                assert_eq!(thread["sandbox"], if full { "danger-full-access" } else if writes { "workspace-write" } else { "read-only" });
                assert_eq!(turn["sandboxPolicy"]["type"], if full { "dangerFullAccess" } else if writes { "workspaceWrite" } else { "readOnly" });
                if full { assert_eq!(turn["sandboxPolicy"], json!({"type":"dangerFullAccess"})); }
                assert_eq!(thread["approvalsReviewer"], "user");
                assert_eq!(thread["model"], Value::Null, "inherit the configured provider/model");
                assert_eq!(turn["input"][0]["text"], req.prompt);
                for (params, name) in [(thread, "v2/ThreadStartParams"), (turn, "v2/TurnStartParams")] {
                    if index != 0 && name == "v2/ThreadStartParams" { continue; }
                    let native = schema(name);
                    assert!(conforms(params, &native, &native));
                }
                let calls = f.executor.runtime.calls.len();
                assert_eq!(if index == 0 { f.executor.start(req) } else { f.executor.resume(req) }.unwrap(), mapping);
                assert_eq!(f.executor.runtime.calls.len(), calls, "same intent must not replay native effects");
                previous = Some(mapping);
            }
        }
    }
}

#[test]
fn permission_mode_widened_after_a_thread_was_loaded_goes_on_in_that_thread() {
    let turns = |f: &Fixture| f.executor.runtime.calls.iter().filter(|(_, method, _)| method == "turn/start").count();
    let mut f = Fixture::new();
    let first = f.executor.start(f.req("asked", Role::Coordinator)).unwrap();
    f.executor.runtime.turns.get_mut(&first.thread_id).unwrap().last_mut().unwrap()["status"] = json!("completed");
    // A thread that is still loaded answers a resume with the policy of its last turn.
    f.executor.runtime.permission_readback = Some((json!("on-request"), json!("readOnly")));
    let mut req = f.req("widened", Role::Coordinator);
    req.thread_id = Some(first.thread_id.clone());
    req.settings.permission_mode = PermissionMode::FullAccess;
    let mapping = f.executor.resume(req).unwrap();
    assert_eq!(mapping.thread_id, first.thread_id);
    assert_eq!(turns(&f), 2);
    let turn = &f.executor.runtime.calls.iter().rev().find(|(_, method, _)| method == "turn/start").unwrap().2;
    assert_eq!(turn["approvalPolicy"], "never", "the turn itself carries what was selected");
    assert_eq!(turn["sandboxPolicy"], json!({"type":"dangerFullAccess"}));
    // The other way round nothing proves the turn would be held to less: no turn is started.
    f.executor.runtime.turns.get_mut(&first.thread_id).unwrap().last_mut().unwrap()["status"] = json!("completed");
    f.executor.runtime.permission_readback = Some((json!("never"), json!("dangerFullAccess")));
    let mut narrowed = f.req("narrowed", Role::Coordinator);
    narrowed.thread_id = Some(first.thread_id.clone());
    assert!(f.executor.resume(narrowed).is_err());
    assert_eq!(turns(&f), 2);
    // A policy this build does not know is not "stricter".
    f.executor.runtime.permission_readback = Some((json!("on-failure"), json!("readOnly")));
    let mut unknown = f.req("unknown-policy", Role::Coordinator);
    unknown.thread_id = Some(first.thread_id.clone());
    unknown.settings.permission_mode = PermissionMode::FullAccess;
    assert!(f.executor.resume(unknown).is_err());
    assert_eq!(turns(&f), 2);
}

#[test]
fn permission_mode_readback_mismatch_never_starts_a_turn() {
    for (approval, sandbox) in [("on-request", "dangerFullAccess"), ("never", "readOnly")] {
        let mut f = Fixture::new();
        f.executor.runtime.permission_readback = Some((json!(approval), json!(sandbox)));
        let mut req = f.req("mismatch", Role::Coordinator);
        req.settings.permission_mode = PermissionMode::FullAccess;
        assert!(f.executor.start(req).is_err());
        assert!(f.executor.runtime.calls.iter().all(|(_, method, _)| method != "turn/start"));
    }
}

#[test]
fn permission_mode_does_not_expand_task_scope_or_resume_foreign_threads() {
    let mut f = Fixture::new();
    f.executor.policy.grants[0].writable = false;
    let mut req = f.req("no-write-grant", Role::Execution);
    req.settings.permission_mode = PermissionMode::FullAccess;
    assert!(f.executor.start(req.clone()).is_err());
    req.operation_id = "read-task".into();
    req.writes = false;
    let mapping = f.executor.start(req.clone()).unwrap();
    assert!(!f.executor.state.threads[&mapping.thread_id].writes);
    req.operation_id = "foreign-thread".into();
    req.thread_id = Some("not-owned".into());
    assert!(f.executor.resume(req).is_err());
    assert_eq!(f.executor.runtime.calls.iter().filter(|(_, method, _)| method == "turn/start").count(), 1);
}

#[test]
fn permission_mode_unknown_effect_never_replays_under_a_new_policy() {
    let mut f = Fixture::new();
    let mut req = f.req("lost-policy", Role::Coordinator);
    req.settings.permission_mode = PermissionMode::FullAccess;
    f.executor.runtime.lose_method = Some("turn/start".into());
    assert!(f.executor.start(req.clone()).is_err());
    let calls = f.executor.runtime.calls.len();
    req.settings.permission_mode = PermissionMode::Ask;
    assert!(f.executor.start(req).is_err());
    assert_eq!(f.executor.runtime.calls.len(), calls);
}
