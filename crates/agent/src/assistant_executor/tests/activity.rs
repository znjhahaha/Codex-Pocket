use super::*;

#[test]
fn rc84_disconnected_computer_use_pipe_is_failed_not_an_approval_timeout() {
    let mut f=Fixture::new();f.start("browser",Role::Coordinator);
    f.executor.observe_activity("browser",&json!({"id":"pipe","type":"mcpToolCall","server":"cua_repl","tool":"js",
        "status":"completed","result":{"content":[{"type":"text","text":"Computer Use native pipe is unavailable: os error 2"}]}}),Some(false),100);
    let activity=f.executor.activity("browser");
    assert_eq!(activity[0].status,"failed");
    assert!(activity[0].detail.as_ref().unwrap().contains("控制通道已断开"));
    assert!(!activity[0].detail.as_ref().unwrap().contains("授权"));
}

#[test]
fn rc83_coordinator_tool_activity_survives_timeout_restart_and_late_start() {
    let mut f = Fixture::new();
    let mapping = f.start("browser", Role::Coordinator);
    f.event(1, Value::Null, "item/started", &mapping, json!({"item":{
        "id":"chrome","type":"mcpToolCall","server":"cua_repl","tool":"js","status":"inProgress",
        "arguments":{"title":"读取 Chrome 窗口","code":"PRIVATE-CODE"}}}));
    let running = f.executor.activity("browser");
    assert_eq!(running.len(), 1);
    assert_eq!(running[0].kind, "browser");
    assert_eq!(running[0].label, "读取 Chrome 窗口");
    assert_eq!(running[0].status, "running");
    assert!(running[0].started_at_ms.is_some());
    assert!(running[0].detail.as_ref().unwrap().contains("授权"));
    f.event(2, Value::Null, "item/completed", &mapping, json!({"item":{
        "id":"chrome","type":"mcpToolCall","server":"cua_repl","tool":"js","status":"completed",
        "durationMs":300843,"result":{"content":[{"type":"text","text":"Computer Use app approval timed out"}]}}}));
    let failed = f.executor.activity("browser");
    assert_eq!(failed[0].status, "failed");
    assert_eq!(failed[0].label, running[0].label);
    assert_eq!(failed[0].started_at_ms, running[0].started_at_ms);
    assert!(failed[0].detail.as_ref().unwrap().contains("授权等待超时"));
    assert!(!serde_json::to_string(&failed).unwrap().contains("PRIVATE-CODE"));
    f.event(3, Value::Null, "turn/completed", &mapping, json!({"turn":{
        "id":mapping.turn_id,"status":"completed","items":[]}}));
    f.event(4, Value::Null, "item/started", &mapping, json!({"item":{
        "id":"late","type":"commandExecution","command":"late"}}));
    assert_eq!(f.executor.activity("browser"), failed, "a successful reply is not a successful tool");
    let runtime = f.executor.runtime.clone();
    let policy = f.executor.policy.clone();
    drop(f.executor);
    f.executor = HostExecutor::open(&f.root.path().join("adapter.db"), runtime, policy).unwrap();
    assert_eq!(f.executor.activity("browser"), failed);
    f.executor.forget_conversation_text(&["browser".into()].into()).unwrap();
    assert!(f.executor.activity("browser").is_empty());
}

#[test]
fn rc83_activity_history_preserves_real_timing_and_does_not_invent_success() {
    let mut f = Fixture::new();
    f.start("steps", Role::Coordinator);
    f.executor.observe_activity("steps", &json!({"id":"cmd","type":"commandExecution","command":"read project"}), Some(true), 1000);
    f.executor.observe_activity("steps", &json!({"id":"cmd","type":"commandExecution","command":"read project","status":"completed","exitCode":0}), Some(false), 3500);
    f.executor.settle_activity("steps", &json!({"status":"completed","items":[
        {"id":"cmd","type":"commandExecution","status":"completed","durationMs":2500},
        {"id":"recovered","type":"webSearch","status":"completed","durationMs":1000,"query":"docs"}
    ]}), 10000);
    let steps = f.executor.activity("steps");
    assert_eq!((steps[0].started_at_ms, steps[0].completed_at_ms), (Some(1000), Some(3500)));
    assert_eq!((steps[1].started_at_ms, steps[1].completed_at_ms), (None, None), "history without timestamps must not look like it just ran");
    f.executor.settle_activity("native-times", &json!({"status":"completed","items":[
        {"id":"chrome","type":"mcpToolCall","server":"cua_repl","tool":"js","status":"failed",
        "startedAtMs":1795946547900_i64,"completedAtMs":1795946848697_i64,"durationMs":300797,
        "result":{"content":[{"type":"text","text":"Computer Use app approval timed out"}]}}
    ]}), 1795999999999);
    let native = f.executor.activity("native-times");
    assert_eq!((native[0].started_at_ms,native[0].completed_at_ms), (Some(1795946547900),Some(1795946848697)));
    f.executor.observe_activity("steps", &json!({"id":"unfinished","type":"mcpToolCall","tool":"read"}), Some(true), 11000);
    f.executor.settle_activity("steps", &json!({"status":"completed","items":[]}), 12000);
    assert_eq!(f.executor.activity("steps")[2].status, "unknown");
    f.executor.observe_activity("steps", &json!({"id":"stop","type":"commandExecution","command":"wait"}), Some(true), 13000);
    f.executor.settle_activity("steps", &json!({"status":"interrupted","items":[]}), 14000);
    assert_eq!(f.executor.activity("steps")[3].status, "interrupted");
}

#[test]
fn rc83_activity_is_bounded_and_excludes_reasoning_and_output() {
    let mut f = Fixture::new();
    f.start("bounded", Role::Coordinator);
    f.executor.observe_activity("bounded", &json!({"id":"private","type":"reasoning","text":"PRIVATE"}), Some(true), 1);
    assert!(f.executor.activity("bounded").is_empty());
    for i in 0..80 {
        f.executor.observe_activity("bounded", &json!({"id":format!("step-{i}"),"type":"dynamicToolCall","tool":"read_file",
            "arguments":{"path":"PRIVATE"},"contentItems":[{"type":"inputText","text":"PRIVATE-OUTPUT"}],"status":"completed","success":true}), Some(false), i + 1);
    }
    let rows = f.executor.activity("bounded");
    assert_eq!(rows.len(), 64);
    assert!(!serde_json::to_string(&rows).unwrap().contains("PRIVATE"));
}
