use super::*;

#[test]
fn the_ledger_keeps_an_assistant_command_without_the_assistants_whole_state() {
    let state = json!({"assistantId":"a","coordinatorThreadId":"t","messages":["long"],"enabled":true});
    // The reply that is the state, and the reply that carries it.
    assert_eq!(retained_result(&state), Some(json!({"pocketOmitted":"assistantState"})));
    let kept = retained_result(&json!({"accepted":true,"commandId":"c","result":{"id":"r"},"snapshot":state})).unwrap();
    assert_eq!(kept, json!({"accepted":true,"commandId":"c","result":{"id":"r"},"snapshot":{"pocketOmitted":"assistantState"}}));
    // Every other reply is kept as it was sent: a retried start still learns its thread.
    for ordinary in [json!({"thread":{"id":"t"}}), json!({"turn":{"id":"u"}}), json!({"snapshot":{"other":1}}), json!(null)] {
        assert_eq!(retained_result(&ordinary), None);
        assert_eq!(retained(&ordinary), ordinary);
    }
}

#[tokio::test]
async fn opening_trims_replies_kept_in_full_and_a_repeat_is_still_answered() {
    let (dir, b) = tests::fixture().await;
    let key = CommandKey { caller_id: "phone".into(), command_id: "send".into() };
    let large = json!({"accepted":true,"commandId":"send","result":{"id":"r"},
        "snapshot":{"assistantId":"a","coordinatorThreadId":"t","messages":vec!["m"; 4096]}});
    {
        let mut state = b.state.lock().await;
        state.ledger.begin(key.clone(), b"body", storage::now()).unwrap();
        state.ledger.finish(&key, Status::Accepted { native_result: large.clone() }, storage::now()).unwrap();
        b.save_ledger(&state).unwrap();
    }
    let before = std::fs::metadata(dir.path().join("commands.json")).unwrap().len();
    let config = b.config.clone();
    drop(b);
    let (reopened, _events) = Broker::open(config, dir.path().into()).unwrap();
    let after = std::fs::metadata(dir.path().join("commands.json")).unwrap().len();
    assert!(after * 10 < before, "the retained reply was not trimmed: {before} -> {after}");
    // The command is still the same command with the same outcome, and a different body under
    // its identity is still refused.
    let mut state = reopened.state.lock().await;
    assert_eq!(state.ledger.begin(key.clone(), b"body", storage::now()).unwrap(), Begin::Existing(Status::Accepted {
        native_result: json!({"accepted":true,"commandId":"send","result":{"id":"r"},"snapshot":{"pocketOmitted":"assistantState"}}),
    }));
    assert_eq!(state.ledger.begin(key, b"other", storage::now()), Err(LedgerError::BodyConflict));
    drop(state);
    // Without an assistant to read, the place of its state stays marked rather than invented.
    let shown = reopened.replayed(json!({"accepted":true,"snapshot":{"pocketOmitted":"assistantState"}})).await;
    assert!(shown["accepted"] == true && (shown["snapshot"]["pocketOmitted"] == "assistantState" || shown["snapshot"].get("enabled").is_some()));
    assert_eq!(reopened.replayed(json!({"thread":{"id":"t"}})).await, json!({"thread":{"id":"t"}}));
}

#[tokio::test]
async fn a_recovery_that_cannot_move_does_not_keep_a_new_codex_from_being_found() {
    let (_dir, b) = tests::fixture().await;
    // The drive waits here for as long as this is held, as it would on a runtime that never answers.
    let held = b.access.lock().await;
    let discovery = tokio::spawn(b.clone().discover());
    let found = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let progress = b.discovery_progress();
            if progress["scan"]["rounds"].as_u64().unwrap() >= 1 && progress["drive"]["stage"] == "access" {
                return progress;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }).await.expect("the scan did not finish a round beside a waiting drive");
    assert_eq!(found["drive"]["rounds"], 0);
    // The scan published what it saw: the fixture's runtime directory does not exist.
    assert!(b.state.lock().await.discovery_errors.contains(&("desktop".to_string(), "discovery_unavailable".to_string())));
    drop(held);
    tokio::time::timeout(Duration::from_secs(10), async {
        while b.discovery_progress()["drive"]["rounds"].as_u64().unwrap() == 0 {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }).await.expect("the drive did not continue once it could");
    discovery.abort();
}

#[tokio::test]
async fn a_round_that_panics_is_not_the_last() {
    let (_dir, b) = tests::fixture().await;
    b.discovery_fault.store(true, std::sync::atomic::Ordering::Release);
    let discovery = tokio::spawn(b.clone().discover());
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let scan = b.discovery_progress()["scan"].clone();
            if scan["restarts"] == 1 && scan["rounds"].as_u64().unwrap() >= 1 { break; }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }).await.expect("discovery did not start again after its round panicked");
    assert!(!discovery.is_finished());
    discovery.abort();
}

#[tokio::test]
async fn ending_discovery_ends_its_rounds() {
    let (_dir, b) = tests::fixture().await;
    let discovery = tokio::spawn(b.clone().discover());
    tokio::time::timeout(Duration::from_secs(10), async {
        while b.discovery_progress()["scan"]["rounds"].as_u64().unwrap() == 0 { tokio::time::sleep(Duration::from_millis(20)).await; }
    }).await.unwrap();
    // Ending the outer task takes its rounds with it: none is left running unowned.
    discovery.abort();
    let _ = discovery.await;
    let rounds = b.discovery_progress()["scan"]["rounds"].as_u64().unwrap();
    tokio::time::sleep(Duration::from_millis(2600)).await;
    assert_eq!(b.discovery_progress()["scan"]["rounds"].as_u64().unwrap(), rounds);
}
