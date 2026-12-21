use super::super::tests::{fixture, peer};
use super::*;
use crate::native::{NativeRole, test_peer::{self, Peer}};

/// What the adapter serves of Codex's protocol.
const SERVED: [&str; 13] = ["thread/start", "thread/read", "thread/list", "thread/loaded/list", "thread/resume", "thread/unsubscribe",
    "thread/name/set", "thread/archive", "thread/unarchive", "turn/start", "turn/interrupt", "model/list", "initialize"];

fn agent_home(b: &Broker, agent: &str) -> PathBuf {
    let home = agents::home(&b.state_dir, agent);
    std::fs::create_dir_all(&home).unwrap();
    std::fs::write(home.join("agent.json"), json!({"id":agent,"name":"Claude Code","command":"claude-agent-acp","args":[],"env":{}}).to_string()).unwrap();
    home
}
/// An adapter's Host as the broker holds it, answered by the test.
pub(in crate::broker) async fn agent_peer(b: &Broker, id: &str, agent: &str) -> (Peer, String) {
    let home = agent_home(b, agent);
    let store = storage::config_store(&home).unwrap();
    let (mut connected, native) = test_peer::connect(id, "cli", &home, b.native_events.clone()).await;
    connected.capabilities.0.retain(|method, _| SERVED.contains(&method.as_str()));
    // Codex's request for a thread's settings, with the one field the adapter gives it.
    connected.capabilities.0.insert("thread/settings/update".into(), ["threadId", "agentMode"].into_iter().map(str::to_owned).collect());
    connected.role = NativeRole::ManagedHost { generation: "g".into(), reconciliation_required: false }.for_agent(agent, "Claude Code");
    b.agents.known(Some(id), &store, agent);
    b.add_runtime(connected).await.unwrap();
    (native, store)
}
/// A runtime answered the way an idle one would, with what it was asked kept.
struct Served {
    task: tokio::task::JoinHandle<Peer>,
    stop: tokio::sync::oneshot::Sender<()>,
    asked: Arc<std::sync::Mutex<Vec<Value>>>,
}
impl Served {
    fn asked(&self, method: &str) -> Vec<Value> {
        self.asked.lock().unwrap().iter().filter(|request| request["method"] == method).map(|request| request["params"].clone()).collect()
    }
    /// The runtime again, for a test that answers it by hand.
    async fn stop(self) -> Peer {
        let _ = self.stop.send(());
        self.task.await.unwrap()
    }
}
fn serve(native: Peer, threads: Value) -> Served {
    serve_loaded(native, threads, json!([]))
}
/// The same, with these threads loaded: what a write to one of them needs.
fn serve_loaded(mut native: Peer, threads: Value, loaded: Value) -> Served {
    let asked = Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = asked.clone();
    let (stop, mut stopped) = tokio::sync::oneshot::channel();
    let task = tokio::spawn(async move {
        loop {
            let request = tokio::select! { _ = &mut stopped => return native, request = native.recv() => request };
            seen.lock().unwrap().push(request.clone());
            let result = match request["method"].as_str() {
                Some("thread/loaded/list") => json!({"data":loaded,"nextCursor":null}),
                Some("thread/list") => json!({"data":threads,"nextCursor":null}),
                Some("thread/read") => json!({"thread":{"id":request["params"]["threadId"],"cwd":"C:/work","status":{"type":"idle"}}}),
                _ => json!({}),
            };
            native.reply(&request, result).await;
        }
    });
    Served { task, stop, asked }
}
pub(in crate::broker) fn code(result: Result<Value>) -> &'static str {
    crate::error::code(&result.unwrap_err()).as_str()
}
fn ids(rows: &Value) -> Vec<&str> {
    rows.as_array().unwrap().iter().filter_map(|row| row["id"].as_str()).collect()
}

#[test]
fn an_agents_host_is_neither_the_assistants_runtime_nor_a_codex_cli() {
    let hosted = NativeRole::ManagedHost { generation: "g".into(), reconciliation_required: true };
    let agent = hosted.for_agent("claude", "Claude Code");
    assert_eq!((agent.agent(), agent.agent_name()), (Some("claude"), Some("Claude Code")));
    for packaged in [false, true] {
        assert!(!agent.assistant_private_when(packaged) && !agent.serves_cli_sessions_when(packaged) && !agent.is_auxiliary());
        assert_eq!(agent.shown_when(packaged), json!({"kind":"agentHost","generation":"g","reconciliationRequired":true,"agent":"claude","name":"Claude Code"}));
    }
    for codex in [hosted, NativeRole::CliDaemon, NativeRole::Desktop, NativeRole::DesktopFollower, NativeRole::DesktopAuxiliary] {
        assert_eq!((codex.agent(), codex.agent_name()), (None, None));
    }
    assert!(matches!(NativeRole::CliDaemon.for_agent("claude", "Claude Code"), NativeRole::CliDaemon), "only a hosted runtime can be an agent's");
}

#[tokio::test]
async fn an_agents_runtime_is_listed_only_to_a_connection_that_declared_agents() {
    let (_dir, b) = fixture().await;
    let _codex = peer(&b, "codex-cli", "cli").await;
    let (_agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let plain = b.request("phone", "runtimes/list", json!({})).await.unwrap();
    assert_eq!(ids(&plain["data"]), ["codex-cli"]);
    let aware = b.request_as("phone", "runtimes/list", json!({}), true).await.unwrap();
    assert_eq!(ids(&aware["data"]), ["agent-host", "codex-cli"]);
    let (agent, codex) = (&aware["data"][0], &aware["data"][1]);
    assert_eq!((&agent["agent"], &agent["agentName"], &agent["source"], &agent["configStoreId"]), (&json!("claude"), &json!("Claude Code"), &json!("cli"), &json!(store)));
    assert_eq!(agent["role"]["kind"], "agentHost");
    assert!(codex.get("agent").is_none() && codex.get("agentName").is_none());
    assert_eq!(codex["role"]["kind"], "cliDaemon");
    let offered = |row: &Value, method: &str| row["capabilities"].as_array().unwrap().contains(&json!(method));
    for method in ["turn/start", "thread/read", "thread/settings/read", "thread/media/read", "workspace/list"] {
        assert!(offered(agent, method), "{method}");
    }
    for method in ["thread/permissions/read", "thread/permissions/update", "quota/read", "extensions/list", "thread/edit/prepare", "turn/steer", "thread/turns/list"] {
        assert!(!offered(agent, method) && offered(codex, method), "{method}");
    }
    // The hello of each kind of connection, and what Codex can do is not narrowed by an agent that can do less.
    for (hello, expected) in [(b.hello().await, vec!["codex-cli"]), (b.hello_as("phone", true).await, vec!["agent-host", "codex-cli"])] {
        assert_eq!(ids(&hello["runtimes"]), expected);
        let capabilities = hello["capabilities"].as_array().unwrap();
        for capability in ["agents.v1", "agents/list", "turn/steer", "thread/turns/list"] {
            assert!(capabilities.contains(&json!(capability)), "{capability}");
        }
    }
    // The same holds for what is pushed: the list as it changes, and everything an agent's runtime says.
    let changed = json!({"method":"runtimes/changed","params":{"data":aware["data"]}});
    assert_eq!(ids(&b.notification_for(changed.clone(), false).unwrap()["params"]["data"]), ["codex-cli"]);
    assert_eq!(b.notification_for(changed.clone(), true).unwrap(), changed);
    for (runtime, shown) in [("agent-host", false), ("codex-cli", true)] {
        for method in ["codex/event", "thread/access/changed"] {
            let event = json!({"method":method,"params":{"runtimeId":runtime,"threadId":"t"}});
            assert_eq!(b.notification_for(event.clone(), false).is_some(), shown, "{runtime} {method}");
            assert_eq!(b.notification_for(event.clone(), true), Some(event));
        }
    }
    // An agent's Host is no Codex profile for the assistant to be given.
    let (mut another, _native) = test_peer::connect("another", "cli", &agent_home(&b, "gemini"), b.native_events.clone()).await;
    let refusal = |connected: &Connected| SelectedProfile::from_runtime(connected).unwrap_err().to_string();
    assert!(refusal(&another).contains("identity unavailable"), "a Codex CLI is refused only for what this fixture lacks");
    another.role = NativeRole::ManagedHost { generation: "g".into(), reconciliation_required: false }.for_agent("gemini", "Gemini CLI");
    assert!(refusal(&another).contains("locally authorized CLI runtime"));
    let diagnostics = b.request("phone", "diagnostics", json!({})).await.unwrap();
    assert_eq!(ids(&diagnostics["runtimes"]), ["codex-cli"]);
    assert_eq!(ids(&b.request_as("phone", "diagnostics", json!({}), true).await.unwrap()["runtimes"]), ["agent-host", "codex-cli"]);
}

#[tokio::test]
async fn an_agents_conversations_and_events_reach_only_a_connection_that_declared_agents() {
    let (_dir, b) = fixture().await;
    let codex = peer(&b, "codex-cli", "cli").await;
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let codex = serve(codex, json!([{"id":"codex-thread","name":"Codex","updatedAt":1}]));
    let agent = serve(agent, json!([{"id":"agent-thread","name":"Claude","updatedAt":2,"cwd":"C:/work"}]));

    let plain = b.request("phone", "threads/list", json!({})).await.unwrap();
    assert_eq!(ids(&plain["data"]), ["codex-thread"]);
    assert!(agent.asked("thread/list").is_empty(), "a list for an unaware phone does not wait for an agent");
    let aware = b.request_as("phone", "threads/list", json!({"search":"x"}), true).await.unwrap();
    assert_eq!(ids(&aware["data"]), ["agent-thread", "codex-thread"]);
    let (row, other) = (&aware["data"][0], &aware["data"][1]);
    assert_eq!((&row["agent"], &row["runtimeId"], &row["source"], &row["configStoreId"]), (&json!("claude"), &json!("agent-host"), &json!("cli"), &json!(store)));
    assert!(other.get("agent").is_none());
    assert_eq!(agent.asked("thread/list"), [json!({"limit":30,"archived":false,"searchTerm":"x"})], "Codex's own filters are not put to an agent");
    assert!(codex.asked("thread/list").iter().all(|params| params["sourceKinds"].is_array()));
    // The assistant's own reading of the directory is one that knows no agents.
    assert_eq!(ids(&b.threads(&json!({})).await.unwrap()["data"]), ["codex-thread"]);

    let mut events = b.subscribe();
    let mut direct = agent.stop().await;
    direct.send(json!({"id":9,"method":"item/commandExecution/requestApproval","params":{"threadId":"agent-thread","turnId":"u","itemId":"i","availableDecisions":["accept","decline"]}})).await;
    let event = loop {
        let event = events.recv().await.unwrap();
        if event["method"] == "codex/event" { break event; }
    };
    assert_eq!(event["params"]["runtimeId"], "agent-host");
    assert!(b.notification_for(event.clone(), false).is_none());
    let token = event["params"]["event"]["id"].as_str().unwrap().to_owned();
    assert_ne!(token, "9");

    let unaware = b.request("phone", "sync", json!({"cursors":{}})).await.unwrap();
    assert_eq!(unaware["snapshotRequired"], json!(["codex-cli"]));
    assert!(unaware["pendingRequests"].as_array().unwrap().is_empty() && unaware["cursors"].get("agent-host").is_none());
    let synced = b.request_as("phone", "sync", json!({"cursors":{}}), true).await.unwrap();
    assert_eq!(synced["snapshotRequired"], json!(["agent-host", "codex-cli"]));
    assert_eq!(synced["pendingRequests"][0]["event"]["id"], token.as_str());
    let replayed = b.request_as("phone", "sync", json!({"cursors":{"agent-host":{"epoch":synced["cursors"]["agent-host"]["epoch"],"sequence":0}}}), true).await.unwrap();
    assert_eq!(replayed["events"][0]["event"]["method"], "item/commandExecution/requestApproval");

    // The adapter's approval is answered like Codex's own, by a phone that was told of it.
    let answer = json!({"runtimeId":"agent-host","requestId":token,"response":{"decision":"accept"},"commandId":"approve"});
    assert_eq!(code(b.request("phone", "approvals/respond", answer.clone()).await), "unsupported");
    let mut refused = answer.clone();
    refused["response"] = json!({"decision":"acceptForSession"});
    refused["commandId"] = json!("not-offered");
    assert!(b.request_as("phone", "approvals/respond", refused, true).await.is_err());
    direct.assert_idle().await;
    let mut accepted = answer.clone();
    accepted["commandId"] = json!("approve-aware");
    assert_eq!(b.request_as("phone", "approvals/respond", accepted, true).await.unwrap()["status"], "submitted");
    assert_eq!(direct.recv().await, json!({"id":9,"result":{"decision":"accept"}}));
    codex.stop().await;
}

#[tokio::test]
async fn what_the_helper_does_only_for_codex_is_refused_for_an_agent() {
    let (_dir, b) = fixture().await;
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = serve(agent, json!([]));
    let thread = json!({"runtimeId":"agent-host","threadId":"t"});
    let saved = json!({"configStoreId":store,"threadId":"t"});
    let with = |base: &Value, more: Value| { let mut params = base.clone(); params.as_object_mut().unwrap().extend(more.as_object().unwrap().clone()); params };
    let codex_only = [
        ("thread/permissions/update", with(&thread, json!({"presetId":"request","expectedRevision":"r","commandId":"c1"}))),
        ("thread/edit/prepare", with(&thread, json!({"turnId":"u","itemId":"i"}))),
        ("thread/edit/status", thread.clone()),
        ("thread/edit/revert", with(&thread, json!({"token":"x","commandId":"c2"}))),
        ("extensions/list", json!({"runtimeId":"agent-host"})),
        ("extensions/update", json!({"runtimeId":"agent-host","commandId":"c3"})),
        ("quota/sources", json!({"runtimeId":"agent-host"})),
        ("quota/read", json!({"runtimeId":"agent-host","sourceId":"s"})),
        ("preview/evaluate", json!({"page":"a page","runtimeId":"agent-host"})),
        ("tasks/summary", json!({"runtimeId":"agent-host","excerpts":"x"})),
        ("stash/ai", json!({"action":"polish","text":"x","runtimeId":"agent-host"})),
        ("assistant/enable", json!({"runtimeId":"agent-host","commandId":"c4"})),
        ("assistant/v2/send", json!({"runtimeId":"codex","sourceRuntimeId":"agent-host","threadId":"t","message":"m","commandId":"c5"})),
        ("assistant/project/read", json!({"sourceRuntimeId":"agent-host","sourceConfigStoreId":store,"threadId":"t"})),
        ("thread/access/update", with(&thread, json!({"mode":"desktop","commandId":"c6"}))),
        ("threads/takeover", with(&saved, json!({"commandId":"c7"}))),
        ("threads/takeover/status", saved.clone()),
        ("threads/control/read", saved.clone()),
        ("threads/history/read", saved.clone()),
        ("threads/settings/read", saved.clone()),
        ("threads/catalog/read", with(&saved, json!({"method":"model/list","params":{}}))),
        ("thread/media/read", json!({"runtimeId":format!("history:{store}"),"threadId":"t","turnId":"u","itemId":"i","mediaId":"m"})),
    ];
    for (method, params) in &codex_only {
        assert_eq!(code(b.request_as("phone", method, params.clone(), true).await), "unsupported", "{method}");
    }
    assert!(agent.asked.lock().unwrap().is_empty(), "nothing of it was put to the agent");
    assert!(!b.history_homes().await.contains_key(&store), "an agent's home is not a Codex profile");
    assert_eq!(code(b.stash_home(Some("agent-host")).await.map(|_| Value::Null)), "unsupported");

    // What reads only the conversation itself is answered, and says what an agent does not have.
    let permissions = b.request_as("phone", "thread/permissions/read", thread.clone(), true).await.unwrap();
    assert_eq!((&permissions["status"], &permissions["reasonCode"], &permissions["revision"]), (&json!("unsupported"), &json!("native_unsupported"), &Value::Null));
    let context = b.request_as("phone", "thread/context/read", thread.clone(), true).await.unwrap();
    assert_eq!((&context["status"], &context["usage"], &context["runtimeId"]), (&json!("unsupported"), &Value::Null, &json!("agent-host")));
    let settings = b.request_as("phone", "thread/settings/read", thread.clone(), true).await.unwrap();
    assert_eq!(settings["runtimeId"], "agent-host");
    let access = b.request_as("phone", "thread/access/read", thread.clone(), true).await.unwrap();
    assert_eq!((&access["source"], &access["mode"]), (&json!("cli"), &json!("cli")));
    let read = b.request_as("phone", "codex/request", json!({"runtimeId":"agent-host","method":"thread/read","params":{"threadId":"t","includeTurns":false}}), true).await.unwrap();
    assert_eq!(read["thread"]["id"], "t");
    // A native method the adapter does not have is refused before it is sent.
    let before = agent.asked.lock().unwrap().len();
    assert_eq!(code(b.request_as("phone", "codex/request", json!({"runtimeId":"agent-host","method":"thread/compact/start","params":{"threadId":"t"},"commandId":"c8"}), true).await), "unsupported");
    assert_eq!(agent.asked.lock().unwrap().len(), before);
    // To a connection that did not declare agents, the runtime is not there to be asked anything.
    for method in ["thread/settings/read", "thread/context/read", "thread/permissions/read", "thread/access/read"] {
        assert_eq!(code(b.request("phone", method, thread.clone()).await), "unsupported", "{method}");
    }
    assert_eq!(code(b.request("phone", "codex/request", json!({"runtimeId":"agent-host","method":"thread/read","params":{"threadId":"t","includeTurns":false}})).await), "unsupported");
    agent.stop().await;
}

#[tokio::test]
async fn the_catalogue_says_which_agents_can_be_started_and_which_are_running() {
    let (dir, b) = fixture().await;
    let programs = dir.path().join("programs");
    std::fs::create_dir(&programs).unwrap();
    std::fs::write(programs.join(if cfg!(windows) { "gemini.cmd" } else { "gemini" }), "exit 0\n").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(programs.join("gemini"), std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    *b.agents.path.lock().unwrap() = Some(programs.clone());
    let (_agent, store) = agent_peer(&b, "agent-host", "claude").await;
    assert_eq!(code(b.request("phone", "agents/list", json!({})).await), "unsupported");
    for invalid in [json!({"refresh":"yes"}), json!({"path":"C:/"})] {
        assert_eq!(code(b.request_as("phone", "agents/list", invalid, true).await), "invalid_params");
    }
    let listed = b.request_as("phone", "agents/list", json!({}), true).await.unwrap();
    let rows = listed["data"].as_array().unwrap();
    assert_eq!(ids(&listed["data"])[..12], ["claude", "gemini", "opencode", "qwen", "copilot", "cursor", "goose", "kiro", "antigravity", "kimi", "cline", "auggie"]);
    assert!(rows.len() > 12 && rows[12..].iter().all(|row| row["installed"] == false && row["reason"] == "not_installed"));
    assert_eq!(rows[0], json!({"id":"claude","name":"Claude Code","installed":false,"online":true,"runtimeId":"agent-host","configStoreId":store,"reason":null}));
    // Installed, but this build has no adapter beside it to run an agent through.
    assert_eq!(rows[1], json!({"id":"gemini","name":"Gemini CLI","installed":true,"online":false,"runtimeId":null,"configStoreId":null,"reason":"adapter_missing"}));
    assert_eq!(rows[2], json!({"id":"opencode","name":"OpenCode","installed":false,"online":false,"runtimeId":null,"configStoreId":null,"reason":"not_installed"}));
    assert!(!listed.to_string().contains("programs"), "where a program is stays on the computer");
    // Found once and kept; asked to look again, a program installed since is seen.
    std::fs::write(dir.path().join("agents.json"), json!([{"id":"mine","name":"Mine","command":programs.join(if cfg!(windows) { "gemini.cmd" } else { "gemini" })}]).to_string()).unwrap();
    assert_eq!(b.request_as("phone", "agents/list", json!({}), true).await.unwrap()["data"].as_array().unwrap().len(), rows.len());
    let refreshed = b.request_as("phone", "agents/list", json!({"refresh":true}), true).await.unwrap();
    assert_eq!(refreshed["data"][rows.len()], json!({"id":"mine","name":"Mine","installed":true,"online":false,"runtimeId":null,"configStoreId":null,"reason":"adapter_missing"}));
}

#[tokio::test]
async fn ensuring_an_agent_answers_for_that_agent_alone() {
    let (dir, b) = fixture().await;
    let programs = dir.path().join("programs");
    std::fs::create_dir(&programs).unwrap();
    std::fs::write(programs.join(if cfg!(windows) { "gemini.cmd" } else { "gemini" }), "exit 0\n").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(programs.join("gemini"), std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    *b.agents.path.lock().unwrap() = Some(programs);
    let ensure = |command: &str, agent: Value, aware: bool| {
        let b = b.clone();
        let params = json!({"source":"cli","agent":agent,"commandId":command});
        async move { b.request_as("phone", "runtime/ensure", params, aware).await }
    };
    assert_eq!(code(ensure("unaware", json!("gemini"), false).await), "unsupported");
    for (command, invalid) in [("upper", json!("Gemini")), ("codex", json!("codex")), ("number", json!(7)), ("path", json!("../gemini"))] {
        assert_eq!(code(ensure(command, invalid, true).await), "invalid_params");
    }
    assert_eq!(code(b.request_as("phone", "runtime/ensure", json!({"source":"desktop","agent":"gemini","commandId":"desktop"}), true).await), "invalid_params");
    assert_eq!(code(b.request_as("phone", "runtime/ensure", json!({"agent":"gemini","commandId":"sourceless"}), true).await), "invalid_params");
    assert_eq!(code(ensure("absent", json!("opencode"), true).await), "agent_not_installed");
    assert_eq!(code(ensure("unknown", json!("nobody-made-this"), true).await), "agent_not_installed");
    // Installed, but a build without the adapter has nothing to run it through, and starts nothing.
    assert_eq!(code(ensure("no-adapter", json!("gemini"), true).await), "agent_adapter_missing");
    assert!(!agents::home(&b.state_dir, "gemini").exists() && !b.state_dir.join("managed-runtimes").exists());
    assert_eq!(b.request("phone", "commands/status", json!({"commandId":"no-adapter"})).await.unwrap()["status"], "rejected");
    assert!(b.state.lock().await.runtimes.is_empty());

    // An agent whose Host is attached is answered from it, whatever is installed now.
    let (_agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let _codex = peer(&b, "codex-cli", "cli").await;
    let ready = ensure("running", json!("claude"), true).await.unwrap();
    assert_eq!(ready, json!({"phase":"ready","runtimeId":"agent-host","configStoreId":store,"source":"cli","agent":"claude"}));
    assert_eq!(ensure("running", json!("claude"), true).await.unwrap(), ready, "the same command is answered from the ledger");
    // Without an agent the request is the one it always was: Codex's own CLI for the default profile.
    let codex = b.request_as("phone", "runtime/ensure", json!({"source":"cli","commandId":"codex-cli"}), true).await.unwrap();
    assert_eq!((&codex["runtimeId"], &codex["configStoreId"]), (&json!("codex-cli"), &json!(storage::config_store(dir.path()).unwrap())));
    assert!(codex.get("agent").is_none());
}

#[tokio::test]
async fn a_phone_declares_agents_in_hello_and_is_then_the_only_one_told() {
    let (_dir, b) = fixture().await;
    let _codex = peer(&b, "codex-cli", "cli").await;
    let (mut agent, _) = agent_peer(&b, "agent-host", "claude").await;
    let connect = |capabilities: Value| {
        let b = b.clone();
        async move {
            let (client, server) = tokio::io::duplex(1 << 20);
            let task = tokio::spawn(crate::session::serve(server, b));
            let (mut reader, mut writer) = tokio::io::split(client);
            let mut hello = json!({"protocol":1,"deviceId":"phone","deviceSecret":"secret"});
            if !capabilities.is_null() { hello["capabilities"] = capabilities; }
            pocket_tunnel::write_json(&mut writer, &json!({"id":"hello","method":"hello","params":hello})).await.unwrap();
            let reply: Value = pocket_tunnel::read_json(&mut reader).await.unwrap().unwrap();
            (reply["result"].clone(), reader, writer, task)
        }
    };
    let (old_hello, mut old_reader, mut old_writer, old) = connect(Value::Null).await;
    let (other_hello, _other_reader, _other_writer, other) = connect(json!(["transport.chunkedReplies.v1"])).await;
    let (new_hello, mut new_reader, _new_writer, new) = connect(json!(["agents.v1"])).await;
    assert_eq!(ids(&old_hello["runtimes"]), ["codex-cli"]);
    assert_eq!(ids(&other_hello["runtimes"]), ["codex-cli"]);
    assert_eq!(ids(&new_hello["runtimes"]), ["agent-host", "codex-cli"]);
    assert!(b.agents.wakes("phone"), "the device's last hello decides what it is woken for");
    for hello in [&old_hello, &new_hello] {
        assert!(hello["capabilities"].as_array().unwrap().contains(&json!("agents.v1")));
    }
    agent.send(json!({"method":"turn/started","params":{"threadId":"agent-thread","turn":{"id":"u"}}})).await;
    let seen: Value = tokio::time::timeout(Duration::from_secs(3), pocket_tunnel::read_json(&mut new_reader)).await.unwrap().unwrap().unwrap();
    assert_eq!((&seen["method"], &seen["params"]["runtimeId"]), (&json!("codex/event"), &json!("agent-host")));
    // The other connection is still there and still answered; the event is simply not for it.
    pocket_tunnel::write_json(&mut old_writer, &json!({"id":"list","method":"runtimes/list","params":{}})).await.unwrap();
    let next: Value = tokio::time::timeout(Duration::from_secs(3), pocket_tunnel::read_json(&mut old_reader)).await.unwrap().unwrap().unwrap();
    assert_eq!(next["id"], "list");
    assert_eq!(ids(&next["result"]["data"]), ["codex-cli"]);
    assert!(tokio::time::timeout(Duration::from_millis(150), pocket_tunnel::read_json::<_, Value>(&mut old_reader)).await.is_err());
    for task in [old, other, new] { task.abort(); }
}

#[cfg(windows)]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn an_agent_runs_behind_one_host_that_a_helper_starting_again_takes_up() {
    use super::host_fixture::*;
    let f = Fixture::new();
    let root = f.dir.path().join("broker");
    storage::private_directory(&root).unwrap();
    let config = Config::create("wss://example.org/pocket".into()).unwrap();
    let open = || {
        let (b, rx) = Broker::open(config.clone(), root.clone()).unwrap();
        (b.clone(), tokio::spawn(b.receive_events(rx)))
    };
    let (b, events) = open();
    b.state.lock().await.devices.add("phone".into(), "Phone".into(), "secret", storage::now()).unwrap();
    b.install_handoff(crate::handoff::Handoff::open(&root, uuid::Uuid::new_v4(), true, true).unwrap()).unwrap();
    // The fixture stands in for the adapter and for the agent it would run.
    let adapter = native_fixture();
    let agent = Agent { id: "claude".into(), name: "Claude Code".into(), command: Some(adapter.to_owned()), args: vec!["--acp".into()], env: BTreeMap::new() };
    let home = agents::home(&root, "claude");
    let initialized = || std::fs::read_to_string(home.join("fixture-methods")).unwrap_or_default().lines().filter(|m| *m == "initialize").count();
    let attached = |b: &Arc<Broker>, id: &str| {
        let (b, id) = (b.clone(), id.to_owned());
        async move { let state = b.state.lock().await; let r = &state.runtimes[&id]; (r.connection_id.clone(), r.rpc.clone(), r.native_process.clone(), r.role.clone()) }
    };
    let offline = |rpc: Rpc| async move {
        rpc.detach_managed_host();
        tokio::time::timeout(Duration::from_secs(3), async { while rpc.online() { tokio::time::sleep(Duration::from_millis(10)).await; } }).await.unwrap();
    };

    let ready = b.ensure_agent_with(&agent, adapter, &f.controller, &f.registry).await.unwrap();
    let id = ready["runtimeId"].as_str().unwrap().to_owned();
    let store = storage::config_store(&home).unwrap();
    assert_eq!(ready, json!({"phase":"ready","runtimeId":id,"configStoreId":store,"source":"cli","agent":"claude"}));
    let mut launch = serde_json::from_slice::<Value>(&std::fs::read(home.join("agent.json")).unwrap()).unwrap();
    assert!(launch.as_object_mut().unwrap().remove("collab").is_some());
    assert_eq!(launch, json!({"id":"claude","name":"Claude Code","command":adapter.to_str().unwrap(),"args":["--acp"],"env":{}}));
    let (first_connection, rpc, process, role) = attached(&b, &id).await;
    assert_eq!((role.agent(), role.agent_name()), (Some("claude"), Some("Claude Code")));
    assert!(process.is_some() && rpc.managed_host_cursor().is_some());
    assert_eq!(b.request_as("phone", "codex/request", json!({"runtimeId":id,"method":"thread/loaded/list","params":{}}), true).await.unwrap()["data"], json!([]));
    assert_eq!(ids(&b.request_as("phone", "runtimes/list", json!({}), true).await.unwrap()["data"]), [id.as_str()]);
    assert!(b.request("phone", "runtimes/list", json!({})).await.unwrap()["data"].as_array().unwrap().is_empty());
    let listed = b.request_as("phone", "agents/list", json!({}), true).await.unwrap();
    let row = listed["data"].as_array().unwrap().iter().find(|row| row["id"] == "claude").unwrap();
    assert_eq!((&row["online"], &row["runtimeId"], &row["configStoreId"], &row["reason"]), (&json!(true), &json!(id), &json!(store), &Value::Null));
    b.refresh_loaded().await.unwrap();
    let lifecycle = b.lifecycle_status().await;
    assert_eq!(lifecycle["idle"], true, "an idle agent's Host is counted like any other Host: {lifecycle}");
    // Asked for again, the agent is the one already running.
    assert_eq!(b.ensure_agent_with(&agent, adapter, &f.controller, &f.registry).await.unwrap(), ready);
    assert_eq!((initialized(), attached(&b, &id).await.0), (1, first_connection.clone()));

    // The connection to the Host is lost and made again: the same Host, the same adapter.
    offline(rpc).await;
    assert_eq!(b.attach_agent("claude", "Claude Code", &home, adapter, &f.controller, &f.registry, false).await.unwrap(), id);
    let (second_connection, rpc, again, role) = attached(&b, &id).await;
    assert!(second_connection != first_connection && again == process && role.agent() == Some("claude") && initialized() == 1);
    offline(rpc).await;
    events.abort();

    // A helper that starts again knows nothing but the home, and an installation that was
    // updated meanwhile has its adapter in another directory under the same name.
    let (b, events) = open();
    let moved = f.dir.path().join("next-generation");
    std::fs::create_dir(&moved).unwrap();
    let moved = moved.join(adapter.file_name().unwrap());
    std::fs::copy(adapter, &moved).unwrap();
    assert_eq!(agents::homes(&root), [("claude".to_owned(), "Claude Code".to_owned(), home.clone())]);
    assert!(f.controller.attach_existing(&SelectedProfile::new(&home, &moved).unwrap()).await.is_err(), "Codex's own profiles are still held to their recorded program");
    assert_eq!(b.attach_agent("claude", "Claude Code", &home, &moved, &f.controller, &f.registry, false).await.unwrap(), id);
    let (_, rpc, again, role) = attached(&b, &id).await;
    assert!(again == process && role.agent() == Some("claude") && initialized() == 1);
    assert_eq!(b.ensure_agent_with(&agent, &moved, &f.controller, &f.registry).await.unwrap(), ready);
    assert_eq!(initialized(), 1, "no second adapter is started for a home that has one");

    // Once the adapter has ended, asking for the agent starts it anew, from where it is installed now.
    std::fs::write(home.join("fixture-stop"), b"stop fake peer").unwrap();
    tokio::time::timeout(Duration::from_secs(10), async { while rpc.online() || !process.as_ref().unwrap().terminated() { tokio::time::sleep(Duration::from_millis(20)).await; } }).await.unwrap();
    let descriptor = pocket_runtime_ipc::load_descriptor(&f.registry.profile_directory(&SelectedProfile::component(&home, &moved).unwrap()).unwrap().join("descriptor.json"), &home).unwrap();
    ended(&descriptor).await;
    assert!(b.attach_agent("claude", "Claude Code", &home, &moved, &f.controller, &f.registry, false).await.is_err(), "taking up never starts anything");
    assert_eq!(initialized(), 1);
    std::fs::remove_file(home.join("fixture-stop")).unwrap();
    let restarted = b.ensure_agent_with(&agent, &moved, &f.controller, &f.registry).await.unwrap();
    assert_eq!(restarted, ready, "the home keeps its runtime id and config store");
    let (_, rpc, replaced, _) = attached(&b, &id).await;
    assert!(replaced.is_some() && replaced != process && initialized() == 2);

    // Stopped from a phone: a Host with nothing under way ends, and its agent with it. Its home stays, and so
    // does what it is known by: asked for again, it would be started in the same place.
    assert_eq!(code(b.agents_stop(&json!({"agent":"Claude"})).await), "invalid_params");
    assert_eq!(code(b.agents_stop(&json!({"agent":"claude","force":true})).await), "invalid_params");
    assert_eq!(b.agents_stop(&json!({"agent":"gemini"})).await.unwrap(), json!({"stopped":true}), "one that is not running is stopped already");
    assert_eq!(b.stop_agent_with("claude", &home, &moved, &f.controller).await.unwrap(), json!({"stopped":true}));
    tokio::time::timeout(Duration::from_secs(10), async { while rpc.online() || !replaced.as_ref().unwrap().terminated() { tokio::time::sleep(Duration::from_millis(20)).await; } }).await.unwrap();
    ended(&pocket_runtime_ipc::load_descriptor(&f.registry.profile_directory(&SelectedProfile::component(&home, &moved).unwrap()).unwrap().join("descriptor.json"), &home).unwrap()).await;
    let listed = b.agents_list(&json!({})).await.unwrap();
    let row = listed["data"].as_array().unwrap().iter().find(|row| row["id"] == "claude").unwrap();
    assert_eq!((&row["online"], &row["configStoreId"]), (&json!(false), &json!(store)));
    assert!(b.attach_agent("claude", "Claude Code", &home, &moved, &f.controller, &f.registry, false).await.is_err(), "it stays stopped until it is asked for");
    events.abort();
}

#[tokio::test]
async fn an_agents_mode_is_set_through_its_own_runtime_and_is_no_setting_of_codex() {
    let (_dir, b) = fixture().await;
    let codex = peer(&b, "codex-cli", "cli").await;
    let (agent, _store) = agent_peer(&b, "agent-host", "claude").await;
    let codex = serve_loaded(codex, json!([{"id":"codex-thread","name":"Codex","updatedAt":1}]), json!(["codex-thread"]));
    let agent = serve_loaded(agent, json!([{"id":"agent-thread","name":"Claude","updatedAt":2,"cwd":"C:/work"}]), json!(["agent-thread"]));
    let rows = b.request_as("phone", "runtimes/list", json!({}), true).await.unwrap();
    assert_eq!(rows["data"][0]["capabilityFields"]["thread/settings/update"], json!(["agentMode", "threadId"]));
    assert!(!rows["data"][1]["capabilityFields"]["thread/settings/update"].as_array().unwrap().contains(&json!("agentMode")));

    let update = |runtime: &str, command: &str, params: Value| json!({"runtimeId":runtime,"commandId":command,"method":"thread/settings/update","params":params});
    let mode = json!({"threadId":"agent-thread","agentMode":"default"});
    b.request_as("phone", "codex/request", update("agent-host", "mode-1", mode.clone()), true).await.unwrap();
    assert_eq!(agent.asked("thread/settings/update"), [mode.clone()]);
    // Codex has no such setting, and an agent has no service tier.
    assert_eq!(code(b.request_as("phone", "codex/request", update("codex-cli", "mode-2", json!({"threadId":"codex-thread","agentMode":"default"})), true).await), "unsupported");
    assert_eq!(code(b.request_as("phone", "codex/request", update("agent-host", "mode-3", json!({"threadId":"agent-thread","serviceTier":"fast"})), true).await), "unsupported");
    for (command, bad) in [("bad-1", json!({"threadId":"agent-thread","agentMode":"default","serviceTier":"fast"})),
        ("bad-2", json!({"threadId":"agent-thread","agentMode":""})), ("bad-3", json!({"threadId":"agent-thread","agentMode":7}))] {
        assert_eq!(code(b.request_as("phone", "codex/request", update("agent-host", command, bad), true).await), "invalid_params", "{command}");
    }
    assert_eq!(code(b.request("phone", "codex/request", update("agent-host", "mode-4", mode.clone())).await), "unsupported");
    assert_eq!(agent.asked("thread/settings/update").len(), 1);
    assert!(codex.asked("thread/settings/update").is_empty());

    // What the adapter says of a thread's mode reaches a phone that was told of the agent, whole.
    let mut events = b.subscribe();
    let mut direct = agent.stop().await;
    let modes = json!({"current":"default","available":[{"id":"default","name":"Manual","description":"Always ask before making changes"}]});
    direct.send(json!({"method":"thread/agentMode/updated","params":{"threadId":"agent-thread","agentModes":modes}})).await;
    let event = loop {
        let event = events.recv().await.unwrap();
        if event["method"] == "codex/event" { break event; }
    };
    assert_eq!(event["params"]["runtimeId"], "agent-host");
    assert_eq!(event["params"]["event"], json!({"method":"thread/agentMode/updated","params":{"threadId":"agent-thread","agentModes":modes}}));
    assert!(b.notification_for(event, false).is_none());
    codex.stop().await;
}

#[tokio::test]
async fn an_agent_nobody_is_signed_in_to_is_said_as_that_and_in_no_words_of_its_own() {
    let (_dir, b) = fixture().await;
    let codex = peer(&b, "codex-cli", "cli").await;
    let (agent, _store) = agent_peer(&b, "agent-host", "claude").await;
    // Each runtime refuses to start a conversation, the way an adapter does.
    let refusing = |mut native: Peer, refusal: Value| tokio::spawn(async move {
        loop {
            let request = native.recv().await;
            let reply = match request["method"].as_str() {
                Some("thread/start") => json!({"id":request["id"],"error":refusal}),
                _ => json!({"id":request["id"],"result":{"data":[],"nextCursor":null}}),
            };
            native.send(reply).await;
        }
    });
    let start = |runtime: &str, command: &str| json!({"runtimeId":runtime,"commandId":command,"method":"thread/start","params":{"cwd":"C:/work"}});
    let signed_out = json!({"code":-32000,"message":"Claude Code is not signed in on this computer: token sk-secret","data":{"reason":"auth_required"}});
    let agent = refusing(agent, signed_out.clone());
    let codex = refusing(codex, signed_out);
    let refused = b.request_as("phone", "codex/request", start("agent-host", "start-1"), true).await.unwrap_err();
    assert_eq!(crate::error::code(&refused).as_str(), "agent_auth_required");
    assert!(!crate::session::reply(json!(1), Err(refused)).to_string().contains("sk-secret"));
    // The same words from Codex are Codex's own refusal and nothing more.
    assert_eq!(code(b.request_as("phone", "codex/request", start("codex-cli", "start-2"), true).await), "rejected");
    agent.abort();
    codex.abort();

    let (_dir, b) = fixture().await;
    let (agent, _store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = refusing(agent, json!({"code":-32001,"message":"Claude Code could not be started","data":{"reason":"agent_unavailable"}}));
    assert_eq!(code(b.request_as("phone", "codex/request", start("agent-host", "start-3"), true).await), "agent_start_failed");
    agent.abort();
}

/// A runtime with conversations: a read gives `thread` under the id asked for, a start begins
/// `fresh`, which is then loaded, and a turn is accepted as `turn-1`.
fn serve_talking(mut native: Peer, thread: Value, loaded: &[&str], fresh: &str) -> Served {
    let asked = Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = asked.clone();
    let (stop, mut stopped) = tokio::sync::oneshot::channel();
    let (mut loaded, fresh): (Vec<String>, String) = (loaded.iter().map(|id| (*id).to_owned()).collect(), fresh.to_owned());
    let task = tokio::spawn(async move {
        loop {
            let request = tokio::select! { _ = &mut stopped => return native, request = native.recv() => request };
            seen.lock().unwrap().push(request.clone());
            let result = match request["method"].as_str() {
                Some("thread/loaded/list") => json!({"data":loaded,"nextCursor":null}),
                Some("thread/list") => json!({"data":[],"nextCursor":null}),
                Some("thread/read") => {
                    let mut thread = thread.clone();
                    thread["id"] = request["params"]["threadId"].clone();
                    if thread["cwd"].is_null() { thread["cwd"] = json!("C:/work"); }
                    json!({"thread":thread})
                }
                Some("thread/start") => {
                    loaded.push(fresh.clone());
                    json!({"thread":{"id":fresh,"cwd":request["params"]["cwd"],"status":{"type":"idle"}}})
                }
                Some("thread/resume") => json!({"thread":{"id":request["params"]["threadId"],"status":{"type":"idle"}}}),
                Some("turn/start") => json!({"turn":{"id":"turn-1","items":[],"status":"inProgress","error":null}}),
                _ => json!({}),
            };
            native.reply(&request, result).await;
        }
    });
    Served { task, stop, asked }
}
/// The next `collab/changed` whose link stands as `status`.
async fn changed(events: &mut broadcast::Receiver<Value>, status: &str) -> Value {
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let event = events.recv().await.unwrap();
            if event["method"] == "collab/changed" && event["params"]["link"]["status"] == status {
                return event["params"]["link"].clone();
            }
        }
    }).await.unwrap_or_else(|_| panic!("no link came to stand as {status}"))
}
pub(in crate::broker) fn talked() -> Value {
    json!({"cwd":"C:/work","name":"Fix the login page","preview":"Fix the login page","status":{"type":"idle"},"turns":[{"id":"t1","status":"completed","items":[
        {"type":"userMessage","id":"u1","content":[{"type":"text","text":"Fix the submit button of the login page"}]},
        {"type":"agentMessage","id":"m1","text":"The button works now; the tests are still to write.","phase":"final_answer"}]}]})
}

#[tokio::test]
async fn a_conversation_is_handed_to_another_agent_with_what_was_said_and_the_link_follows_the_far_end() {
    let (_dir, b) = fixture().await;
    let codex = serve_talking(peer(&b, "codex-cli", "cli").await, talked(), &["c1"], "c2");
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = serve_talking(agent, json!({}), &[], "a1");
    let mut events = b.notifications.subscribe();
    let asked = json!({"runtimeId":"codex-cli","threadId":"c1","agent":"claude","kind":"handoff","note":"Write the tests"});
    assert_eq!(code(b.request("phone", "collab/start", asked.clone()).await), "unsupported", "only for a connection that is told of other agents");
    assert_eq!(code(b.request("phone", "agents/stop", json!({"agent":"claude"})).await), "unsupported");
    for bad in [json!({"runtimeId":"codex-cli","threadId":"c1","agent":"claude","kind":"merge"}), json!({"runtimeId":"codex-cli","threadId":"c1","agent":"Not An Id","kind":"handoff"}),
        json!({"runtimeId":"codex-cli","threadId":"c1","agent":"claude","kind":"delegate","note":"  "})] {
        assert_eq!(code(b.request_as("phone", "collab/start", bad, true).await), "invalid_params");
    }
    let link = b.request_as("phone", "collab/start", asked, true).await.unwrap()["link"].clone();
    assert_eq!((&link["kind"], &link["by"], &link["status"], &link["turn"], &link["note"]),
        (&json!("handoff"), &json!("user"), &json!("running"), &json!("turn-1"), &json!("Write the tests")));
    assert_eq!((&link["from"]["thread"], &link["from"]["agent"], &link["from"]["name"], &link["from"]["title"]),
        (&json!("c1"), &json!("codex"), &json!("Codex"), &json!("Fix the login page")));
    assert_eq!(link["to"], json!({"store":store,"thread":"a1","agent":"claude","name":"Claude Code","title":"Fix the login page"}));
    assert_eq!(changed(&mut events, "starting").await["id"], link["id"]);
    assert_eq!(changed(&mut events, "running").await["to"]["thread"], "a1");

    // The far end is begun as a phone would begin it, in the same folder, known by the work it goes on with.
    assert_eq!(agent.asked("thread/start").iter().map(|asked| asked["cwd"].clone()).collect::<Vec<_>>(), [json!("C:/work")]);
    assert_eq!(agent.asked("thread/name/set"), [json!({"threadId":"a1","name":"Fix the login page"})]);
    let sent = agent.asked("turn/start")[0].clone();
    assert_eq!(sent["threadId"], "a1");
    let text = sent["input"][0]["text"].as_str().unwrap();
    assert!(text.starts_with("<pocket-context kind=\"handoff\" from=\"Codex\" agent=\"codex\" title=\"Fix the login page\">\nThis conversation is handed over to you from Codex"), "{text}");
    assert!(text.contains("User: Fix the submit button of the login page\nAssistant: The button works now; the tests are still to write."), "{text}");
    assert!(text.ends_with("</pocket-context>\n\nWrite the tests"), "{text}");
    // The conversation handed over is read, and nothing is written to it.
    assert_eq!(codex.asked("thread/read"), [json!({"threadId":"c1","includeTurns":true})]);
    assert!(codex.asked("turn/start").is_empty() && codex.asked("thread/start").is_empty());

    // What the far end does is how the link stands; what it says on the way is kept, not announced.
    let mut agent = agent.stop().await;
    let said = |text: &str| json!({"method":"item/completed","params":{"threadId":"a1","turnId":"turn-1","item":{"type":"agentMessage","id":"m","text":text}}});
    agent.send(json!({"method":"item/commandExecution/requestApproval","id":7,"params":{"threadId":"a1","turnId":"turn-1","itemId":"i","command":"cargo test"}})).await;
    assert_eq!(changed(&mut events, "waiting").await["id"], link["id"]);
    agent.send(json!({"method":"serverRequest/resolved","params":{"threadId":"a1","requestId":7}})).await;
    changed(&mut events, "running").await;
    agent.send(said("The tests are written and pass.")).await;
    agent.send(json!({"method":"turn/completed","params":{"threadId":"a1","turn":{"id":"turn-1","status":"completed"}}})).await;
    let done = changed(&mut events, "completed").await;
    assert_eq!(done["result"], "The tests are written and pass.");
    let listed = b.request_as("phone", "collab/list", json!({}), true).await.unwrap();
    assert_eq!(listed["data"], json!([done]));
    assert_eq!(code(b.request("phone", "collab/list", json!({})).await), "unsupported");
    // Kept for the helper that starts next.
    assert_eq!(serde_json::to_value(collab::Collab::open(&b.state_dir).links()).unwrap(), listed["data"]);
    // A reader's own next turn there is the link's too.
    agent.send(json!({"method":"turn/started","params":{"threadId":"a1","turn":{"id":"turn-2"}}})).await;
    assert_eq!(changed(&mut events, "running").await["turn"], "turn-2");
}

#[tokio::test]
async fn nothing_is_handed_over_from_a_conversation_in_which_nothing_was_said_and_a_far_end_that_cannot_begin_says_so() {
    let (_dir, b) = fixture().await;
    let _codex = serve_talking(peer(&b, "codex-cli", "cli").await, json!({"cwd":"C:/work","turns":[]}), &["c1"], "c2");
    let (agent, _) = agent_peer(&b, "agent-host", "claude").await;
    let agent = serve_talking(agent, json!({}), &[], "a1");
    let empty = b.request_as("phone", "collab/start", json!({"runtimeId":"codex-cli","threadId":"c1","agent":"claude","kind":"handoff"}), true).await.unwrap()["link"].clone();
    assert_eq!((&empty["status"], &empty["error"]), (&json!("failed"), &json!("rejected")));
    assert!(agent.asked("thread/start").is_empty(), "nothing was begun");
    // An agent that is not installed: the link says why, in a refusal's own word.
    let missing = b.request_as("phone", "collab/start", json!({"runtimeId":"codex-cli","threadId":"c1","agent":"gemini","kind":"delegate","note":"Look into it"}), true).await.unwrap()["link"].clone();
    assert_eq!((&missing["status"], &missing["error"], &missing["to"]["thread"]), (&json!("failed"), &json!("agent_not_installed"), &json!("")));
}

#[tokio::test]
async fn a_saved_conversation_of_codexs_is_handed_on_through_a_codex_runtime_of_its_store() {
    let (_dir, b) = fixture().await;
    let codex = serve_talking(peer(&b, "codex-cli", "cli").await, talked(), &[], "c2");
    let (agent, _) = agent_peer(&b, "agent-host", "claude").await;
    let agent = serve_talking(agent, json!({}), &[], "a1");
    let store = b.state.lock().await.runtimes["codex-cli"].store.clone();
    let asked = |runtime: String| json!({"runtimeId":runtime,"threadId":"c1","agent":"claude","kind":"handoff"});
    // Shown from what was saved, it has no runtime of its own: the one that reads its store stands in.
    let link = b.request_as("phone", "collab/start", asked(format!("history:{store}")), true).await.unwrap()["link"].clone();
    assert_eq!((&link["status"], &link["from"]["store"], &link["from"]["thread"], &link["from"]["agent"]), (&json!("running"), &json!(store), &json!("c1"), &json!("codex")));
    assert_eq!(codex.asked("thread/read"), [json!({"threadId":"c1","includeTurns":true})]);
    assert_eq!(agent.asked("turn/start").len(), 1);
    // No Codex runtime reads that store, and an agent's own store is not Codex's to read.
    assert_eq!(code(b.request_as("phone", "collab/start", asked("history:elsewhere".into()), true).await), "runtime_offline");
    let theirs = b.state.lock().await.runtimes["agent-host"].store.clone();
    assert_eq!(code(b.request_as("phone", "collab/start", asked(format!("history:{theirs}")), true).await), "runtime_offline");
    assert_eq!(agent.asked("turn/start").len(), 1, "nothing more was begun");
}

#[tokio::test]
async fn a_hand_over_to_codex_waits_for_pockets_own_codex_while_it_is_being_started() {
    let (_dir, b) = fixture().await;
    let (agent, _) = agent_peer(&b, "agent-host", "claude").await;
    let _agent = serve_talking(agent, talked(), &["a1"], "a2");
    // Pocket's Codex is on its way up: nothing of Codex's is listed until discovery has checked it.
    let starting = b.cli_launch.lock().await;
    let later = b.clone();
    let codex = tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(700)).await;
        serve_talking(peer(&later, "codex-cli", "cli").await, json!({}), &[], "c1")
    });
    let asked = json!({"runtimeId":"agent-host","threadId":"a1","agent":"codex","kind":"handoff"});
    let link = b.request_as("phone", "collab/start", asked, true).await.unwrap()["link"].clone();
    drop(starting);
    assert_eq!((&link["status"], &link["error"], &link["to"]["thread"], &link["to"]["agent"]), (&json!("running"), &Value::Null, &json!("c1"), &json!("codex")));
    let codex = codex.await.unwrap();
    assert_eq!(codex.asked("thread/start").iter().map(|asked| asked["cwd"].clone()).collect::<Vec<_>>(), [json!("C:/work")]);
    assert!(codex.asked("turn/start")[0]["input"][0]["text"].as_str().unwrap().starts_with("<pocket-context kind=\"handoff\" from=\"Claude Code\" agent=\"claude\""));
}

#[tokio::test]
async fn an_agent_gives_a_task_to_codex_through_pockets_tools_and_reads_what_came_of_it() {
    let (_dir, b) = fixture().await;
    let codex = serve_talking(peer(&b, "codex-cli", "cli").await, json!({}), &[], "c9");
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = serve_talking(agent, json!({"cwd":"C:/work","name":"Ship the release"}), &["a1"], "a2");
    let mut events = b.notifications.subscribe();
    let ask = |method: &'static str, mut params: Value| {
        let b = b.clone();
        async move {
            params["agent"] = json!("claude");
            params["thread"] = json!("a1");
            b.collab_local(method, &params).await
        }
    };
    let agents = ask("collab/agents", json!({})).await.unwrap();
    assert_eq!(agents["data"][0], json!({"id":"codex","name":"Codex"}));
    // No phone has written to the conversation: there is nobody to begin a task for.
    assert_eq!(code(ask("collab/delegate", json!({"to":"codex","task":"Review the diff"})).await), "rejected");
    b.collab.drove(&store, "a1", "phone");
    assert_eq!(code(ask("collab/delegate", json!({"to":"codex","task":""})).await), "invalid_params");
    assert_eq!(code(b.collab_local("collab/tasks", &json!({"agent":"gemini","thread":"a1"})).await), "runtime_offline");

    let begun = ask("collab/delegate", json!({"to":"codex","task":"Review the diff of src/login.rs\nand say what is wrong"})).await.unwrap()["task"].clone();
    assert_eq!((&begun["status"], &begun["agent"], &begun["result"]), (&json!("starting"), &json!("codex"), &Value::Null));
    let running = changed(&mut events, "running").await;
    assert_eq!((&running["id"], &running["kind"], &running["by"]), (&begun["task_id"], &json!("delegate"), &json!("agent")));
    assert_eq!((&running["from"]["thread"], &running["from"]["agent"], &running["from"]["title"]), (&json!("a1"), &json!("claude"), &json!("Ship the release")));
    assert_eq!((&running["to"]["thread"], &running["to"]["agent"], &running["to"]["title"]), (&json!("c9"), &json!("codex"), &json!("Review the diff of src/login.rs")));
    assert_eq!(agent.asked("thread/read"), [json!({"threadId":"a1","includeTurns":false})], "a task an agent gives says all that is needed");
    assert_eq!(codex.asked("thread/start").iter().map(|asked| asked["cwd"].clone()).collect::<Vec<_>>(), [json!("C:/work")]);
    let text = codex.asked("turn/start")[0]["input"][0]["text"].as_str().unwrap().to_owned();
    assert!(text.starts_with("<pocket-context kind=\"task\" from=\"Claude Code\" agent=\"claude\" title=\"Ship the release\">\nThis task is given to you by Claude Code"), "{text}");
    assert!(text.ends_with("</pocket-context>\n\nReview the diff of src/login.rs\nand say what is wrong"), "{text}");

    // The task is the giver's to read, and not another conversation's.
    let id = begun["task_id"].clone();
    assert_eq!(ask("collab/read", json!({"taskId":id})).await.unwrap()["task"]["status"], "running");
    assert_eq!(code(b.collab_local("collab/read", &json!({"agent":"claude","thread":"a7","taskId":id})).await), "not_found");
    assert_eq!(code(ask("collab/send", json!({"taskId":id,"message":"Also the tests"})).await), "operation_in_progress");
    let mut codex = codex.stop().await;
    codex.send(json!({"method":"item/completed","params":{"threadId":"c9","turnId":"turn-1","item":{"type":"agentMessage","id":"m","text":"Line 12 never returns the error."}}})).await;
    codex.send(json!({"method":"turn/completed","params":{"threadId":"c9","turn":{"id":"turn-1","status":"completed"}}})).await;
    changed(&mut events, "completed").await;
    let tasks = ask("collab/tasks", json!({})).await.unwrap();
    assert_eq!(tasks["data"], json!([{"task_id":id,"agent":"codex","agent_name":"Codex","title":"Review the diff of src/login.rs","status":"completed",
        "result":"Line 12 never returns the error.","error":null}]));
}

#[tokio::test]
async fn what_was_said_to_another_agent_is_found_only_by_a_connection_that_is_told_of_agents() {
    let (_dir, b) = fixture().await;
    let home = agent_home(&b, "claude");
    let store = storage::config_store(&home).unwrap();
    let thread = uuid::Uuid::new_v4().to_string();
    {
        use pocket_acp_adapter::store::{Meta, Store};
        let mut journal = Store::open(&home).unwrap();
        journal.put(Meta { id: thread.clone(), cwd: "C:/work".into(), created_at: 10, updated_at: 20, name: Some("Release notes".into()), ..Meta::default() }).unwrap();
        journal.append(&thread, &[
            json!({"k":"turn","turn":{"id":"t1","status":"inProgress","startedAt":10}}),
            json!({"k":"item","turnId":"t1","item":{"id":"u1","type":"userMessage","completedAtMs":11000,
                "content":[{"type":"text","text":"<pocket-context kind=\"handoff\" from=\"Codex\">\nold quokka words\n</pocket-context>\n\nDraft the notes about the quokka release"}]}}),
            json!({"k":"item","turnId":"t1","item":{"id":"m1","type":"agentMessage","text":"The Quokka release notes are drafted.","completedAtMs":12000}}),
            json!({"k":"end","turnId":"t1","status":"completed","completedAt":12,"durationMs":5}),
        ]).unwrap();
        journal.save_index();
    }
    let unaware = b.request("phone", "threads/search", json!({"query":"quokka"})).await.unwrap();
    assert_eq!(unaware["data"], json!([]));
    let found = b.request_as("phone", "threads/search", json!({"query":"quokka"}), true).await.unwrap();
    assert_eq!(found["data"].as_array().unwrap().len(), 1, "{found}");
    let row = &found["data"][0];
    assert_eq!((&row["id"], &row["agent"], &row["configStoreId"], &row["name"], &row["hitCount"]), (&json!(thread), &json!("claude"), &json!(store), &json!("Release notes"), &json!(2)));
    assert_eq!(row["runtimeId"], format!("history:{store}"), "the agent is not running: the conversation has no runtime yet");
    let hits = row["hits"].as_array().unwrap();
    assert_eq!((&hits[0]["role"], &hits[0]["turnId"], &hits[0]["itemId"], &hits[0]["at"]), (&json!("user"), &json!("t1"), &json!("u1"), &json!(11000)));
    assert!(hits[0]["snippet"].as_str().unwrap().starts_with("Draft the notes about the quokka release"), "what Pocket put ahead of the message is not what was said");
    assert_eq!(hits[1]["role"], "assistant");
    assert_eq!(found["nextCursor"], Value::Null);
    // With the agent running, the row says where the conversation lives.
    let (_agent, _) = agent_peer(&b, "agent-host", "claude").await;
    let live = b.request_as("phone", "threads/search", json!({"query":"QUOKKA release"}), true).await.unwrap();
    assert_eq!(live["data"][0]["runtimeId"], "agent-host");
    assert_eq!(b.request_as("phone", "threads/search", json!({"query":"wombat"}), true).await.unwrap()["data"], json!([]));
}
