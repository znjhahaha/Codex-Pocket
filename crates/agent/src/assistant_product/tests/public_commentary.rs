use super::*;

#[tokio::test]
async fn rc83_tool_activity_reaches_stream_snapshot_and_retained_history_without_replay() {
    let mut f = Fixture::new(false).await;
    let snapshot = f.send("activity-browser").await;
    let op = Fixture::op(&snapshot, "Coordinator");
    let mapping = Fixture::mapping(&op);
    let mut frames = f.actor.as_ref().unwrap().subscribe_stream();
    f.io.emit(Value::Null, "item/started", &mapping, json!({"item":{
        "id":"chrome","type":"mcpToolCall","server":"cua_repl","tool":"js","status":"inProgress",
        "arguments":{"title":"读取 Chrome 窗口"}}}));
    let live = f.read().await;
    assert_eq!(Fixture::op(&live, "Coordinator")["activity"][0]["status"], "running");
    let sent = drain(&mut frames);
    let frame = sent.iter().find(|f| f["kind"] == "coordinator_activity").unwrap();
    assert_eq!(frame["conversationId"], live["conversationId"]);
    assert_eq!(frame["operationId"], op["id"]);
    assert_eq!(frame["activity"][0]["label"], "读取 Chrome 窗口");
    f.io.emit(Value::Null, "item/completed", &mapping, json!({"item":{
        "id":"chrome","type":"mcpToolCall","server":"cua_repl","tool":"js","status":"completed",
        "result":{"content":[{"type":"text","text":"Computer Use app approval timed out"}]}}}));
    f.io.complete(&mapping, "电脑上的应用授权没有完成。");
    let finished = f.read().await;
    let activity = Fixture::op(&finished, "Coordinator")["activity"].clone();
    assert_eq!(activity[0]["status"], "failed");
    assert!(activity[0]["detail"].as_str().unwrap().contains("授权等待超时"));
    f.stop().await;
    let retained = retained::snapshot(&f.root.path().join("assistant"), &json!({})).unwrap();
    assert_eq!(Fixture::op(&retained, "Coordinator")["activity"], activity);
    f.start().await;
    assert_eq!(Fixture::op(&f.read().await, "Coordinator")["activity"], activity);
    assert_eq!(f.io.count("turn/start"), 1);
    f.stop().await;
}

pub(super) fn finish_items(io: &Fake, mapping: &NativeMapping, items: Value) {
    let turn = json!({"id":mapping.turn_id,"status":"completed","items":items});
    *io.0.lock().unwrap().turns.get_mut(&mapping.thread_id).unwrap()
        .iter_mut().find(|t| t["id"] == mapping.turn_id).unwrap() = turn.clone();
    io.emit(Value::Null, "turn/completed", mapping, json!({"turn":turn}));
}

fn messages(snapshot: &Value, op: &Value) -> Vec<Value> {
    snapshot["messages"].as_array().unwrap().iter()
        .filter(|m| m["operationId"] == op["id"] && m["role"] == "Assistant")
        .map(|m| json!({"id":m["id"],"text":m["text"]})).collect()
}

#[tokio::test]
async fn rc75_commentary_reaches_phone_before_synchronous_tool_returns() {
    let mut f = Fixture::new(false).await;
    let snapshot = f.send("commentary-before-work").await;
    let op = Fixture::op(&snapshot, "Coordinator");
    let mapping = Fixture::mapping(&op);
    let mut frames = f.actor.as_ref().unwrap().subscribe_stream();
    let gate = Arc::new(RequestGate::default());
    f.io.0.lock().unwrap().request_gate = Some(("thread/list".into(), gate.clone()));
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping,
        json!({"itemId":"commentary","delta":"我先查看当前会话。"}));
    f.io.tool(json!(7501), &mapping, "lookup", "assistant_list_sessions", json!({"limit":5}));
    let actor = f.actor.as_ref().unwrap().clone();
    let read = tokio::spawn(async move { actor.request("assistant/read", json!({}), "read-work".into(), None).await });
    let entered = tokio::time::timeout(Duration::from_secs(3), async {
        while !gate.entered.load(Ordering::Acquire) { tokio::time::sleep(Duration::from_millis(5)).await; }
    }).await;
    let during = drain(&mut frames);
    let retained = retained::snapshot(&f.root.path().join("assistant"), &json!({})).unwrap();
    gate.release();
    read.await.unwrap().unwrap();
    f.stop().await;
    entered.unwrap();
    let expected = json!([{"id":format!("assistant-item:{}:commentary", op["id"].as_str().unwrap()),"text":"我先查看当前会话。"}]);
    assert!(during.iter().any(|frame| frame["kind"] == "coordinator_delta" && frame["messages"] == expected),
        "Public commentary must arrive while the synchronous tool is still blocked: {during:?}");
    assert_eq!(json!(messages(&retained, &op)), expected);
}

#[tokio::test]
async fn rc75_public_items_stay_ordered_across_completion_and_restart_without_aggregate_copy() {
    let mut f = Fixture::new(false).await;
    let snapshot = f.send("public-items").await;
    let op = Fixture::op(&snapshot, "Coordinator");
    let mapping = Fixture::mapping(&op);
    let id = op["id"].as_str().unwrap();
    let mut frames = f.actor.as_ref().unwrap().subscribe_stream();
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"z-commentary","delta":"先读项目说明。"}));
    let first = f.read().await;
    assert_eq!(messages(&first, &op), vec![json!({"id":format!("assistant-item:{id}:z-commentary"),"text":"先读项目说明。"})]);
    f.io.emit(Value::Null, "item/reasoning/textDelta", &mapping, json!({"itemId":"private","delta":"PRIVATE-REASONING"}));
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"a-final","delta":"手机连接"}));
    f.read().await;
    f.at(1_001_000);
    finish_items(&f.io, &mapping, json!([
        {"type":"agentMessage","id":"z-commentary","phase":"commentary","text":"先读项目说明。"},
        {"type":"reasoning","id":"private","text":"PRIVATE-REASONING"},
        {"type":"agentMessage","id":"analysis","channel":"analysis","text":"PRIVATE-ANALYSIS"},
        {"type":"agentMessage","id":"a-final","phase":"final_answer","text":"手机连接电脑上的助手。"}
    ]));
    let finished = f.read().await;
    let expected = vec![
        json!({"id":format!("assistant-item:{id}:z-commentary"),"text":"先读项目说明。"}),
        json!({"id":format!("assistant-item:{id}:a-final"),"text":"手机连接电脑上的助手。"})
    ];
    assert_eq!(messages(&finished, &op), expected);
    let first_row = first["messages"].as_array().unwrap().iter().find(|m| m["id"] == expected[0]["id"]).unwrap();
    let finished_row = finished["messages"].as_array().unwrap().iter().find(|m| m["id"] == expected[0]["id"]).unwrap();
    assert_eq!(finished_row["sequence"], first_row["sequence"]);
    assert_eq!(finished_row["atMs"], first_row["atMs"]);
    let page = f.call("assistant/read", json!({"limit":1}), "final-page", false).await.unwrap();
    assert_eq!(page["conversationPage"]["messages"][0]["id"], expected[1]["id"]);
    let previous = f.call("assistant/read", json!({"limit":1,"before":page["conversationPage"]["nextBefore"]}), "commentary-page", false).await.unwrap();
    assert_eq!(previous["conversationPage"]["messages"][0]["id"], expected[0]["id"]);
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"a-final","delta":"LATE-DELTA"}));
    assert_eq!(messages(&f.read().await, &op), expected);
    let seen = drain(&mut frames);
    let done = seen.iter().position(|frame| frame["kind"] == "coordinator_done").unwrap();
    assert_eq!(seen.iter().filter(|frame| frame["kind"] == "coordinator_done").count(), 1);
    assert_eq!(seen[..done].iter().rev().find(|frame| frame["kind"] == "coordinator_delta").unwrap()["messages"], json!(expected));
    assert!(!serde_json::to_string(&seen).unwrap().contains("PRIVATE-"));
    assert!(!finished.to_string().contains("PRIVATE-"));
    f.stop().await;
    assert_eq!(messages(&retained::snapshot(&f.root.path().join("assistant"), &json!({})).unwrap(), &op), expected);
    f.start().await;
    assert_eq!(messages(&f.read().await, &op), expected);
    assert_eq!(f.io.count("turn/start"), 1);
    f.stop().await;
}

#[tokio::test]
async fn rc75_final_only_completed_item_is_retained_after_commentary_and_stop_rejects_late_text() {
    let mut f = Fixture::new(false).await;
    let s = f.send("final-only").await;
    let op = Fixture::op(&s, "Coordinator");
    let mapping = Fixture::mapping(&op);
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"commentary","delta":"Reading now"}));
    f.read().await;
    finish_items(&f.io, &mapping, json!([{"type":"agentMessage","id":"final","text":"Read complete"}]));
    let done = messages(&f.read().await, &op);
    assert_eq!(done.len(), 2);
    assert_eq!(done[0]["text"], "Reading now");
    assert_eq!(done[1]["text"], "Read complete");
    let s = f.send("stop-next").await;
    let op = s["operations"].as_array().unwrap().iter()
        .find(|op| op["id"] == s["activeCoordinatorOperationId"]).unwrap().clone();
    let mapping = Fixture::mapping(&op);
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"commentary","delta":"Visible before stop"}));
    let before = messages(&f.read().await, &op);
    let mut frames = f.actor.as_ref().unwrap().subscribe_stream();
    // A stop intent fences publication even before native interruption is verified.
    f.io.0.lock().unwrap().ignore_interrupt = true;
    f.call("assistant/v2/conversation/interrupt", json!({"conversationId":s["conversationId"],"operationId":op["id"]}), "stop", false).await.unwrap();
    f.io.emit(Value::Null, "item/agentMessage/delta", &mapping, json!({"itemId":"late","delta":"LATE-STOP"}));
    assert_eq!(messages(&f.read().await, &op), before);
    f.io.emit(Value::Null, "turn/completed", &mapping,
        json!({"turn":{"id":mapping.turn_id,"status":"interrupted","items":[]}}));
    assert_eq!(messages(&f.read().await, &op), before);
    assert!(!serde_json::to_string(&drain(&mut frames)).unwrap().contains("LATE-STOP"));
    f.stop().await;
    f.start().await;
    assert_eq!(messages(&f.read().await, &op), before);
    f.stop().await;
}
