use super::*;

#[test]
fn rc75_terminal_items_survive_crash_until_product_ack_and_keep_late_delta_fenced() {
    let mut f = Fixture::new();
    let mapping = f.start("public-crash", Role::Coordinator);
    f.event(1, Value::Null, "item/agentMessage/delta", &mapping,
        json!({"itemId":"z-commentary","delta":"Reading"}));
    let projection = f.event(2, Value::Null, "turn/completed", &mapping,
        json!({"turn":{"id":mapping.turn_id,"status":"completed","items":[
            {"id":"a-final","type":"agentMessage","text":"Finished"},
            {"id":"hidden","type":"reasoning","text":"PRIVATE"},
            {"id":"analysis","type":"agentMessage","channel":"analysis","text":"PRIVATE"}
        ]}}));
    let expected = vec![
        PublicMessage { id:"assistant-item:public-crash:z-commentary".into(), text:"Reading".into() },
        PublicMessage { id:"assistant-item:public-crash:a-final".into(), text:"Finished".into() }
    ];
    assert_eq!(projection.streams.last().unwrap().messages, expected);
    assert!(f.executor.streaming_text().is_empty(), "terminal text is retained, not a running stream");
    let runtime = f.executor.runtime.clone();
    let policy = f.executor.policy.clone();
    drop(f.executor);
    f.executor = HostExecutor::open(&f.root.path().join("adapter.db"), runtime, policy).unwrap();
    assert_eq!(f.executor.retained_streams()[0].messages, expected);
    assert!(f.event(3, Value::Null, "item/agentMessage/delta", &mapping,
        json!({"itemId":"late","delta":"LATE"})).streams.is_empty());
    f.executor.acknowledge_streams(&["public-crash".into()]).unwrap();
    assert!(f.executor.retained_streams().is_empty());
    assert!(f.event(4, Value::Null, "item/agentMessage/delta", &mapping,
        json!({"itemId":"late","delta":"LATE"})).streams.is_empty());
    assert!(f.executor.state.streaming_stopped.contains("public-crash"));
}

#[test]
fn rc75_only_public_assistant_messages_are_projected_and_payload_is_bounded() {
    let mut f = Fixture::new();
    let mapping = f.start("filtered", Role::Coordinator);
    for (sequence, method, value) in [
        (1, "item/reasoning/textDelta", json!({"itemId":"reason","delta":"PRIVATE"})),
        (2, "item/completed", json!({"item":{"type":"reasoning","id":"reason","text":"PRIVATE"}})),
        (3, "item/agentMessage/delta", json!({"itemId":"analysis","channel":"analysis","delta":"PRIVATE"})),
        (4, "item/completed", json!({"item":{"type":"agentMessage","id":"user","role":"user","text":"PRIVATE"}})),
        (5, "item/completed", json!({"item":{"type":"agentMessage","id":"tool","channel":"analysis","text":"PRIVATE"}})),
    ] {
        assert!(f.event(sequence, Value::Null, method, &mapping, value).streams.is_empty());
    }
    for sequence in 6..116 {
        f.event(sequence, Value::Null, "item/agentMessage/delta", &mapping,
            json!({"itemId":format!("public-{sequence}"),"delta":"字".repeat(500)}));
    }
    let observation = &f.executor.streaming_text()[0];
    assert!(observation.messages.len() <= 512);
    assert!(observation.messages.iter().all(|m| m.text.len() <= 65536));
    assert!(observation.messages.iter().map(|m| m.text.len()).sum::<usize>() <= 1024 * 1024);
    assert!(!observation.text.contains("PRIVATE"));
    assert!(observation.text.len() <= 65536);
}
