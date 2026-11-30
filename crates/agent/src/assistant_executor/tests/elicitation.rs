use super::*;

fn approval() -> Value {
    json!({"mode":"form","serverName":"node_repl","message":"允许访问 Chrome？",
        "requestedSchema":{"type":"object","properties":{},"required":[]},
        "_meta":{"codex_approval_kind":"mcp_tool_call","connector_id":"computer-use","tool_name":"get_app","tool_params":{}}})
}

#[test]
fn rc84_mcp_app_approval_is_answered_on_phone_with_original_identity() {
    for approved in [true, false] {
        let mut f = Fixture::new();
        let mapping = f.start("browser", Role::Coordinator);
        let p = f.event(1, json!("native-app-consent"), "mcpServer/elicitation/request", &mapping, approval());
        let ExecutionStatus::Waiting(_, q) = &p.observations[0].status else { panic!() };
        assert!(f.executor.runtime.answers.is_empty());
        let request = ResponseRequest { operation_id:"browser".into(), command_id:"phone-consent".into(),
            mapping, request_id:q.request_id.clone(), response:HumanResponse::Approval { approved } };
        f.executor.respond(request.clone()).unwrap();
        f.executor.respond(request).unwrap();
        assert_eq!(f.executor.runtime.answers, vec![(json!("native-app-consent"),
            if approved { json!({"action":"accept","content":{}}) } else { json!({"action":"decline"}) })]);
    }
}

#[test]
fn rc84_mcp_app_approval_pending_snapshot_survives_reopen_without_auto_answer() {
    let mut f = Fixture::new();
    let mapping = f.start("browser", Role::Coordinator);
    let mut params = approval();
    params["threadId"] = json!(mapping.thread_id);
    params["turnId"] = Value::Null;
    let event = RuntimeEvent { sequence:0, message:json!({"id":71,"method":"mcpServer/elicitation/request","params":params}) };
    let runtime=f.executor.runtime.clone();let policy=f.executor.policy.clone();
    drop(f.executor);
    f.executor=HostExecutor::open(&f.root.path().join("adapter.db"),runtime,policy).unwrap();
    let projection=f.executor.ingest("host-1",event).unwrap();
    assert_eq!(projection.observations.len(),1);
    assert_eq!(f.executor.pending_requests()[0].native_id,json!(71));
    assert!(f.executor.runtime.answers.is_empty());
}

#[test]
fn rc84_mcp_consent_never_converts_login_fields_or_foreign_turns_to_approvals() {
    let mut f=Fixture::new();let mapping=f.start("browser",Role::Coordinator);
    for mutation in [json!({"type":"object","properties":{"password":{"type":"string"}},"required":["password"]}),
        json!({"type":"object","properties":{},"required":["missing"]})] {
        let mut p=approval();p["requestedSchema"]=mutation;
        assert!(!protocol::is_simple_mcp_approval(&p));
    }
    let mut foreign=mapping;foreign.thread_id="someone-else".into();
    assert!(f.event(1,json!(7),"mcpServer/elicitation/request",&foreign,approval()).observations.is_empty());
    assert!(f.executor.pending_requests().is_empty());
    assert!(f.executor.runtime.answers.is_empty());
}

#[test]
fn rc84_lost_mcp_consent_receipt_is_not_replayed() {
    let mut f=Fixture::new();let mapping=f.start("browser",Role::Coordinator);
    let p=f.event(1,json!(9),"mcpServer/elicitation/request",&mapping,approval());
    let ExecutionStatus::Waiting(_,q)=&p.observations[0].status else {panic!()};
    let request=ResponseRequest {operation_id:"browser".into(),command_id:"phone".into(),mapping,
        request_id:q.request_id.clone(),response:HumanResponse::Approval {approved:false}};
    f.executor.runtime.lose_answer=true;
    assert!(f.executor.respond(request.clone()).is_err());
    assert!(f.executor.respond(request).is_err());
    assert_eq!(f.executor.runtime.answers.len(),1);
}
