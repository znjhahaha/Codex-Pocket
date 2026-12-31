//! The adapter between a helper and a scripted agent: what goes up is what the phone reads.
mod support;

use serde_json::{Value, json};
use support::Rig;

fn content(text: &str) -> Value {
    json!([{"type":"content","content":{"type":"text","text":text}}])
}

/// The model and effort choices an agent offers through `configOptions`, with these current.
fn options(model: &str, effort: &str) -> Value {
    json!([
        {"id":"model","name":"Model","category":"model","type":"select","currentValue":model,"options":[
            {"value":"sonnet","name":"Sonnet 4.5","description":"Balanced"},
            {"value":"opus","name":"Opus 4.1"}]},
        {"id":"thinking","name":"Thinking","category":"thought_level","type":"select","currentValue":effort,"options":[
            {"group":"levels","name":"Levels","options":[
                {"value":"low","name":"Low"},{"value":"medium","name":"Medium"},{"value":"high","name":"High"}]}]},
        {"id":"web","name":"Web search","category":"model_config","type":"boolean","currentValue":true}
    ])
}

#[tokio::test]
async fn initialize_names_the_home_the_adapter_and_the_agent() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let hello = rig.helper.call("initialize", json!({"clientInfo":{"name":"codex_pocket_assistant","version":"1"}})).await;
    rig.helper.notify("initialized").await;
    // The Runtime Host's `codex_initialize_identity`.
    let said = std::path::Path::new(hello["codexHome"].as_str().unwrap());
    assert!(said.is_absolute());
    assert_eq!(std::fs::canonicalize(said).unwrap(), std::fs::canonicalize(home.path()).unwrap());
    for key in ["userAgent", "platformFamily", "platformOs"] {
        assert!(hello[key].as_str().is_some_and(|value| !value.is_empty()), "{key}");
    }
    let (name, version) = hello["userAgent"].as_str().unwrap().split_once('/').unwrap();
    assert_eq!(name, "pocket-acp-claude");
    assert_eq!(version, env!("CARGO_PKG_VERSION"));
    assert_eq!(hello["agent"], json!({"id":"claude","name":"Claude Code","version":null}));
    assert!(rig.no_agent(), "initialize must not start the agent");

    // Once the agent has said who it is, its version is known, also to the next process.
    rig.start(json!({}), json!({"sessionId":"s1"})).await;
    assert_eq!(rig.helper.call("initialize", json!({})).await["agent"]["version"], "9.9.9");
    let mut again = Rig::open(home.path());
    assert_eq!(again.helper.call("initialize", json!({})).await["agent"]["version"], "9.9.9");

    let unknown = rig.helper.refused("thread/goal/set", json!({"threadId":"t"})).await;
    assert_eq!(unknown["code"], -32601);
}

#[tokio::test]
async fn a_turn_is_told_as_codex_tells_one() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let started = rig.helper.event("thread/started").await;
    assert_eq!(started["params"]["thread"]["id"], thread.as_str());
    assert!(uuid::Uuid::parse_str(&thread).is_ok_and(|id| id.to_string() == thread));

    let mark = rig.helper.log.len();
    let (turn, prompt) = rig.turn(&mut agent, &thread, "tidy the notes").await;
    let begun = rig.helper.said(mark, "turn/started")[0].clone();
    assert_eq!(begun, json!({"threadId":thread,"turn":{"id":turn,"items":[],"status":"inProgress","error":null,
        "startedAt":begun["turn"]["startedAt"]}}));
    assert!(begun["turn"]["startedAt"].as_i64().is_some_and(|at| at > 1_600_000_000), "seconds, as Codex gives them");
    let user = rig.helper.completed(mark)[0].clone();
    assert_eq!(user["type"], "userMessage");
    assert_eq!(user["content"], json!([{"type":"text","text":"tidy the notes"}]));
    assert_eq!(user["clientId"], "client-1", "the phone knows its own message by this");

    agent.says("agent_thought_chunk", "The notes need ").await;
    agent.says("agent_thought_chunk", "a look.").await;
    agent.says("agent_message_chunk", "I'll list ").await;
    agent.says("agent_message_chunk", "the files.").await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-1","title":"`ls -la`","kind":"execute","status":"pending",
        "rawInput":{"command":"ls -la","description":"List the files"},"content":content("List the files")})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","status":"in_progress","content":content("total 8\n")})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","status":"completed",
        "content":content("```console\ntotal 8\nnotes.txt\n```"),"rawOutput":{"exitCode":0}})).await;
    agent.update(json!({"sessionUpdate":"plan","entries":[
        {"content":"List the files","priority":"high","status":"completed"},
        {"content":"Fix the notes","priority":"medium","status":"in_progress"},
        {"content":"Say what changed","priority":"low","status":"pending"}]})).await;
    // As Claude Code streams it: the call first, its arguments and diff after.
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-2","title":"Edit","kind":"edit","status":"pending","rawInput":{}})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-2","title":"Edit notes.txt","rawInput":{"file_path":"/work/notes.txt"},
        "content":[{"type":"diff","path":"/work/notes.txt","oldText":"one\ntwo\nthree\n","newText":"one\n2\nthree\n"}]})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-2","status":"completed"})).await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-3","title":"Read /work/notes.txt","kind":"read","status":"in_progress",
        "rawInput":{"file_path":"/work/notes.txt"},"_meta":{"claudeCode":{"toolName":"Read"}}})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-3","status":"completed","content":content("one\n2\nthree\n")})).await;
    agent.update(json!({"sessionUpdate":"usage_update","used":1200,"size":200000})).await;
    agent.says("agent_message_chunk", "The second line is fixed.").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;

    let done = rig.helper.event("turn/completed").await;
    assert_eq!(done["params"]["threadId"], thread.as_str());
    assert_eq!(done["params"]["turn"]["id"], turn.as_str());
    assert_eq!(done["params"]["turn"]["status"], "completed");
    assert_eq!(done["params"]["turn"]["error"], Value::Null);
    assert_eq!(rig.helper.event("thread/status/changed").await["params"]["status"], json!({"type":"idle"}));

    assert_eq!(rig.helper.events(mark), [
        "thread/name/updated",
        "thread/status/changed", "turn/started", "item/started", "item/completed",
        "item/started", "item/reasoning/summaryPartAdded", "item/reasoning/summaryTextDelta", "item/reasoning/summaryTextDelta",
        "item/completed", "item/started", "item/agentMessage/delta", "item/agentMessage/delta",
        "item/completed", "item/started", "item/commandExecution/outputDelta", "item/completed",
        "turn/plan/updated",
        "item/started", "item/completed",
        "item/started", "item/completed",
        "thread/tokenUsage/updated",
        "item/started", "item/agentMessage/delta", "item/completed",
        "turn/completed", "thread/status/changed",
    ]);
    for frame in &rig.helper.log[mark..] {
        let Some(method) = frame["method"].as_str() else { continue };
        assert_eq!(frame["params"]["threadId"], thread.as_str(), "{frame}");
        if method.starts_with("item/") {
            assert_eq!(frame["params"]["turnId"], turn.as_str(), "{frame}");
        }
    }
    let said = |method: &str| rig.helper.said(mark, method);
    let items = rig.helper.completed(mark);
    let [_, thought, remark, command, change, read, answer] = items.as_slice() else { panic!("{items:?}") };

    assert_eq!(thought["type"], "reasoning");
    assert_eq!(thought["summary"], json!(["The notes need a look."]));
    assert_eq!(said("item/reasoning/summaryPartAdded")[0]["summaryIndex"], 0);
    assert_eq!(said("item/reasoning/summaryTextDelta")[1], json!({"threadId":thread,"turnId":turn,"itemId":thought["id"],"summaryIndex":0,"delta":"a look."}));

    assert_eq!((&remark["type"], &remark["text"], &remark["phase"]), (&json!("agentMessage"), &json!("I'll list the files."), &json!("commentary")));
    assert_eq!(said("item/agentMessage/delta")[0], json!({"threadId":thread,"turnId":turn,"itemId":remark["id"],"delta":"I'll list "}));

    assert_eq!(command["type"], "commandExecution");
    assert_eq!(command["command"], "ls -la");
    assert_eq!(command["cwd"], rig.cwd.as_str());
    assert_eq!(command["status"], "completed");
    assert_eq!(command["exitCode"], 0);
    assert_eq!(command["aggregatedOutput"], "total 8\nnotes.txt\n", "the fence and what the command is for are not output");
    assert_eq!(said("item/commandExecution/outputDelta")[0], json!({"threadId":thread,"turnId":turn,"itemId":command["id"],"delta":"total 8\n"}));

    assert_eq!(said("turn/plan/updated")[0], json!({"threadId":thread,"turnId":turn,"explanation":null,"plan":[
        {"step":"List the files","status":"completed"},{"step":"Fix the notes","status":"inProgress"},{"step":"Say what changed","status":"pending"}]}));

    assert_eq!(change["type"], "fileChange");
    assert_eq!(change["status"], "completed");
    assert_eq!(change["changes"], json!([{"path":"/work/notes.txt","kind":{"type":"update","move_path":null},
        "diff":"@@ -1,3 +1,3 @@\n one\n-two\n+2\n three\n"}]));

    assert_eq!(read["type"], "mcpToolCall");
    assert_eq!((&read["server"], &read["tool"], &read["status"]), (&json!("claude"), &json!("Read"), &json!("completed")));
    assert_eq!(read["arguments"], json!({"file_path":"/work/notes.txt"}));
    assert_eq!(read["result"]["content"], json!([{"type":"text","text":"one\n2\nthree\n"}]));
    assert_eq!(read["error"], Value::Null);

    assert_eq!((&answer["type"], &answer["text"], &answer["phase"]), (&json!("agentMessage"), &json!("The second line is fixed."), &json!("final_answer")));
    let usage = said("thread/tokenUsage/updated")[0]["tokenUsage"].clone();
    assert_eq!(usage["last"]["totalTokens"], 1200);
    assert_eq!(usage["modelContextWindow"], 200000);
    assert!(usage["total"]["totalTokens"].as_u64() >= usage["last"]["totalTokens"].as_u64());

    // What was streamed is what is read back, item for item.
    let read_back = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await["thread"].clone();
    assert_eq!(read_back["status"], json!({"type":"idle"}));
    assert_eq!(read_back["name"], "tidy the notes");
    assert_eq!(read_back["preview"], "tidy the notes");
    assert_eq!(read_back["cwd"], rig.cwd.as_str());
    assert_eq!(read_back["tokenUsage"]["last"]["totalTokens"], 1200);
    let turns = read_back["turns"].as_array().unwrap();
    assert_eq!(turns.len(), 1);
    assert_eq!((&turns[0]["id"], &turns[0]["status"]), (&json!(turn), &json!("completed")));
    assert!(turns[0]["durationMs"].is_u64() && turns[0]["completedAt"].as_i64() >= turns[0]["startedAt"].as_i64());
    assert_eq!(turns[0]["items"], json!(items));
    let bare = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(bare["thread"]["turns"], json!([]));
    assert_eq!(rig.helper.refused("thread/read", json!({"threadId":"no-such-thread"})).await["code"], -32600);
}

fn permission(session: &str, call: Value) -> Value {
    json!({"sessionId":session,"toolCall":call,"options":[
        {"optionId":"allow-7f3a","name":"Allow","kind":"allow_once"},
        {"optionId":"always-91bc","name":"Always allow","kind":"allow_always"},
        {"optionId":"reject-02de","name":"Reject","kind":"reject_once"}]})
}

#[tokio::test]
async fn permissions_are_codex_approvals_answered_with_the_agents_own_option() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let (turn, prompt) = rig.turn(&mut agent, &thread, "clean up").await;
    let mark = rig.helper.log.len();

    // A command, allowed once.
    let call = json!({"toolCallId":"call-1","title":"`rm -rf build`","kind":"execute","status":"pending",
        "rawInput":{"command":"rm -rf build","description":"Remove the build directory"}});
    agent.ask(7, "session/request_permission", permission("s1", call)).await;
    let asked = rig.helper.event("item/commandExecution/requestApproval").await;
    assert!(asked["id"].is_u64(), "a request of the helper: {asked}");
    let item = rig.helper.said(mark, "item/started")[0]["item"].clone();
    assert_eq!((&item["type"], &item["command"], &item["status"]), (&json!("commandExecution"), &json!("rm -rf build"), &json!("inProgress")));
    assert_eq!(asked["params"], json!({"threadId":thread,"turnId":turn,"itemId":item["id"],"command":"rm -rf build","cwd":rig.cwd,
        "reason":"Remove the build directory","availableDecisions":["accept","acceptForSession","decline","cancel"]}));
    assert_eq!(rig.helper.said(mark, "thread/status/changed")[0]["status"], json!({"type":"active","activeFlags":["waitingOnApproval"]}));
    let waiting = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(waiting["thread"]["status"]["activeFlags"], json!(["waitingOnApproval"]));
    assert_eq!(waiting["thread"]["turns"][0]["status"], "inProgress");

    rig.helper.answer(&asked, json!({"decision":"accept"})).await;
    let allowed = agent.next().await;
    assert_eq!(allowed, json!({"jsonrpc":"2.0","id":7,"result":{"outcome":{"outcome":"selected","optionId":"allow-7f3a"}}}));
    let resolved = rig.helper.event("serverRequest/resolved").await;
    assert_eq!(resolved["params"], json!({"threadId":thread,"requestId":asked["id"]}));
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","status":"completed","rawOutput":{"output":"removed\n","metadata":{"exit":0}}})).await;

    // A change to a file, turned down.
    let call = json!({"toolCallId":"call-2","title":"Write notes.txt","kind":"edit","status":"pending",
        "content":[{"type":"diff","path":"/work/notes.txt","oldText":null,"newText":"fresh\n"}]});
    agent.ask(8, "session/request_permission", permission("s1", call)).await;
    let asked = rig.helper.event("item/fileChange/requestApproval").await;
    let change = rig.helper.said(mark, "item/started")[1]["item"].clone();
    assert_eq!(change["changes"], json!([{"path":"/work/notes.txt","kind":{"type":"add"},"diff":"@@ -0,0 +1,1 @@\n+fresh\n"}]));
    assert_eq!(asked["params"], json!({"threadId":thread,"turnId":turn,"itemId":change["id"],"reason":null,"grantRoot":null,
        "changes":[{"path":"/work/notes.txt"}],"availableDecisions":["accept","acceptForSession","decline","cancel"]}));
    rig.helper.answer(&asked, json!({"decision":"decline"})).await;
    assert_eq!(agent.next().await["result"], json!({"outcome":{"outcome":"selected","optionId":"reject-02de"}}));
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-2","status":"failed"})).await;

    // Any other tool is asked for by its title, and "for this session" is the agent's "always".
    let call = json!({"toolCallId":"call-3","title":"Fetch https://example.com","kind":"fetch","status":"pending",
        "rawInput":{"url":"https://example.com"},"_meta":{"claudeCode":{"toolName":"WebFetch"}}});
    agent.ask(9, "session/request_permission", json!({"sessionId":"s1","toolCall":call,"options":[
        {"optionId":"always-91bc","name":"Always allow","kind":"allow_always"},{"optionId":"never-4c","name":"Never","kind":"reject_always"}]})).await;
    let asked = rig.helper.event("item/commandExecution/requestApproval").await;
    assert_eq!(asked["params"]["command"], "Fetch https://example.com");
    assert_eq!(asked["params"]["reason"], "WebFetch");
    assert_eq!(asked["params"]["availableDecisions"], json!(["acceptForSession","decline","cancel"]));
    rig.helper.answer(&asked, json!({"decision":"acceptForSession"})).await;
    assert_eq!(agent.next().await["result"]["outcome"]["optionId"], "always-91bc");
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-3","status":"completed","content":content("<html>")})).await;

    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let items = rig.helper.completed(mark);
    assert_eq!((&items[0]["status"], &items[0]["exitCode"], &items[0]["aggregatedOutput"]), (&json!("completed"), &json!(0), &json!("removed\n")));
    assert_eq!((&items[1]["type"], &items[1]["status"]), (&json!("fileChange"), &json!("declined")));
    assert_eq!((&items[2]["type"], &items[2]["tool"], &items[2]["status"]), (&json!("mcpToolCall"), &json!("WebFetch"), &json!("completed")));
    assert_eq!(rig.helper.said(mark, "serverRequest/resolved").len(), 3);
    let idle = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(idle["thread"]["status"], json!({"type":"idle"}));
}

#[tokio::test]
async fn an_interrupt_cancels_the_prompt_and_what_it_was_waiting_for() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let (turn, prompt) = rig.turn(&mut agent, &thread, "run the long thing").await;
    let mark = rig.helper.log.len();
    agent.says("agent_message_chunk", "Starting.").await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-1","title":"sleep 600","kind":"execute","status":"in_progress"})).await;
    let call = json!({"toolCallId":"call-2","title":"`make install`","kind":"execute","status":"pending","rawInput":{"command":"make install"}});
    agent.ask(5, "session/request_permission", permission("s1", call)).await;
    let asked = rig.helper.event("item/commandExecution/requestApproval").await;

    assert_eq!(rig.helper.call("turn/interrupt", json!({"threadId":thread,"turnId":turn})).await, json!({}));
    let cancel = agent.expect("session/cancel").await;
    assert_eq!(cancel["params"], json!({"sessionId":"s1"}));
    assert!(cancel.get("id").is_none(), "session/cancel is a notification");
    assert_eq!(agent.next().await, json!({"jsonrpc":"2.0","id":5,"result":{"outcome":{"outcome":"cancelled"}}}));
    assert_eq!(rig.helper.event("serverRequest/resolved").await["params"]["requestId"], asked["id"]);
    // The turn is over when the agent says so, not before.
    let still = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(still["thread"]["status"]["type"], "active");

    agent.reply(&prompt, json!({"stopReason":"cancelled"})).await;
    let done = rig.helper.event("turn/completed").await;
    assert_eq!((&done["params"]["turn"]["id"], &done["params"]["turn"]["status"]), (&json!(turn), &json!("interrupted")));
    assert_eq!(done["params"]["turn"]["error"], Value::Null);
    let items = rig.helper.completed(mark);
    assert_eq!((&items[0]["type"], &items[0]["phase"]), (&json!("agentMessage"), &json!("commentary")));
    assert_eq!((&items[1]["command"], &items[1]["status"]), (&json!("sleep 600"), &json!("interrupted")));
    assert_eq!((&items[2]["command"], &items[2]["status"]), (&json!("make install"), &json!("interrupted")));
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["status"], json!({"type":"idle"}));
    assert_eq!(read["thread"]["turns"][0]["status"], "interrupted");
    // Stopping what has stopped is not an error, and the conversation goes on.
    assert_eq!(rig.helper.call("turn/interrupt", json!({"threadId":thread,"turnId":turn})).await, json!({}));
    let (_, prompt) = rig.turn(&mut agent, &thread, "never mind").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    assert_eq!(rig.helper.event("turn/completed").await["params"]["turn"]["status"], "completed");

    // "Cancel the task" on an approval stops the turn the same way.
    let (_, prompt) = rig.turn(&mut agent, &thread, "once more").await;
    let call = json!({"toolCallId":"call-9","title":"`make install`","kind":"execute","status":"pending","rawInput":{"command":"make install"}});
    agent.ask(6, "session/request_permission", permission("s1", call)).await;
    let asked = rig.helper.event("item/commandExecution/requestApproval").await;
    rig.helper.answer(&asked, json!({"decision":"cancel"})).await;
    assert_eq!(agent.next().await["result"], json!({"outcome":{"outcome":"cancelled"}}));
    agent.expect("session/cancel").await;
    agent.reply(&prompt, json!({"stopReason":"cancelled"})).await;
    assert_eq!(rig.helper.event("turn/completed").await["params"]["turn"]["status"], "interrupted");
}

#[tokio::test]
async fn an_agent_nobody_is_signed_in_to_says_so() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({})).await;
    let new = agent.expect("session/new").await;
    agent.fail(&new, -32000, "Authentication required").await;
    let error = rig.helper.reply(id).await["error"].clone();
    assert_eq!(error["code"], -32000);
    assert_eq!(error["message"], "Claude Code is not signed in on this computer");
    assert_eq!(error["data"]["reason"], "auth_required");
    assert_eq!(rig.helper.call("thread/list", json!({})).await["data"], json!([]), "a thread that never opened is not kept");

    // The same from a prompt: the turn fails with the same words.
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, json!({"sessionId":"s1"})).await;
    let thread = rig.helper.reply(id).await["result"]["thread"]["id"].as_str().unwrap().to_owned();
    let (turn, prompt) = rig.turn(&mut agent, &thread, "hello").await;
    agent.fail(&prompt, -32000, "Authentication required").await;
    let done = rig.helper.event("turn/completed").await["params"]["turn"].clone();
    assert_eq!((&done["id"], &done["status"]), (&json!(turn), &json!("failed")));
    assert_eq!(done["error"]["message"], "Claude Code is not signed in on this computer");
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"][0]["error"]["message"], "Claude Code is not signed in on this computer");
    assert_eq!(read["thread"]["status"], json!({"type":"idle"}));

    // A turn that ends for a reason of the agent's own fails with that reason in words.
    let (_, prompt) = rig.turn(&mut agent, &thread, "again").await;
    agent.reply(&prompt, json!({"stopReason":"max_tokens"})).await;
    let done = rig.helper.event("turn/completed").await["params"]["turn"].clone();
    assert_eq!(done["status"], "failed");
    assert!(done["error"]["message"].as_str().unwrap().contains("output limit"), "{done}");
}

#[tokio::test]
async fn an_agent_that_is_not_installed_is_an_error_and_not_a_wait() {
    use pocket_acp_adapter::{AgentConfig, Options, ProcessLauncher};
    let home = tempfile::tempdir().unwrap();
    let config = AgentConfig { command: "pocket-no-such-agent-4f1c".into(), ..support::config() };
    let launcher = std::sync::Arc::new(ProcessLauncher { config: config.clone(), home: home.path().to_path_buf() });
    let (_unused, launched) = tokio::sync::mpsc::unbounded_channel();
    let mut rig = Rig::with(Options { home: home.path().to_path_buf(), config, launcher }, launched);
    let error = rig.helper.refused("thread/start", json!({"cwd":rig.cwd})).await;
    assert_eq!(error["code"], -32001);
    assert_eq!(error["data"]["reason"], "agent_unavailable");
    let message = error["message"].as_str().unwrap();
    assert!(message.starts_with("Claude Code could not be started") && message.contains("pocket-no-such-agent-4f1c"), "{message}");
    // The list of models needs the agent too, and says the same rather than nothing.
    let error = rig.helper.refused("model/list", json!({"limit":100})).await;
    assert!(error["message"].as_str().unwrap().starts_with("Claude Code could not be started"));
    assert_eq!(rig.helper.call("thread/list", json!({})).await["data"], json!([]));
    assert_eq!(rig.helper.refused("thread/start", json!({"cwd":"Z:/no/such/place"})).await["code"], -32602);

    // No agent.json at all: the adapter still answers, and says what is wrong.
    let home = tempfile::tempdir().unwrap();
    let (_unused, launched) = tokio::sync::mpsc::unbounded_channel();
    let options = Options::process(home.path().to_path_buf());
    let mut rig = Rig::with(options, launched);
    let hello = rig.helper.call("initialize", json!({})).await;
    assert!(hello["userAgent"].as_str().unwrap().starts_with("pocket-acp-unconfigured/"));
    let error = rig.helper.refused("thread/start", json!({"cwd":rig.cwd})).await;
    assert!(error["message"].as_str().unwrap().contains("no agent is configured"), "{error}");
}

#[tokio::test]
async fn what_was_said_is_read_again_after_the_process_is_gone() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({"loadSession":true}), json!({"sessionId":"sess-1"})).await;
    let (first, prompt) = rig.turn(&mut agent, &thread, "what is in the notes?").await;
    agent.says("agent_message_chunk", "Three lines.").await;
    agent.update(json!({"sessionUpdate":"session_info_update","title":"Notes, read"})).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let (second, _unanswered) = rig.turn(&mut agent, &thread, "and the fourth?").await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-1","title":"cat notes.txt","kind":"execute","status":"in_progress"})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","status":"completed","content":content("one\n")})).await;
    agent.says("agent_message_chunk", "There is no fou").await;
    agent.settle().await;
    rig.helper.settle().await;
    // The process dies here, with the turn running and nothing put away. Its agent is kept
    // from noticing: a process that is gone records nothing more.
    rig.serving.abort();
    let _ = (&mut rig.serving).await;
    let _gone = (rig, agent);
    std::fs::write(home.path().join("index.json"), b"{\"version\":1,\"thr").unwrap();

    let mut rig = Rig::open(home.path());
    let listed = rig.helper.call("thread/list", json!({"limit":30,"archived":false,"sortKey":"updated_at",
        "sourceKinds":["cli","vscode","appServer","unknown"],"modelProviders":[]})).await;
    assert_eq!(listed["nextCursor"], Value::Null);
    let row = &listed["data"][0];
    assert_eq!(listed["data"].as_array().unwrap().len(), 1);
    assert_eq!((&row["id"], &row["name"], &row["preview"]), (&json!(thread), &json!("Notes, read"), &json!("what is in the notes?")));
    assert_eq!((&row["status"], &row["cwd"], &row["source"]), (&json!({"type":"notLoaded"}), &json!(rig.cwd), &json!("appServer")));
    assert!(row["updatedAt"].as_i64().is_some_and(|at| at > 1_600_000_000));
    assert_eq!(rig.helper.call("thread/loaded/list", json!({"limit":100})).await, json!({"data":[],"nextCursor":null}));

    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await["thread"].clone();
    let turns = read["turns"].as_array().unwrap();
    assert_eq!(turns.len(), 2);
    assert_eq!((&turns[0]["id"], &turns[0]["status"]), (&json!(first), &json!("completed")));
    assert_eq!(turns[0]["items"][1]["text"], "Three lines.");
    assert_eq!((&turns[1]["id"], &turns[1]["status"]), (&json!(second), &json!("interrupted")), "not running for ever");
    let kept: Vec<&str> = turns[1]["items"].as_array().unwrap().iter().filter_map(|item| item["type"].as_str()).collect();
    assert_eq!(kept, ["userMessage", "commandExecution"], "what had finished was on disk; the half-written reply was not");
    assert!(rig.no_agent(), "reading starts nothing");

    // Taking the thread up again restores its session, and what the agent replays of it is not said twice.
    let mark = rig.helper.log.len();
    let id = rig.helper.send("thread/resume", json!({"threadId":thread,"excludeTurns":true})).await;
    let mut agent = rig.agent().await;
    agent.session = "sess-1".into();
    agent.greet(json!({"loadSession":true})).await;
    let load = agent.expect("session/load").await;
    assert_eq!(load["params"], json!({"sessionId":"sess-1","cwd":rig.cwd,"mcpServers":[]}));
    agent.says("user_message_chunk", "what is in the notes?").await;
    agent.says("agent_message_chunk", "Three lines.").await;
    agent.reply(&load, json!({})).await;
    let resumed = rig.helper.reply(id).await["result"].clone();
    assert_eq!((&resumed["thread"]["id"], &resumed["thread"]["status"]), (&json!(thread), &json!({"type":"idle"})));
    assert_eq!(resumed["thread"]["turns"], json!([]));
    assert_eq!(rig.helper.call("thread/loaded/list", json!({})).await["data"], json!([thread]));
    let (_, prompt) = rig.turn(&mut agent, &thread, "thanks").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    assert!(rig.helper.said(mark, "item/agentMessage/delta").is_empty(), "the replayed history leaked");
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"].as_array().unwrap().len(), 3);
    assert_eq!(read["thread"]["name"], "Notes, read");
}

#[tokio::test]
async fn models_are_the_agents_own_and_a_change_reaches_it_before_the_prompt() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let opened = json!({"sessionId":"s1","configOptions":options("sonnet", "medium"),
        "modes":{"currentModeId":"default","availableModes":[{"id":"default","name":"Default"},{"id":"plan","name":"Plan"}]}});
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({"promptCapabilities":{"image":true}})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, opened).await;
    let started = rig.helper.reply(id).await["result"].clone();
    let thread = started["thread"]["id"].as_str().unwrap().to_owned();
    assert_eq!((&started["model"], &started["reasoningEffort"], &started["modelProvider"]), (&json!("sonnet"), &json!("medium"), &json!("claude")));
    assert_eq!(started["thread"]["model"], "sonnet");

    let listed = rig.helper.call("model/list", json!({"limit":100})).await;
    assert_eq!(listed["nextCursor"], Value::Null);
    assert_eq!(listed["data"], json!([
        {"id":"sonnet","model":"sonnet","displayName":"Sonnet 4.5","description":"Balanced","hidden":false,"isDefault":true,
         "supportedReasoningEfforts":[{"reasoningEffort":"low","description":"Low"},{"reasoningEffort":"medium","description":"Medium"},{"reasoningEffort":"high","description":"High"}],
         "defaultReasoningEffort":"medium","inputModalities":["text","image"]},
        {"id":"opus","model":"opus","displayName":"Opus 4.1","description":"","hidden":false,"isDefault":false,
         "supportedReasoningEfforts":[{"reasoningEffort":"low","description":"Low"},{"reasoningEffort":"medium","description":"Medium"},{"reasoningEffort":"high","description":"High"}],
         "defaultReasoningEffort":"medium","inputModalities":["text","image"]}]));
    let page = rig.helper.call("model/list", json!({"limit":1})).await;
    assert_eq!((page["data"].as_array().unwrap().len(), &page["nextCursor"]), (1, &json!("1")));
    assert_eq!(rig.helper.call("model/list", json!({"limit":1,"cursor":"1"})).await["data"][0]["id"], "opus");

    // The phone sends its choice with the turn: the session is set first, then prompted.
    let mark = rig.helper.log.len();
    let input = json!([{"type":"text","text":"think hard"}]);
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"model":"opus","effort":"high"})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"], json!({"sessionId":"s1","configId":"model","value":"opus"}));
    agent.reply(&set, json!({"configOptions":options("opus", "medium")})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"], json!({"sessionId":"s1","configId":"thinking","value":"high"}));
    agent.reply(&set, json!({"configOptions":options("opus", "high")})).await;
    let prompt = agent.expect("session/prompt").await;
    assert!(rig.helper.reply(id).await.get("result").is_some());
    assert_eq!(rig.helper.said(mark, "thread/settings/updated"), [json!({"threadId":thread,"threadSettings":{"model":"opus","effort":"high"}})]);
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!((&read["thread"]["model"], &read["thread"]["reasoningEffort"]), (&json!("opus"), &json!("high")));

    // Unchanged choices ask the agent nothing; an effort it does not have is passed over;
    // a collaboration preset names the model and sets the agent's own plan mode.
    let preset = json!({"mode":"plan","settings":{"model":"opus","reasoning_effort":"xhigh","developer_instructions":null}});
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"model":"sonnet","effort":"high","collaborationMode":preset})).await;
    let mode = agent.expect("session/set_mode").await;
    assert_eq!(mode["params"], json!({"sessionId":"s1","modeId":"plan"}));
    agent.reply(&mode, json!({})).await;
    let prompt = agent.expect("session/prompt").await;
    rig.helper.reply(id).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;

    // A model the agent does not offer is refused, and no turn starts.
    let error = rig.helper.refused("turn/start", json!({"threadId":thread,"input":input,"model":"gpt-9"})).await;
    assert_eq!(error["code"], -32602);
    assert!(error["message"].as_str().unwrap().contains("gpt-9"));
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"].as_array().unwrap().len(), 2);

    // The agent changing its own settings is said too, and the list keeps the agent's default.
    agent.update(json!({"sessionUpdate":"config_option_update","configOptions":options("sonnet", "low")})).await;
    let changed = rig.helper.event("thread/settings/updated").await;
    assert_eq!(changed["params"]["threadSettings"], json!({"model":"sonnet","effort":"low"}));
    let listed = rig.helper.call("model/list", json!({})).await;
    assert_eq!((&listed["data"][0]["isDefault"], &listed["data"][0]["defaultReasoningEffort"]), (&json!(true), &json!("medium")));

    // Known to the next process before it has any session.
    let mut next = Rig::open(home.path());
    assert_eq!(next.helper.call("model/list", json!({"limit":100})).await["data"][1]["displayName"], "Opus 4.1");
    assert!(next.no_agent());
}

#[tokio::test]
async fn models_are_learned_before_any_conversation_and_from_older_agents() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    // Nothing is known yet: one session is opened in the adapter's own directory to ask.
    let id = rig.helper.send("model/list", json!({"limit":100})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({"sessionCapabilities":{"close":{}}})).await;
    let new = agent.expect("session/new").await;
    assert_eq!(new["params"]["cwd"], home.path().to_string_lossy().as_ref());
    let models = json!({"currentModelId":"m1","availableModels":[{"modelId":"m1","name":"One"},{"modelId":"m2","name":"Two","description":"Bigger"}]});
    agent.reply(&new, json!({"sessionId":"probe","models":models})).await;
    let close = agent.expect("session/close").await;
    assert_eq!(close["params"], json!({"sessionId":"probe"}));
    agent.reply(&close, json!({})).await;
    let listed = rig.helper.reply(id).await["result"]["data"].clone();
    let rows: Vec<_> = listed.as_array().unwrap().iter().map(|row| (row["id"].as_str().unwrap(), row["isDefault"] == true)).collect();
    assert_eq!(rows, [("m1", true), ("m2", false)]);
    assert_eq!(listed[0]["supportedReasoningEfforts"], json!([]));
    assert_eq!(listed[0]["inputModalities"], json!(["text"]));
    assert_eq!(rig.helper.call("thread/list", json!({})).await["data"], json!([]), "asking made no conversation");
    rig.helper.call("model/list", json!({})).await;

    // An older agent: `models` in the session, `session/set_model` to change.
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd,"model":"m2"})).await;
    let new = agent.expect("session/new").await;
    assert_eq!(new["params"]["cwd"], rig.cwd.as_str(), "the second list asked the agent nothing");
    agent.reply(&new, json!({"sessionId":"s1","models":models})).await;
    let set = agent.expect("session/set_model").await;
    assert_eq!(set["params"], json!({"sessionId":"s1","modelId":"m2"}));
    agent.reply(&set, json!({})).await;
    let started = rig.helper.reply(id).await["result"].clone();
    assert_eq!((&started["model"], &started["reasoningEffort"]), (&json!("m2"), &Value::Null));
    let thread = started["thread"]["id"].as_str().unwrap().to_owned();
    let (_, prompt) = rig.turn(&mut agent, &thread, "hello").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;

    // An agent with no choice of model is still one model, under its own name.
    let other = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(other.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let listed = rig.helper.call("model/list", json!({})).await["data"].clone();
    assert_eq!(listed.as_array().unwrap().len(), 1);
    assert_eq!((&listed[0]["id"], &listed[0]["displayName"], &listed[0]["isDefault"]), (&json!("default"), &json!("Claude Code"), &json!(true)));
    let input = json!([{"type":"text","text":"hi"}]);
    let refused = rig.helper.refused("turn/start", json!({"threadId":thread,"input":input,"model":"stale"})).await;
    assert_eq!(refused["code"], -32602);
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"model":"default","effort":null})).await;
    agent.expect("session/prompt").await;
    assert!(rig.helper.reply(id).await.get("result").is_some());
}

#[tokio::test]
async fn what_the_adapter_does_not_know_is_passed_over() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let (_, prompt) = rig.turn(&mut agent, &thread, "hello").await;
    let mark = rig.helper.log.len();
    agent.raw("npm warn this is not a message").await;
    agent.raw("").await;
    agent.update(json!({"sessionUpdate":"hologram_update","frames":[1, 2, 3]})).await;
    agent.says("user_message_chunk", "hello").await;
    agent.update(json!({"sessionUpdate":"current_mode_update","currentModeId":"plan"})).await;
    agent.update(json!({"sessionUpdate":"agent_message_chunk","content":{"type":"audio","data":"AAAA","mimeType":"audio/wav"}})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","status":"completed"})).await;
    agent.raw(&json!({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"someone-else","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"not ours"}}}}).to_string()).await;
    agent.raw(&json!({"jsonrpc":"2.0","method":"telemetry/event","params":{"n":1}}).to_string()).await;
    // What it was never offered, it refuses: the agent then does that work itself.
    agent.ask(31, "fs/read_text_file", json!({"sessionId":"s1","path":"/etc/passwd"})).await;
    let refused = agent.next().await;
    assert_eq!((&refused["id"], &refused["error"]["code"]), (&json!(31), &json!(-32601)));
    agent.ask(32, "terminal/create", json!({"sessionId":"s1","command":"sh"})).await;
    assert_eq!(agent.next().await["error"]["code"], -32601);
    // A permission asked for a session that is not ours is not left hanging either.
    agent.ask(33, "session/request_permission", permission("someone-else", json!({"toolCallId":"x"}))).await;
    assert_eq!(agent.next().await["result"], json!({"outcome":{"outcome":"cancelled"}}));
    agent.says("agent_message_chunk", "Hello.").await;
    agent.reply(&prompt, json!({"stopReason":"some_reason_of_tomorrow","_meta":{"x":1}})).await;
    rig.helper.event("turn/completed").await;
    assert_eq!(rig.helper.events(mark), ["item/started", "item/agentMessage/delta", "item/completed", "turn/completed"]);
    assert_eq!(rig.helper.completed(mark)[0]["text"], "Hello.");
    rig.helper.settle().await;
}

#[tokio::test]
async fn an_agent_that_dies_fails_its_turn_and_is_started_again_when_needed() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let capabilities = json!({"loadSession":true,"sessionCapabilities":{"resume":{}}});
    let (thread, mut agent) = rig.start(capabilities.clone(), json!({"sessionId":"s1","configOptions":options("sonnet", "medium")})).await;
    let (turn, _prompt) = rig.turn(&mut agent, &thread, "long work").await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-1","title":"cargo build","kind":"execute","status":"in_progress"})).await;
    agent.settle().await;
    let mark = rig.helper.log.len();
    drop(agent);
    let done = rig.helper.event("turn/completed").await["params"]["turn"].clone();
    assert_eq!((&done["id"], &done["status"]), (&json!(turn), &json!("failed")));
    assert_eq!(done["error"]["message"], "Claude Code stopped unexpectedly");
    assert_eq!(rig.helper.event("thread/closed").await["params"], json!({"threadId":thread}));
    assert_eq!(rig.helper.event("thread/status/changed").await["params"]["status"], json!({"type":"notLoaded"}));
    assert_eq!(rig.helper.completed(mark)[0]["status"], "failed");
    assert_eq!(rig.helper.call("thread/loaded/list", json!({})).await["data"], json!([]));

    // Sending again starts the agent again and resumes the session, in preference to loading it.
    let input = json!([{"type":"text","text":"still there?"}]);
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input})).await;
    let mut agent = rig.agent().await;
    agent.greet(capabilities.clone()).await;
    let resume = agent.expect("session/resume").await;
    assert_eq!(resume["params"], json!({"sessionId":"s1","cwd":rig.cwd,"mcpServers":[]}));
    agent.reply(&resume, json!({"configOptions":options("sonnet", "medium")})).await;
    let prompt = agent.expect("session/prompt").await;
    assert!(rig.helper.reply(id).await.get("result").is_some());
    assert_eq!(rig.helper.event("thread/started").await["params"]["thread"]["id"], thread.as_str());
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    drop(agent);
    rig.helper.event("thread/closed").await;

    // An agent that no longer has the session gets a new one, set as the thread was set.
    rig.helper.call("thread/unsubscribe", json!({"threadId":thread})).await;
    let id = rig.helper.send("thread/resume", json!({"threadId":thread})).await;
    let mut agent = rig.agent().await;
    agent.greet(capabilities).await;
    let resume = agent.expect("session/resume").await;
    agent.fail(&resume, -32002, "Resource not found").await;
    let load = agent.expect("session/load").await;
    agent.fail(&load, -32002, "Resource not found").await;
    let new = agent.expect("session/new").await;
    agent.session = "s2".into();
    agent.reply(&new, json!({"sessionId":"s2","configOptions":options("opus", "low")})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"], json!({"sessionId":"s2","configId":"model","value":"sonnet"}));
    agent.reply(&set, json!({"configOptions":options("sonnet", "low")})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"], json!({"sessionId":"s2","configId":"thinking","value":"medium"}));
    agent.reply(&set, json!({"configOptions":options("sonnet", "medium")})).await;
    let resumed = rig.helper.reply(id).await["result"].clone();
    assert_eq!((&resumed["model"], &resumed["reasoningEffort"]), (&json!("sonnet"), &json!("medium")));
    assert_eq!(resumed["thread"]["turns"].as_array().unwrap().len(), 2, "a resume without excludeTurns carries the history");
    assert_eq!(rig.helper.call("thread/unsubscribe", json!({"threadId":thread})).await, json!({"status":"unsubscribed"}));
    // The new session was not there for what was said: its first prompt is led by it, and only its first.
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":[{"type":"text","text":"on the new session"}],"clientUserMessageId":"c"})).await;
    let prompt = agent.expect("session/prompt").await;
    let blocks = prompt["params"]["prompt"].as_array().unwrap();
    let lead = blocks[0]["text"].as_str().unwrap();
    assert!(lead.starts_with("<pocket-context kind=\"history\">") && lead.ends_with("</pocket-context>"), "{lead}");
    assert!(lead.contains("User: long work") && lead.contains("User: still there?"), "{lead}");
    assert_eq!(blocks[1..], [json!({"type":"text","text":"on the new session"})]);
    assert!(rig.helper.reply(id).await.get("result").is_some());
    let sent = rig.helper.event("item/completed").await["params"]["item"].clone();
    assert_eq!(sent["content"], json!([{"type":"text","text":"on the new session"}]), "the reader's message is what the reader sent");
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let (_, prompt) = rig.turn(&mut agent, &thread, "and once more").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
}

fn said(text: &str) -> Value {
    json!([{"type":"text","text":text}])
}

/// What waits in the thread.
async fn queue_of(rig: &mut Rig, thread: &str) -> Value {
    rig.helper.call("thread/queue/list", json!({"threadId":thread,"limit":100})).await
}

/// The prompt the agent is put next, which must be exactly `text`.
async fn prompted(agent: &mut support::Agent, text: &str) -> Value {
    let prompt = agent.expect("session/prompt").await;
    assert_eq!(prompt["params"]["prompt"], json!([{"type":"text","text":text}]));
    prompt
}

#[tokio::test]
async fn what_waits_is_sent_when_the_turn_ends_well_and_can_be_changed_until_then() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let (_, first) = rig.turn(&mut agent, &thread, "first").await;

    let add = |text: &str, client: &str| json!({"threadId":thread,"clientUserMessageId":client,"input":said(text)});
    let second = rig.helper.call("thread/queue/add", add("second", "c2")).await["queuedSubmission"]["id"].as_str().unwrap().to_owned();
    assert_eq!(rig.helper.event("thread/queue/changed").await["params"], json!({"threadId":thread}));
    let third = rig.helper.call("thread/queue/add", add("third", "c3")).await["queuedSubmission"]["id"].as_str().unwrap().to_owned();
    let waiting = queue_of(&mut rig, &thread).await;
    assert_eq!(waiting["nextCursor"], Value::Null);
    assert_eq!(waiting["data"].as_array().unwrap().iter().map(|row| row["id"].as_str().unwrap()).collect::<Vec<_>>(), [second.as_str(), third.as_str()]);
    assert_eq!((&waiting["data"][0]["input"], &waiting["data"][0]["clientUserMessageId"]), (&said("second"), &json!("c2")));

    rig.helper.call("thread/queue/reorder", json!({"threadId":thread,"queuedSubmissionIds":[third, second]})).await;
    rig.helper.call("thread/queue/update", json!({"threadId":thread,"queuedSubmissionId":third,"input":said("third, said better")})).await;
    rig.helper.call("thread/queue/delete", json!({"threadId":thread,"queuedSubmissionId":second})).await;
    assert_eq!(queue_of(&mut rig, &thread).await["data"], json!([{"id":third,"input":said("third, said better"),"clientUserMessageId":"c3",
        "createdAt":waiting["data"][1]["createdAt"]}]));
    for stale in [
        ("thread/queue/delete", json!({"threadId":thread,"queuedSubmissionId":second})),
        ("thread/queue/reorder", json!({"threadId":thread,"queuedSubmissionIds":[second]})),
        ("thread/queue/update", json!({"threadId":thread,"queuedSubmissionId":"nobody","input":said("x")})),
    ] {
        assert_eq!(rig.helper.refused(stale.0, stale.1).await["code"], -32602, "{}", stale.0);
    }
    assert_eq!(rig.helper.refused("thread/queue/add", json!({"threadId":thread,"clientUserMessageId":"c","input":[]})).await["code"], -32602);

    // The turn ends well: what waits is the next turn, as the reader's own message.
    agent.reply(&first, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let next = prompted(&mut agent, "third, said better").await;
    rig.helper.event("turn/started").await;
    let sent = rig.helper.event("item/completed").await["params"]["item"].clone();
    assert_eq!((&sent["type"], &sent["clientId"], &sent["content"]), (&json!("userMessage"), &json!("c3"), &said("third, said better")));
    assert_eq!(queue_of(&mut rig, &thread).await["data"], json!([]));

    // A turn that fails leaves what waits where it is, until the reader says go.
    rig.helper.call("thread/queue/add", add("after the failure", "c4")).await;
    agent.fail(&next, -32603, "the model is overloaded").await;
    assert_eq!(rig.helper.event("turn/completed").await["params"]["turn"]["status"], "failed");
    agent.settle().await;
    assert_eq!(queue_of(&mut rig, &thread).await["data"].as_array().unwrap().len(), 1);
    let started = rig.helper.call("thread/queue/start", json!({"threadId":thread})).await;
    let go = prompted(&mut agent, "after the failure").await;
    assert_eq!(rig.helper.event("turn/started").await["params"]["turn"]["id"], started["turn"]["id"]);
    assert_eq!(rig.helper.refused("thread/queue/start", json!({"threadId":thread})).await["code"], -32600, "one turn at a time");
    agent.reply(&go, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;

    // With nothing running there is nothing to wait for.
    rig.helper.call("thread/queue/add", add("at once", "c5")).await;
    let now = prompted(&mut agent, "at once").await;
    agent.reply(&now, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    assert_eq!(rig.helper.refused("thread/queue/start", json!({"threadId":thread})).await["code"], -32602, "nothing waits");
}

#[tokio::test]
async fn what_steers_stops_the_turn_and_goes_next_ahead_of_what_waits() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let idle = rig.helper.refused("turn/steer", json!({"threadId":thread,"input":said("too early"),"clientUserMessageId":"c0"})).await;
    assert_eq!(idle["code"], -32600);

    let (turn, prompt) = rig.turn(&mut agent, &thread, "build everything").await;
    rig.helper.call("thread/queue/add", json!({"threadId":thread,"clientUserMessageId":"c2","input":said("and then the docs")})).await;
    let other = rig.helper.refused("turn/steer", json!({"threadId":thread,"input":said("x"),"expectedTurnId":"another","clientUserMessageId":"c"})).await;
    assert_eq!(other["code"], -32600, "the turn it was meant for is over");
    let steered = rig.helper.call("turn/steer", json!({"threadId":thread,"input":said("only the tests"),"expectedTurnId":turn,"clientUserMessageId":"c3"})).await;
    assert_eq!(steered, json!({"turnId":turn}));
    assert_eq!(agent.expect("session/cancel").await["params"], json!({"sessionId":"s1"}));
    let waiting = rig.helper.call("thread/queue/list", json!({"threadId":thread})).await;
    assert_eq!(waiting["data"].as_array().unwrap().len(), 1, "what steers is on its way and is not listed as waiting");

    agent.reply(&prompt, json!({"stopReason":"cancelled"})).await;
    assert_eq!(rig.helper.event("turn/completed").await["params"]["turn"]["status"], "interrupted");
    // The stopped turn is followed by what steered, and only by that.
    let next = prompted(&mut agent, "only the tests").await;
    let begun = rig.helper.event("turn/started").await["params"]["turn"]["id"].clone();
    assert_ne!(begun, json!(turn));
    assert_eq!(rig.helper.event("item/completed").await["params"]["item"]["clientId"], "c3");
    assert_eq!(rig.helper.call("thread/queue/list", json!({"threadId":thread})).await["data"][0]["input"], said("and then the docs"));
    // That turn ends well, and what waited goes.
    agent.reply(&next, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let last = prompted(&mut agent, "and then the docs").await;
    agent.reply(&last, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    let statuses: Vec<&str> = read["thread"]["turns"].as_array().unwrap().iter().map(|turn| turn["status"].as_str().unwrap()).collect();
    assert_eq!(statuses, ["interrupted", "completed", "completed"]);
}

/// Two finished turns on a new thread.
async fn two_turns(rig: &mut Rig, agent: &mut support::Agent, thread: &str) -> (String, String) {
    let mut turns = Vec::new();
    for (asked, answered) in [("first thing", "Done one."), ("second thing", "Done two.")] {
        let (turn, prompt) = rig.turn(agent, thread, asked).await;
        agent.says("agent_message_chunk", answered).await;
        agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
        rig.helper.event("turn/completed").await;
        turns.push(turn);
    }
    (turns.remove(0), turns.remove(0))
}

#[tokio::test]
async fn a_fork_begins_as_the_conversation_stood_and_its_session_is_told_what_was_said() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let (_, second) = two_turns(&mut rig, &mut agent, &thread).await;

    let forked = rig.helper.call("thread/fork", json!({"threadId":thread,"attachToSource":false,"excludeTurns":true})).await;
    let fork = forked["thread"]["id"].as_str().unwrap().to_owned();
    assert_ne!(fork, thread);
    assert_eq!(forked["thread"]["forkedFromId"], thread.as_str());
    assert_eq!((&forked["thread"]["turns"], &forked["thread"]["status"]), (&json!([]), &json!({"type":"notLoaded"})));
    assert_eq!(forked["thread"]["name"], "first thing", "a fork carries the name of what it came from");
    let read = rig.helper.call("thread/read", json!({"threadId":fork,"includeTurns":true})).await;
    let source = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"], source["thread"]["turns"]);

    // The agent cannot fork a session: the fork gets a new one, told what was said, once.
    let id = rig.helper.send("turn/start", json!({"threadId":fork,"input":said("another way"),"clientUserMessageId":"c"})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, json!({"sessionId":"s2"})).await;
    let prompt = agent.expect("session/prompt").await;
    assert_eq!(prompt["params"]["sessionId"], "s2");
    let blocks = prompt["params"]["prompt"].as_array().unwrap();
    let lead = blocks[0]["text"].as_str().unwrap();
    assert!(lead.contains("# The first request\nfirst thing") && lead.contains("Assistant: Done two."), "{lead}");
    assert_eq!(blocks[1..], [json!({"type":"text","text":"another way"})]);
    assert!(rig.helper.reply(id).await.get("result").is_some());
    agent.session = "s2".into();
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let (_, prompt) = rig.turn(&mut agent, &fork, "go on").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    // The source is as it was.
    assert_eq!(rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await["thread"]["turns"], source["thread"]["turns"]);

    // From before a turn: what came from that turn on is not in the fork.
    let earlier = rig.helper.call("thread/fork", json!({"threadId":thread,"beforeTurnId":second,"attachToSource":true})).await;
    assert_eq!(earlier["thread"]["turns"].as_array().unwrap().len(), 1);
    assert_eq!(earlier["thread"]["turns"][0], source["thread"]["turns"][0]);
    let unknown = rig.helper.refused("thread/fork", json!({"threadId":thread,"beforeTurnId":"no-such-turn"})).await;
    assert_eq!(unknown["code"], -32602);
    let listed = rig.helper.call("thread/list", json!({})).await;
    assert_eq!(listed["data"].as_array().unwrap().len(), 3);
}

#[tokio::test]
async fn an_agent_that_forks_its_own_session_gives_the_fork_all_the_session_held() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({"sessionCapabilities":{"fork":{}}}), json!({"sessionId":"s1"})).await;
    two_turns(&mut rig, &mut agent, &thread).await;
    let id = rig.helper.send("thread/fork", json!({"threadId":thread,"excludeTurns":true})).await;
    let asked = agent.expect("session/fork").await;
    assert_eq!(asked["params"], json!({"sessionId":"s1","cwd":rig.cwd,"mcpServers":[]}));
    agent.reply(&asked, json!({"sessionId":"s7"})).await;
    let fork = rig.helper.reply(id).await["result"]["thread"]["id"].as_str().unwrap().to_owned();
    assert_eq!(rig.helper.call("thread/read", json!({"threadId":fork,"includeTurns":false})).await["thread"]["status"], json!({"type":"idle"}));
    // Nothing needs saying again: the prompt is the reader's message alone, on the forked session.
    agent.session = "s7".into();
    let (_, prompt) = rig.turn(&mut agent, &fork, "another way").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
}

#[tokio::test]
async fn the_agents_commands_are_said_and_its_own_compaction_is_a_turn_that_is_nothing_else() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    agent.update(json!({"sessionUpdate":"available_commands_update","availableCommands":[
        {"name":"compact","description":"Clear history but keep a summary","input":{"hint":"[instructions]"}},
        {"name":"/review","description":"Review a pull request"},
        {"name":"two words","description":"not a command a reader can type"},
        {"description":"nameless"}]})).await;
    let listed = json!([{"name":"compact","description":"Clear history but keep a summary","hint":"[instructions]"},
        {"name":"review","description":"Review a pull request","hint":null}]);
    assert_eq!(rig.helper.event("thread/agentCommands/updated").await["params"], json!({"threadId":thread,"agentCommands":listed}));
    assert_eq!(rig.helper.call("thread/read", json!({"threadId":thread})).await["thread"]["agentCommands"], listed);
    two_turns(&mut rig, &mut agent, &thread).await;
    rig.helper.settle().await;

    let mark = rig.helper.log.len();
    assert_eq!(rig.helper.call("thread/compact/start", json!({"threadId":thread})).await, json!({}));
    let prompt = prompted(&mut agent, "/compact").await;
    let begun = rig.helper.event("turn/started").await["params"]["turn"]["id"].clone();
    let opened = rig.helper.event("item/started").await["params"]["item"].clone();
    assert_eq!(opened["type"], "contextCompaction");
    assert_eq!(rig.helper.refused("turn/start", json!({"threadId":thread,"input":said("wait")})).await["code"], -32600);
    // What the agent does and says on the way is the compaction, not steps of their own.
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"c1","title":"compact","kind":"other","status":"in_progress"})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"c1","status":"completed"})).await;
    agent.says("agent_thought_chunk", "What matters so far").await;
    agent.says("agent_message_chunk", "Compacted.").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    assert_eq!(rig.helper.event("thread/compacted").await["params"], json!({"threadId":thread,"turnId":begun}));
    let events = rig.helper.events(mark);
    assert_eq!(events, ["thread/status/changed", "turn/started", "item/started", "item/completed", "turn/completed", "thread/compacted"]);
    assert_eq!(rig.helper.completed(mark)[0]["id"], opened["id"]);
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    let last = read["thread"]["turns"].as_array().unwrap().last().unwrap().clone();
    assert_eq!((last["items"].as_array().unwrap().len(), &last["items"][0]["type"], &last["status"]), (1, &json!("contextCompaction"), &json!("completed")));
    // The session is the same one, and nothing is said to it twice.
    let (_, prompt) = rig.turn(&mut agent, &thread, "go on").await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
}

#[tokio::test]
async fn the_commands_an_agent_last_listed_are_shown_before_a_session_and_a_restored_session_lists_its_own() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({"loadSession":true}), json!({"sessionId":"sess-1"})).await;
    agent.update(json!({"sessionUpdate":"available_commands_update","availableCommands":[{"name":"review","description":"Review a pull request"}]})).await;
    let listed = json!([{"name":"review","description":"Review a pull request","hint":null}]);
    assert_eq!(rig.helper.event("thread/agentCommands/updated").await["params"]["agentCommands"], listed);
    rig.helper.settle().await;
    rig.serving.abort();
    let _ = (&mut rig.serving).await;
    let _gone = (rig, agent);

    // Another process and no session yet: what the agent last listed stands in, and reading starts nothing.
    let mut rig = Rig::open(home.path());
    assert_eq!(rig.helper.call("thread/read", json!({"threadId":thread})).await["thread"]["agentCommands"], listed);
    assert!(rig.no_agent(), "reading starts nothing");
    // What the restored session lists while it is being loaded is the thread's from then on.
    let id = rig.helper.send("thread/resume", json!({"threadId":thread,"excludeTurns":true})).await;
    let mut agent = rig.agent().await;
    agent.session = "sess-1".into();
    agent.greet(json!({"loadSession":true})).await;
    let load = agent.expect("session/load").await;
    agent.update(json!({"sessionUpdate":"available_commands_update","availableCommands":[{"name":"init","description":"Write the project's notes"}]})).await;
    agent.settle().await;
    agent.reply(&load, json!({})).await;
    let own = json!([{"name":"init","description":"Write the project's notes","hint":null}]);
    assert_eq!(rig.helper.reply(id).await["result"]["thread"]["agentCommands"], own);
    assert_eq!(rig.helper.call("thread/read", json!({"threadId":thread})).await["thread"]["agentCommands"], own);
}

#[tokio::test]
async fn an_agent_with_no_command_for_it_is_compacted_by_a_new_session_told_what_was_said() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({"sessionCapabilities":{"close":{}}}), json!({"sessionId":"s1"})).await;
    // Nothing said yet: nothing to make room in, and nothing is done.
    assert_eq!(rig.helper.call("thread/compact/start", json!({"threadId":thread})).await, json!({}));
    two_turns(&mut rig, &mut agent, &thread).await;
    agent.update(json!({"sessionUpdate":"usage_update","used":150000,"size":200000})).await;
    rig.helper.event("thread/tokenUsage/updated").await;

    let mark = rig.helper.log.len();
    let id = rig.helper.send("thread/compact/start", json!({"threadId":thread})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, json!({"sessionId":"s2"})).await;
    assert_eq!(agent.expect("session/close").await["params"], json!({"sessionId":"s1"}));
    assert_eq!(rig.helper.reply(id).await["result"], json!({}));
    let done = rig.helper.event("thread/compacted").await["params"].clone();
    assert_eq!(done["threadId"], thread.as_str());
    assert_eq!(rig.helper.said(mark, "turn/completed")[0]["turn"]["id"], done["turnId"]);
    assert_eq!(rig.helper.completed(mark)[0]["type"], "contextCompaction");
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"].as_array().unwrap().len(), 3);
    assert_eq!(read["thread"]["tokenUsage"]["last"]["totalTokens"], 0, "the context in use was the old session's");
    assert_eq!(read["thread"]["status"], json!({"type":"idle"}), "the conversation stays loaded");

    let turn = rig.helper.send("turn/start", json!({"threadId":thread,"input":said("go on")})).await;
    let prompt = agent.expect("session/prompt").await;
    assert_eq!(prompt["params"]["sessionId"], "s2");
    let lead = prompt["params"]["prompt"][0]["text"].as_str().unwrap();
    assert!(lead.contains("User: second thing") && lead.contains("Assistant: Done two."), "{lead}");
    assert_eq!(prompt["params"]["prompt"][1], json!({"type":"text","text":"go on"}));
    assert!(rig.helper.reply(turn).await.get("result").is_some());
}

#[tokio::test]
async fn a_conversation_another_led_to_is_known_by_what_was_asked_and_not_by_what_pocket_put_ahead_of_it() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let sent = "<pocket-context kind=\"handoff\" from=\"Codex\" agent=\"codex\" title=\"Fix the login page\">\nWhat was said there follows.\n</pocket-context>\n\nWrite the tests\nfor the form";
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":said(sent)})).await;
    // The agent is given all of it; the reader's list shows what was asked.
    let prompt = prompted(&mut agent, sent).await;
    assert!(rig.helper.reply(id).await.get("result").is_some());
    assert_eq!(rig.helper.event("thread/name/updated").await["params"]["threadName"], "Write the tests");
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!((&read["thread"]["name"], &read["thread"]["preview"]), (&json!("Write the tests"), &json!("Write the tests\nfor the form")));
    assert_eq!(read["thread"]["turns"][0]["items"][0]["content"], said(sent), "the message itself is kept as it was sent");
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
}

#[tokio::test]
async fn every_session_is_given_pockets_own_tools_where_the_helper_offers_them() {
    let home = tempfile::tempdir().unwrap();
    let (launcher, launched) = tokio::sync::mpsc::unbounded_channel();
    let collab = pocket_acp_adapter::Collab { command: "C:/Pocket/pocket-agent.exe".into(), args: vec!["collab-mcp".into(), "--state".into(), "C:/state".into()] };
    let config = pocket_acp_adapter::AgentConfig { collab: Some(collab), ..support::config() };
    let options = pocket_acp_adapter::Options { home: home.path().to_path_buf(), config, launcher: support::pipes(launcher) };
    let mut rig = Rig::with(options, launched);
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, json!({"sessionId":"s1"})).await;
    let thread = rig.helper.reply(id).await["result"]["thread"]["id"].as_str().unwrap().to_owned();
    // The server is told which conversation is asking, so that what it starts is that conversation's.
    assert_eq!(new["params"]["mcpServers"], json!([{"name":"pocket","command":"C:/Pocket/pocket-agent.exe",
        "args":["collab-mcp","--state","C:/state","--agent","claude","--thread",thread],"env":[]}]));
}

#[tokio::test]
async fn conversations_are_listed_newest_first_in_pages_and_can_be_named_and_put_away() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (first, mut agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let mut threads = vec![first];
    for session in ["s2", "s3"] {
        let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
        let new = agent.expect("session/new").await;
        agent.reply(&new, json!({"sessionId":session})).await;
        threads.push(rig.helper.reply(id).await["result"]["thread"]["id"].as_str().unwrap().to_owned());
    }
    // Each gets a turn, so each has a name; the order of the list is then set by hand.
    for (thread, (session, words)) in threads.iter().zip([("s1", "alpha report"), ("s2", "beta notes"), ("s3", "gamma report")]) {
        agent.session = session.into();
        let (_, prompt) = rig.turn(&mut agent, thread, words).await;
        agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
        rig.helper.event("turn/completed").await;
    }
    let listed = rig.helper.call("thread/list", json!({"limit":2,"sortKey":"created_at","sortDirection":"asc"})).await;
    let ids = |page: &Value| -> Vec<String> { page["data"].as_array().unwrap().iter().map(|row| row["id"].as_str().unwrap().to_owned()).collect() };
    let mut seen = ids(&listed);
    let cursor = listed["nextCursor"].as_str().expect("a second page").to_owned();
    let rest = rig.helper.call("thread/list", json!({"limit":2,"sortKey":"created_at","sortDirection":"asc","cursor":cursor})).await;
    assert_eq!(rest["nextCursor"], Value::Null);
    seen.extend(ids(&rest));
    let mut all = threads.clone();
    all.sort();
    let mut paged = seen.clone();
    paged.sort();
    assert_eq!((seen.len(), paged), (3, all), "every thread once across the pages");
    let newest = rig.helper.call("thread/list", json!({})).await;
    let times: Vec<i64> = newest["data"].as_array().unwrap().iter().map(|row| row["updatedAt"].as_i64().unwrap()).collect();
    assert!(times.windows(2).all(|pair| pair[0] >= pair[1]), "{times:?}");
    assert!(newest["data"].as_array().unwrap().iter().all(|row| row["turns"] == json!([]) && row["status"]["type"] == "idle"));

    let found = rig.helper.call("thread/list", json!({"searchTerm":"REPORT"})).await;
    assert_eq!(found["data"].as_array().unwrap().len(), 2);
    assert_eq!(rig.helper.call("thread/list", json!({"cwd":"C:/elsewhere"})).await["data"], json!([]));
    assert_eq!(rig.helper.call("thread/list", json!({"cwd":rig.cwd})).await["data"].as_array().unwrap().len(), 3);
    assert_eq!(rig.helper.call("thread/list", json!({"modelProviders":["openai"]})).await["data"], json!([]));

    // A name the reader gives stays, whatever title the agent thinks of afterwards.
    assert_eq!(rig.helper.call("thread/name/set", json!({"threadId":threads[1],"name":"Beta, renamed"})).await, json!({}));
    assert_eq!(rig.helper.event("thread/name/updated").await["params"], json!({"threadId":threads[1],"threadName":"Beta, renamed"}));
    agent.session = "s2".into();
    agent.update(json!({"sessionUpdate":"session_info_update","title":"A title of the agent's"})).await;
    agent.settle().await;
    let read = rig.helper.call("thread/read", json!({"threadId":threads[1]})).await;
    assert_eq!(read["thread"]["name"], "Beta, renamed");
    assert_eq!(rig.helper.call("thread/list", json!({"searchTerm":"renamed"})).await["data"][0]["id"], threads[1].as_str());

    assert_eq!(rig.helper.call("thread/archive", json!({"threadId":threads[2]})).await, json!({}));
    assert_eq!(rig.helper.event("thread/archived").await["params"], json!({"threadId":threads[2]}));
    assert_eq!(rig.helper.call("thread/list", json!({"archived":false})).await["data"].as_array().unwrap().len(), 2);
    assert_eq!(ids(&rig.helper.call("thread/list", json!({"archived":true})).await), [threads[2].clone()]);
    rig.helper.call("thread/unarchive", json!({"threadId":threads[2]})).await;
    rig.helper.event("thread/unarchived").await;
    assert_eq!(rig.helper.call("thread/list", json!({})).await["data"].as_array().unwrap().len(), 3);
    let mut loaded = threads.clone();
    loaded.sort();
    assert_eq!(rig.helper.call("thread/loaded/list", json!({"limit":100})).await["data"], json!(loaded));
    // All of it is there for the next process.
    let mut next = Rig::open(home.path());
    assert_eq!(next.helper.call("thread/read", json!({"threadId":threads[1]})).await["thread"]["name"], "Beta, renamed");
    assert_eq!(next.helper.call("thread/list", json!({})).await["data"].as_array().unwrap().len(), 3);
}

#[tokio::test]
async fn a_step_is_said_once_it_can_be_told_what_it_is() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({"promptCapabilities":{"image":true}}), json!({"sessionId":"s1"})).await;

    // A picture goes to the agent as data, a mention as a link; the item keeps what was sent.
    let picture = home.path().join("shot.png");
    std::fs::write(&picture, [0x89, b'P', b'N', b'G', 13, 10, 26, 10, 1, 2, 3]).unwrap();
    let input = json!([{"type":"text","text":"look at this","text_elements":[]},{"type":"localImage","path":picture},
        {"type":"mention","name":"notes.txt","path":"/work/my notes.txt"}]);
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"clientUserMessageId":"c9"})).await;
    let prompt = agent.expect("session/prompt").await;
    assert_eq!(prompt["params"]["prompt"], json!([{"type":"text","text":"look at this"},
        {"type":"image","data":"iVBORw0KGgoBAgM=","mimeType":"image/png"},
        {"type":"resource_link","name":"notes.txt","uri":"file:///work/my%20notes.txt"}]));
    rig.helper.reply(id).await;
    assert_eq!(rig.helper.event("item/completed").await["params"]["item"]["content"], input);
    let mark = rig.helper.log.len();

    // As Claude Code streams a command: announced before its arguments, which is too early to show.
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-1","title":"Terminal","kind":"execute","status":"pending","rawInput":{},
        "_meta":{"claudeCode":{"toolName":"Bash"}}})).await;
    agent.settle().await;
    rig.helper.settle().await;
    assert!(rig.helper.said(mark, "item/started").is_empty(), "shown before it could be told what it runs");
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","title":"`cargo test`","rawInput":{"command":"cargo test","description":"Run the tests"},
        "content":content("Run the tests")})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-1","status":"failed","content":content("```console\n1 test failed\n```"),
        "rawOutput":{"exit_code":101}})).await;
    // An edit that never shows a diff is a tool like any other; a delete with one is a file change.
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-2","title":"Edit notebook","kind":"edit","status":"in_progress","rawInput":{"cell":3}})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"call-2","status":"completed","rawOutput":"cell 3 replaced"})).await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-3","title":"Delete old.txt","kind":"delete","status":"completed",
        "content":[{"type":"diff","path":"/work/old.txt","oldText":"gone\n","newText":""}]})).await;
    // A tool that fails says why; one with very long output is cut, not dropped.
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-4","title":"Search the web","kind":"fetch","status":"failed","content":content("network unreachable")})).await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"call-5","title":"cat huge.log","kind":"execute","status":"completed","content":content(&"x".repeat(5 * 1024 * 1024))})).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn","usage":{"inputTokens":900,"outputTokens":80,"cachedReadTokens":300,"totalTokens":980}})).await;
    rig.helper.event("turn/completed").await;

    let started = rig.helper.said(mark, "item/started");
    assert_eq!((&started[0]["item"]["command"], &started[0]["item"]["aggregatedOutput"]), (&json!("cargo test"), &Value::Null));
    let items = rig.helper.completed(mark);
    assert_eq!((&items[0]["status"], &items[0]["exitCode"], &items[0]["aggregatedOutput"]), (&json!("failed"), &json!(101), &json!("1 test failed\n")));
    assert_eq!((&items[1]["type"], &items[1]["tool"], &items[1]["arguments"]), (&json!("mcpToolCall"), &json!("Edit notebook"), &json!({"cell":3})));
    assert_eq!(items[1]["result"]["content"][0]["text"], "cell 3 replaced");
    assert_eq!(items[2]["changes"], json!([{"path":"/work/old.txt","kind":{"type":"delete"},"diff":"@@ -1,1 +0,0 @@\n-gone\n"}]));
    assert_eq!((&items[3]["status"], &items[3]["error"], &items[3]["result"]), (&json!("failed"), &json!({"message":"network unreachable"}), &Value::Null));
    assert_eq!(items[4]["pocketOutputTruncated"], true);
    assert!(items[4]["aggregatedOutput"].as_str().unwrap().len() < 300 * 1024);
    let usage = rig.helper.said(mark, "thread/tokenUsage/updated")[0]["tokenUsage"].clone();
    assert_eq!(usage["total"], json!({"inputTokens":900,"cachedInputTokens":300,"outputTokens":80,"reasoningOutputTokens":0,"totalTokens":980}));
    // Every frame stayed within what the Runtime Host accepts, and the whole turn can be read.
    assert!(rig.helper.log.iter().all(|frame| frame.to_string().len() < 4 * 1024 * 1024));
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":true})).await;
    assert_eq!(read["thread"]["turns"][0]["items"].as_array().unwrap().len(), 6);

    // An agent that takes no pictures is not sent one.
    let other = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(other.path());
    let (thread, _agent) = rig.start(json!({}), json!({"sessionId":"s1"})).await;
    let error = rig.helper.refused("turn/start", json!({"threadId":thread,"input":[{"type":"localImage","path":picture}]})).await;
    assert_eq!(error["code"], -32602);
    assert!(rig.helper.refused("turn/start", json!({"threadId":thread,"input":[]})).await["message"].is_string());
}

/// The modes Claude Code offers, the older way of saying them.
fn modes(current: &str) -> Value {
    json!({"currentModeId":current,"availableModes":[
        {"id":"default","name":"Manual","description":"Always ask before making changes"},
        {"id":"plan","name":"Plan","description":"Create a plan before making changes"},
        {"id":"bypassPermissions","name":"Bypass permissions","description":"Accepts all permissions"}]})
}

/// The same modes as a config option, which does not describe them.
fn mode_option(current: &str) -> Value {
    json!({"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":current,"options":[
        {"value":"default","name":"Manual"},{"value":"plan","name":"Plan"},{"value":"bypassPermissions","name":"Bypass permissions"}]})
}

fn offered(current: &str) -> Value {
    json!({"current":current,"available":[
        {"id":"default","name":"Manual","description":"Always ask before making changes"},
        {"id":"plan","name":"Plan","description":"Create a plan before making changes"},
        {"id":"bypassPermissions","name":"Bypass permissions","description":"Accepts all permissions"}]})
}

const MODE_UPDATED: &str = "thread/agentMode/updated";

#[tokio::test]
async fn a_threads_mode_is_read_set_and_kept_for_its_next_session() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (thread, mut agent) = rig.start(json!({}), json!({"sessionId":"s1","modes":modes("bypassPermissions")})).await;
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(read["thread"]["agentModes"], offered("bypassPermissions"));
    assert_eq!(rig.helper.call("thread/list", json!({})).await["data"][0]["agentModes"]["current"], "bypassPermissions");

    // The reader chooses to be asked: the agent is told, and the change is said.
    let mark = rig.helper.log.len();
    let id = rig.helper.send("thread/settings/update", json!({"threadId":thread,"agentMode":"default"})).await;
    let set = agent.expect("session/set_mode").await;
    assert_eq!(set["params"], json!({"sessionId":"s1","modeId":"default"}));
    agent.reply(&set, json!({})).await;
    assert_eq!(rig.helper.reply(id).await["result"], json!({}));
    assert_eq!(rig.helper.said(mark, MODE_UPDATED), [json!({"threadId":thread,"agentModes":offered("default")})]);

    // The mode it is in asks the agent nothing; one it does not offer, or none, is refused.
    rig.helper.call("thread/settings/update", json!({"threadId":thread,"agentMode":"default"})).await;
    let error = rig.helper.refused("thread/settings/update", json!({"threadId":thread,"agentMode":"yolo"})).await;
    assert_eq!(error["code"], -32602);
    assert!(error["message"].as_str().unwrap().contains("yolo"));
    assert_eq!(rig.helper.refused("thread/settings/update", json!({"threadId":thread})).await["code"], -32602);
    assert_eq!(rig.helper.said(mark, MODE_UPDATED).len(), 1);

    // The agent changing its own mode is said too.
    let mark = rig.helper.log.len();
    agent.update(json!({"sessionUpdate":"current_mode_update","currentModeId":"plan"})).await;
    agent.settle().await;
    rig.helper.settle().await;
    assert_eq!(rig.helper.said(mark, MODE_UPDATED), [json!({"threadId":thread,"agentModes":offered("plan")})]);

    // A mode the agent will not change to stays what it was, and the reader is told why.
    let id = rig.helper.send("thread/settings/update", json!({"threadId":thread,"agentMode":"bypassPermissions"})).await;
    let set = agent.expect("session/set_mode").await;
    agent.fail(&set, -32603, "Not allowed here").await;
    let refused = rig.helper.reply(id).await["error"].clone();
    assert_eq!(refused["code"], -32001);
    assert!(refused["message"].as_str().unwrap().contains("Not allowed here"));
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(read["thread"]["agentModes"]["current"], "plan");
    drop(rig);

    // The next process knows the thread's mode and the agent's modes before any session, and
    // takes a new choice for the session the thread gets.
    let mut rig = Rig::open(home.path());
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(read["thread"]["agentModes"], offered("plan"));
    let mark = rig.helper.log.len();
    rig.helper.call("thread/settings/update", json!({"threadId":thread,"agentMode":"default"})).await;
    assert_eq!(rig.helper.said(mark, MODE_UPDATED), [json!({"threadId":thread,"agentModes":offered("default")})]);
    assert_eq!(rig.helper.refused("thread/settings/update", json!({"threadId":thread,"agentMode":"yolo"})).await["code"], -32602);
    assert!(rig.no_agent());

    // A new session opens in the agent's default: it is put in the thread's mode before anything is asked of it.
    let id = rig.helper.send("thread/resume", json!({"threadId":thread})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({})).await;
    let new = agent.expect("session/new").await;
    agent.session = "s2".into();
    agent.reply(&new, json!({"sessionId":"s2","modes":modes("bypassPermissions")})).await;
    let set = agent.expect("session/set_mode").await;
    assert_eq!(set["params"], json!({"sessionId":"s2","modeId":"default"}));
    agent.reply(&set, json!({})).await;
    let resumed = rig.helper.reply(id).await["result"].clone();
    assert_eq!(resumed["thread"]["agentModes"], offered("default"));
}

#[tokio::test]
async fn a_mode_said_as_a_config_option_is_set_through_it_and_a_plan_preset_gives_the_mode_back() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    // Claude Code says its modes both ways; the option sets them, the older list describes them.
    let opened = json!({"sessionId":"s1","configOptions":[mode_option("bypassPermissions")],"modes":modes("bypassPermissions")});
    let id = rig.helper.send("thread/start", json!({"cwd":rig.cwd})).await;
    let mut agent = rig.agent().await;
    agent.greet(json!({})).await;
    let new = agent.expect("session/new").await;
    agent.reply(&new, opened).await;
    let started = rig.helper.reply(id).await["result"].clone();
    let thread = started["thread"]["id"].as_str().unwrap().to_owned();
    assert_eq!(started["thread"]["agentModes"], offered("bypassPermissions"));

    let mark = rig.helper.log.len();
    let id = rig.helper.send("thread/settings/update", json!({"threadId":thread,"agentMode":"default"})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"], json!({"sessionId":"s1","configId":"mode","value":"default"}));
    agent.reply(&set, json!({"configOptions":[mode_option("default")]})).await;
    assert_eq!(rig.helper.reply(id).await["result"], json!({}));
    // The agent then says the same change the older way: it is one change, said once.
    agent.update(json!({"sessionUpdate":"current_mode_update","currentModeId":"default"})).await;
    agent.settle().await;
    rig.helper.settle().await;
    assert_eq!(rig.helper.said(mark, MODE_UPDATED), [json!({"threadId":thread,"agentModes":offered("default")})]);

    // A plan preset puts the session in the agent's plan mode for that turn...
    let input = json!([{"type":"text","text":"plan it"}]);
    let preset = |mode: &str| json!({"mode":mode,"settings":{"model":"default","reasoning_effort":null,"developer_instructions":null}});
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"collaborationMode":preset("plan")})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"]["value"], "plan");
    agent.reply(&set, json!({"configOptions":[mode_option("plan")]})).await;
    let prompt = agent.expect("session/prompt").await;
    rig.helper.reply(id).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    // ...and the next turn without one puts it back where the reader had it.
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"collaborationMode":preset("default")})).await;
    let set = agent.expect("session/set_config_option").await;
    assert_eq!(set["params"]["value"], "default");
    agent.reply(&set, json!({"configOptions":[mode_option("default")]})).await;
    let prompt = agent.expect("session/prompt").await;
    rig.helper.reply(id).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;

    // Plan chosen by the reader is the thread's mode: a turn without a preset leaves it.
    let id = rig.helper.send("thread/settings/update", json!({"threadId":thread,"agentMode":"plan"})).await;
    let set = agent.expect("session/set_config_option").await;
    agent.reply(&set, json!({"configOptions":[mode_option("plan")]})).await;
    rig.helper.reply(id).await;
    let id = rig.helper.send("turn/start", json!({"threadId":thread,"input":input,"collaborationMode":preset("default")})).await;
    let prompt = agent.expect("session/prompt").await;
    rig.helper.reply(id).await;
    agent.reply(&prompt, json!({"stopReason":"end_turn"})).await;
    rig.helper.event("turn/completed").await;
    let read = rig.helper.call("thread/read", json!({"threadId":thread,"includeTurns":false})).await;
    assert_eq!(read["thread"]["agentModes"]["current"], "plan");
}

#[tokio::test]
async fn a_session_the_agent_kept_of_a_conversation_begun_elsewhere_is_brought_in_with_what_was_said_and_goes_on_in_it() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let capabilities = json!({"loadSession":true,"sessionCapabilities":{"list":{},"resume":{},"close":{}}});
    let (here, mut agent) = rig.start(capabilities.clone(), json!({"sessionId":"here","configOptions":options("sonnet", "medium")})).await;
    // The sessions the agent keeps, each with the thread it already is here where it is one.
    let id = rig.helper.send("thread/import/list", json!({"cwd":rig.cwd})).await;
    let list = agent.expect("session/list").await;
    assert_eq!(list["params"], json!({"cwd":rig.cwd}));
    agent.reply(&list, json!({"sessions":[
        {"sessionId":"cli-1","cwd":rig.cwd,"title":"Fix the build","updatedAt":"2026-12-22T07:46:31.449Z"},
        {"sessionId":"here","cwd":rig.cwd,"title":"Begun here","updatedAt":"2026-12-21T00:00:00Z"},
        {"sessionId":"lines","cwd":rig.cwd,"title":"Look at\n\tthe log\u{1b}[0m  please"},
        {"sessionId":"","cwd":rig.cwd},{"sessionId":"no-cwd"}],"nextCursor":"offset:50"})).await;
    let listed = rig.helper.reply(id).await["result"].clone();
    // A title said over several lines is one line here, as it can be sent back.
    assert_eq!(listed, json!({"data":[
        {"sessionId":"cli-1","cwd":rig.cwd,"title":"Fix the build","updatedAt":1797925591_i64,"threadId":null},
        {"sessionId":"here","cwd":rig.cwd,"title":"Begun here","updatedAt":1797811200_i64,"threadId":here},
        {"sessionId":"lines","cwd":rig.cwd,"title":"Look at the log [0m please","updatedAt":null,"threadId":null}],"nextCursor":"offset:50"}));
    // Brought in: the agent replays it as it loads it, and that becomes the thread's turns, one for each message of the reader's.
    let mark = rig.helper.log.len();
    let id = rig.helper.send("thread/import", json!({"sessionId":"cli-1","cwd":rig.cwd,"title":"Fix the build","updatedAt":1797925591_i64})).await;
    let load = agent.expect("session/load").await;
    assert_eq!(load["params"], json!({"sessionId":"cli-1","cwd":rig.cwd,"mcpServers":[]}));
    agent.session = "cli-1".into();
    agent.says("user_message_chunk", "Why does the build ").await;
    agent.says("user_message_chunk", "fail?").await;
    agent.says("agent_thought_chunk", "Look at the log first.").await;
    agent.update(json!({"sessionUpdate":"tool_call","toolCallId":"t1","title":"npm run build","kind":"execute","status":"pending","rawInput":{"command":"npm run build"}})).await;
    agent.update(json!({"sessionUpdate":"tool_call_update","toolCallId":"t1","status":"completed","rawOutput":{"output":"error TS2345","exit_code":1}})).await;
    agent.says("agent_message_chunk", "A type error in main.ts.").await;
    agent.update(json!({"sessionUpdate":"usage_update","used":10,"size":100})).await;
    agent.says("user_message_chunk", "Fix it").await;
    agent.says("agent_message_chunk", "Fixed.").await;
    agent.reply(&load, json!({"configOptions":options("opus", "high")})).await;
    let close = agent.expect("session/close").await;
    assert_eq!(close["params"], json!({"sessionId":"cli-1"}));
    agent.reply(&close, json!({})).await;
    let imported = rig.helper.reply(id).await["result"].clone();
    let thread = imported["thread"].clone();
    let new = thread["id"].as_str().unwrap().to_owned();
    assert_eq!((&imported["imported"], &thread["name"], &thread["preview"], &thread["imported"], &thread["updatedAt"], &thread["model"]),
        (&json!(true), &json!("Fix the build"), &json!("Why does the build fail?"), &json!(true), &json!(1797925591_i64), &json!("opus")));
    assert_eq!(rig.helper.said(mark, "thread/started").iter().map(|said| said["thread"]["id"].clone()).collect::<Vec<_>>(), [json!(new)]);
    let read = rig.helper.call("thread/read", json!({"threadId":new,"includeTurns":true})).await;
    let turns = read["thread"]["turns"].as_array().unwrap().clone();
    let kinds = |turn: &Value| turn["items"].as_array().unwrap().iter().map(|item| item["type"].as_str().unwrap().to_owned()).collect::<Vec<_>>();
    assert_eq!(turns.len(), 2);
    assert_eq!(kinds(&turns[0]), ["userMessage", "reasoning", "commandExecution", "agentMessage"]);
    assert_eq!(turns[0]["items"][0]["content"], json!([{"type":"text","text":"Why does the build fail?"}]));
    assert_eq!((&turns[0]["items"][2]["command"], &turns[0]["items"][2]["status"]), (&json!("npm run build"), &json!("completed")));
    assert_eq!((&turns[0]["items"][3]["text"], &turns[0]["items"][3]["phase"], &turns[0]["status"]), (&json!("A type error in main.ts."), &json!("final_answer"), &json!("completed")));
    assert_eq!(kinds(&turns[1]), ["userMessage", "agentMessage"]);
    // Nothing of it ran as a turn anyone was told of, and no session was kept open for it.
    assert!(rig.helper.said(mark, "turn/started").is_empty() && rig.helper.call("thread/loaded/list", json!({})).await["data"] == json!([here]));
    // Asked again, it is the thread it already is.
    let again = rig.helper.call("thread/import", json!({"sessionId":"cli-1","cwd":rig.cwd})).await;
    assert_eq!((&again["imported"], &again["thread"]["id"]), (&json!(false), &json!(new)));
    // The next turn goes on in that same session, which knows all that was said: nothing is carried into the prompt.
    let id = rig.helper.send("turn/start", json!({"threadId":new,"input":[{"type":"text","text":"and the tests?"}]})).await;
    let resume = agent.expect("session/resume").await;
    assert_eq!(resume["params"]["sessionId"], "cli-1");
    agent.reply(&resume, json!({"configOptions":options("opus", "high")})).await;
    let prompt = agent.expect("session/prompt").await;
    assert_eq!(prompt["params"]["prompt"], json!([{"type":"text","text":"and the tests?"}]));
    assert!(rig.helper.reply(id).await.get("result").is_some());
}

#[tokio::test]
async fn an_agent_that_keeps_no_sessions_to_list_has_none_to_bring_in() {
    let home = tempfile::tempdir().unwrap();
    let mut rig = Rig::open(home.path());
    let (_thread, _agent) = rig.start(json!({"loadSession":true}), json!({"sessionId":"s1"})).await;
    let refused = rig.helper.refused("thread/import/list", json!({})).await;
    assert_eq!((&refused["code"], &refused["data"]["reason"]), (&json!(-32001), &json!("unsupported")));
    assert_eq!(rig.helper.refused("thread/import", json!({"cwd":rig.cwd})).await["code"], -32602);
}
