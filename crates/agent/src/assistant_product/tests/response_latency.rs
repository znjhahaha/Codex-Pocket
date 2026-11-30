use super::*;

#[tokio::test]
async fn cold_generation_retries_read_only_evidence_after_startup_failure_without_replay() {
    let mut f=Fixture::new(false).await;
    let first=f.send("before-cold-start").await;
    let old=Fixture::op(&first,"Coordinator");
    f.io.complete(&Fixture::mapping(&old),"Completed result remains available");
    f.read().await;f.stop().await;
    {
        let mut state=f.io.0.lock().unwrap();
        state.generation=Some("cold-new-host".into());
        state.events.clear();
        state.scoped_recovery=Some(json!({"generation":"cold-new-host","sequence":0,"commandCount":2,"answerCount":0,
            "evidenceDigest":"a".repeat(64),"pendingRequests":[],"runs":[]}));
        state.scoped_recovery_unavailable=true;
    }
    f.start().await;
    let blocked=f.read().await;
    assert_eq!(blocked["executorGenerationReady"],false);
    assert_eq!(blocked["ready"],false);
    f.io.0.lock().unwrap().scoped_recovery_unavailable=false;
    f.clock.fetch_add(6000,Ordering::SeqCst);
    let recovered=f.read().await;
    assert_eq!(recovered["executorGenerationReady"],true,"A transient startup read must not freeze generation reconciliation forever");
    assert_eq!(recovered["ready"],true);
    assert_eq!(Fixture::op(&recovered,"Coordinator")["mapping"],old["mapping"]);
    assert_eq!(Fixture::op(&recovered,"Coordinator")["phase"],"Completed");
    assert_eq!(f.io.count("thread/start"),1);
    assert_eq!(f.io.count("turn/start"),1);
    f.send("before-cold-start").await;
    assert_eq!(f.io.count("turn/start"),1,"The original commandId must never replay");
    f.stop().await;
}

#[tokio::test]
async fn message_sent_before_the_new_host_is_adopted_waits_and_is_delivered_once() {
    let mut f=Fixture::new(false).await;
    let first=f.send("before-restart").await;
    let old=Fixture::op(&first,"Coordinator");
    f.io.complete(&Fixture::mapping(&old),"Earlier result");
    f.read().await;f.stop().await;
    {
        let mut state=f.io.0.lock().unwrap();
        state.generation=Some("cold-new-host".into());
        state.events.clear();
        state.scoped_recovery=Some(json!({"generation":"cold-new-host","sequence":0,"commandCount":2,"answerCount":0,
            "evidenceDigest":"a".repeat(64),"pendingRequests":[],"runs":[]}));
        state.scoped_recovery_unavailable=true;
    }
    f.start().await;
    // The phone's waiting message lands the moment the computer is back, before the new Host is adopted.
    f.send("during-restart").await;
    let held=f.read().await;
    assert_eq!(held["executorGenerationReady"],false);
    assert_eq!(f.io.count("turn/start"),1,"Nothing is started on a Host that is not adopted");
    assert!(held["operations"].as_array().unwrap().iter().all(|op|op["phase"]!="Paused"),"The message must wait, not be set aside");
    assert!(held["generationDetail"].is_string());
    f.io.0.lock().unwrap().scoped_recovery_unavailable=false;
    f.clock.fetch_add(1500,Ordering::SeqCst);
    let recovered=f.read().await;
    assert_eq!(recovered["executorGenerationReady"],true,"A waiting message hurries the next attempt");
    assert!(recovered["generationDetail"].is_null());
    let recovered=f.read().await;
    assert_eq!(f.io.count("turn/start"),2,"The waiting message is delivered once the Host is adopted");
    let delivered=recovered["operations"].as_array().unwrap().iter().find(|op|op["id"]!=old["id"]).unwrap().clone();
    assert_eq!(delivered["expected_generation"],"cold-new-host");
    assert_eq!(delivered["phase"],"Running");
    f.clock.fetch_add(6000,Ordering::SeqCst);
    f.read().await;
    f.send("during-restart").await;
    assert_eq!(f.io.count("turn/start"),2,"Delivered exactly once");
    f.stop().await;
}

#[tokio::test]
async fn terminal_pending_input_is_recoverable_without_blocking_assistant_preparation() {
    let mut f = Fixture::new(false).await;
    let first = f.send("retained-question").await;
    let original = Fixture::op(&first, "Coordinator");
    let scope = Fixture::mapping(&original);
    f.io.tool(json!(14), &scope, "format-call", "assistant_request_input",
        json!({"request_id":"format", "text":"Markdown or plain text?"}));
    assert_eq!(Fixture::op(&f.read().await, "Coordinator")["phase"], "Waiting");
    // The native turn ended, but the Host still owns its unanswered tool request.
    let pending = f.io.0.lock().unwrap().pending["14"].clone();
    f.io.complete(&scope, "Markdown or plain text?");
    f.io.0.lock().unwrap().pending.insert("14".into(), pending);
    f.read().await;
    f.stop().await;
    f.start().await;
    for _ in 0..2 {
        let snapshot = f.read().await;
        let operation = Fixture::op(&snapshot, "Coordinator");
        assert_eq!(operation["id"], original["id"]);
        assert_eq!(operation["phase"], "Completed");
        assert!(operation["question"].is_null());
        assert_eq!(operation["held_inputs"][0]["resolution"], "unresolved");
        assert_eq!(operation["held_inputs"][0]["answer_state"], "not_submitted");
        assert_eq!(snapshot["pendingRequests"][0]["requestId"], "n:14");
        assert_eq!(snapshot["pendingRequests"][0]["recoveryAction"], "reject_original_tool_answer");
        assert_eq!(snapshot["ready"], true);
        assert_eq!(snapshot["acceptingMessages"], true);
        assert!(snapshot["error"].is_null(), "A retained question is not a preparation failure: {}", snapshot["error"]);
        assert!(snapshot["startupStages"].as_array().unwrap().iter().all(|stage| stage["status"] == "ready"));
    }
    assert!(f.io.answers().is_empty(), "Reads and restart must leave the original request unanswered");
    let late_answer = json!({"operationId":original["id"], "requestId":"format", "response":{"Answer":"Markdown"}});
    assert!(f.call("assistant/respond", late_answer, "late-answer", false).await.is_err());

    // Another chat is independent; the original chat must resolve its request
    // before continuing on the same native coordinator thread.
    let other = f.call("assistant/v2/conversation/create", json!({"title":"Independent"}), "other-chat", false).await.unwrap();
    let message = json!({"conversationId":other["conversation"]["id"], "message":"Independent read-only question"});
    f.call("assistant/v2/send", message.clone(), "independent-after-question", false).await.unwrap();
    f.call("assistant/v2/send", message, "independent-after-question", false).await.unwrap();
    f.send("retained-question").await;
    assert_eq!(f.io.count("turn/start"), 2, "Only one new independent command may dispatch");
    assert!(f.io.answers().is_empty());
    let recover = json!({"operationId":original["id"], "requestId":"n:14", "response":{"Approval":{"approved":false}}});
    f.call("assistant/respond", recover.clone(), "explicit-question-recovery", false).await.unwrap();
    f.call("assistant/respond", recover, "explicit-question-recovery", false).await.unwrap();
    let snapshot = f.read().await;
    let operation = snapshot["operations"].as_array().unwrap().iter().find(|op| op["id"] == original["id"]).unwrap();
    assert_eq!(operation["phase"], "Completed");
    assert_eq!(operation["held_inputs"][0]["resolution"], "resolved");
    assert_eq!(operation["held_inputs"][0]["answer_state"], "not_submitted");
    assert!(snapshot["pendingRequests"].as_array().unwrap().is_empty());
    assert_eq!(f.io.answers().len(), 1);
    assert_eq!(f.io.answers()[0].0, 14);
    assert_eq!(f.io.answers()[0].1["success"], false);
    assert!(snapshot["error"].is_null());
    f.send("original-chat-after-recovery").await;
    f.send("original-chat-after-recovery").await;
    assert_eq!(f.io.count("turn/start"), 3);
    f.stop().await;
}

#[test]
fn account_observation_timeout_keeps_same_host_ready_but_explicit_logout_blocks() {
    let root=tempfile::tempdir().unwrap();let io=Fake::default();let clock=Arc::new(AtomicI64::new(1_000_000));
    let c=clock.clone();let (frames,_)=tokio::sync::broadcast::channel(32);
    let mut worker=Worker::open(root.path().into(),"computer".into(),"profile".into(),io.clone(),None,Arc::new(move||c.load(Ordering::SeqCst)),frames).unwrap();
    io.0.lock().unwrap().account_error=true;clock.store(1_010_000,Ordering::SeqCst);
    worker.observe_health();
    let snapshot=worker.snapshot(None).unwrap();
    assert_eq!(snapshot["accountReady"],true,"A read timeout is not evidence of logout or provider failure");
    assert!(snapshot["error"].is_null());
    assert_eq!(snapshot["startupStages"][1]["status"],"ready");
    io.0.lock().unwrap().account_error=false;
    io.0.lock().unwrap().account_reply=Some(json!({"requiresOpenaiAuth":true,"account":null}));clock.store(1_020_000,Ordering::SeqCst);
    worker.observe_health();assert_eq!(worker.snapshot(None).unwrap()["accountReady"],false);
    assert_eq!(io.count("turn/start"),0);
}

#[tokio::test]
async fn unselected_project_never_authorizes_the_assistant_workspace() {
    let mut f = Fixture::new(false).await;
    f.call("assistant/send", json!({"message":"帮我看看codex2项目"}), "project-lookup", false).await.unwrap();
    let call = f.io.0.lock().unwrap().calls.iter()
        .find(|(_, method, _)| method == "turn/start").unwrap().2.clone();
    let text = call["input"][0]["text"].as_str().unwrap();
    let handoffs: Value = serde_json::from_str(text.strip_prefix("User handoffs: ").unwrap().split('\n').next().unwrap()).unwrap();
    assert_eq!(handoffs[0]["authorizedDirectories"], json!([]));
    assert!(f.read().await["tasks"].as_array().unwrap().is_empty());
    f.stop().await;
}

#[tokio::test]
async fn unrelated_unknown_does_not_block_new_input_or_replay_command() {
    let mut f = Fixture::new(false).await;
    f.io.0.lock().unwrap().lose_method = Some("turn/start".into());
    let first = f.send("old-unknown").await;
    let original = Fixture::op(&first, "Coordinator");
    assert_eq!(original["phase"], "Unknown");
    assert_eq!(first["runtimeReady"], true);
    assert_eq!(first["accountReady"], true);
    assert_eq!(first["acceptingMessages"], true);
    let second = f.send("independent-input").await;
    assert_eq!(f.io.count("thread/start"), 2);
    assert_eq!(f.io.count("turn/start"), 2);
    assert_eq!(second["operations"].as_array().unwrap().iter().find(|op|op["id"]==original["id"]).unwrap()["phase"], "Unknown");
    assert!(second["operations"].as_array().unwrap().iter().any(|op|op["phase"]=="Running"));
    f.send("independent-input").await;
    f.send("old-unknown").await;
    assert_eq!(f.io.count("thread/start"), 2);
    assert_eq!(f.io.count("turn/start"), 2);
    f.stop().await;
}

#[tokio::test]
async fn accepted_send_reply_does_not_wait_for_native_dispatch() {
    let mut f = Fixture::new(false).await;
    let gate = Arc::new(RequestGate::default());
    f.io.0.lock().unwrap().request_gate = Some(("thread/start".into(), gate.clone()));
    let actor = f.actor.as_ref().unwrap().clone();
    let directory = f.project.path().to_path_buf();
    let mut send = tokio::spawn(async move {
        actor.request_from_device("assistant/send", json!({"message":"Only once", "threadId":"desktop-thread"}),
            "prompt-receipt".into(), Some(directory), "phone".into()).await
    });
    tokio::time::timeout(Duration::from_secs(3), async {
        while !gate.entered.load(Ordering::Acquire) { tokio::time::sleep(Duration::from_millis(5)).await; }
    }).await.unwrap();
    let receipt = read_completed_command(&f.root.path().join("assistant"), "phone", "prompt-receipt").unwrap();
    let early = tokio::time::timeout(Duration::from_millis(200), &mut send).await;
    gate.release();
    let replied_before_release = early.is_ok();
    let reply = match early { Ok(value) => value.unwrap().unwrap(), Err(_) => send.await.unwrap().unwrap() };
    f.read().await;
    assert_eq!(f.io.count("thread/start"), 1);
    assert_eq!(f.io.count("turn/start"), 1);
    f.stop().await;
    assert!(receipt.is_some(), "Acceptance must already be durable");
    assert_eq!(reply["accepted"], true);
    assert!(replied_before_release, "Committed send acknowledgment waited for native dispatch");
}

#[tokio::test]
async fn read_wait_is_bounded_while_native_dispatch_is_blocked() {
    let mut f = Fixture::new(false).await;
    let gate = Arc::new(RequestGate::default());
    f.io.0.lock().unwrap().request_gate = Some(("thread/start".into(), gate.clone()));
    let actor = f.actor.as_ref().unwrap().clone();
    let sender = actor.clone();
    let send = tokio::spawn(async move {
        sender.request("assistant/send", json!({"message":"One request"}), "once".into(), None).await
    });
    tokio::time::timeout(Duration::from_secs(3), async {
        while !gate.entered.load(Ordering::Acquire) { tokio::time::sleep(Duration::from_millis(5)).await; }
    }).await.unwrap();
    let read = tokio::time::timeout(Duration::from_secs(3), actor.request("assistant/read", json!({}), "bounded-read".into(), None)).await;
    let cache = actor.snapshot();
    gate.release();
    send.await.unwrap().unwrap();
    f.read().await;
    drop(actor);
    f.stop().await;
    assert_eq!(cache["fresh"], false);
    assert_eq!(cache["snapshotSource"], "worker_cache");
    assert!(read.is_ok(), "Read waited beyond its budget instead of allowing the Broker cache fallback");
    assert!(read.unwrap().is_err());
}
