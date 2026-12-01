use super::*;

const CREATED: i64 = 1_700_000_000_000;
const DUE: i64 = CREATED + 1_123;
const EDITED: i64 = DUE + 450 * 86_400_000;

async fn completed_once() -> (Fixture, Value) {
    completed_once_in_zone("UTC").await
}

async fn completed_once_in_zone(zone: &str) -> (Fixture, Value) {
    let f = Fixture::new(false).await;
    f.at(CREATED);
    let created = f.call("assistant/schedule/create", json!({
        "threadId":"desktop-thread",
        "spec":{"kind":{"Once":{"at_ms":DUE}},"zone":{"name":zone},"prompt":"Original report","writes":false}
    }), "create-once", true).await.unwrap();
    let schedule = created["snapshot"]["schedules"][0].clone();
    f.at(DUE);
    let started = f.read().await;
    let execution = Fixture::mapping(&Fixture::op(&started, "Execution"));
    f.io.complete(&execution, "The scheduled report is complete.");
    let finished = f.read().await;
    assert_eq!(finished["tasks"][0]["status"], "done");
    assert_eq!(finished["scheduleRuns"][0]["status"], "done");
    assert!(finished["schedules"][0]["next_ms"].is_null());
    f.at(EDITED);
    (f, schedule)
}

fn edit_params(schedule: &Value, policy: &str) -> Value {
    let mut spec = schedule["spec"].clone();
    spec["prompt"] = json!("Clarified report description");
    // Only the host's retained rules are trusted. Phone-supplied coverage must not be used.
    spec["zone"] = json!({"name":"UTC","from_ms":-1,"until_ms":0,"initial_offset_seconds":999999});
    json!({"scheduleId":schedule["id"],"missedPolicy":policy,"spec":spec})
}

async fn assert_completed_edit_does_not_replay(policy: &str) {
    let (mut f, original) = completed_once().await;
    let before = f.read().await;
    let turns = f.io.count("turn/start");
    let params = edit_params(&original, policy);
    let reply = f
        .call(
            "assistant/schedule/update",
            params.clone(),
            "edit-once",
            false,
        )
        .await
        .unwrap();
    assert_eq!(reply["accepted"], true);
    let saved = &reply["snapshot"]["schedules"][0];
    assert_eq!(saved["spec"]["prompt"], "Clarified report description");
    assert_eq!(saved["missed_policy"], policy);
    for field in ["kind", "zone", "directory", "writes"] {
        assert_eq!(
            saved["spec"][field], original["spec"][field],
            "Retain {field}"
        );
    }
    assert!(saved["next_ms"].is_null());
    assert_eq!(reply["snapshot"]["scheduleRuns"], before["scheduleRuns"]);
    assert_eq!(reply["snapshot"]["tasks"], before["tasks"]);
    f.at(EDITED + 86_400_000);
    f.call(
        "assistant/schedule/update",
        params.clone(),
        "edit-once",
        false,
    )
    .await
    .unwrap();
    f.stop().await;
    f.start().await;
    let reopened = f.read().await;
    assert_eq!(&reopened["schedules"][0], saved);
    assert_eq!(reopened["scheduleRuns"], before["scheduleRuns"]);
    assert_eq!(reopened["tasks"], before["tasks"]);
    f.call("assistant/schedule/update", params, "edit-once", false)
        .await
        .unwrap();
    assert_eq!(
        f.io.count("turn/start"),
        turns,
        "Editing and replaying its receipt must not execute the one-shot again"
    );
    f.stop().await;
}

#[tokio::test]
async fn retained_one_shot_completed_prompt_edit_skip_keeps_date_and_does_not_replay() {
    assert_completed_edit_does_not_replay("skip").await;
}

#[tokio::test]
async fn retained_one_shot_completed_prompt_edit_run_once_keeps_date_and_does_not_replay() {
    assert_completed_edit_does_not_replay("run_once").await;
}

#[tokio::test]
async fn retained_one_shot_changed_instant_zone_and_recurring_kind_use_current_host_rules() {
    let (mut f, original) = completed_once().await;
    let params = edit_params(&original, "skip");
    let before = f.read().await;
    let turns = f.io.count("turn/start");
    let mut changed_time = params.clone();
    changed_time["spec"]["kind"]["Once"]["at_ms"] = json!(DUE + 1);
    let mut changed_zone = params.clone();
    changed_zone["spec"]["zone"]["name"] = json!("America/New_York");
    let mut bad_zone = params.clone();
    bad_zone["spec"]["zone"]["name"] = json!("Unknown/Zone");
    let mut equivalent_zone = params.clone();
    equivalent_zone["spec"]["zone"]["name"] = json!("Etc/UTC");
    for (index, invalid) in [changed_time, changed_zone, bad_zone, equivalent_zone]
        .into_iter()
        .enumerate()
    {
        assert!(
            f.call(
                "assistant/schedule/update",
                invalid,
                &format!("invalid-{index}"),
                false
            )
            .await
            .is_err()
        );
        assert_eq!(f.read().await["schedules"], before["schedules"]);
    }
    assert!(
        f.call(
            "assistant/schedule/create",
            json!({"spec":params["spec"]}),
            "new-old-date",
            false
        )
        .await
        .is_err(),
        "A newly created schedule cannot borrow another schedule's historical coverage"
    );
    // An explicit new future date and timezone still use fresh authoritative host rules.
    let mut future = params.clone();
    future["spec"]["kind"]["Once"]["at_ms"] = json!(EDITED + 60_000);
    future["spec"]["zone"]["name"] = json!("America/New_York");
    let updated = f
        .call("assistant/schedule/update", future, "new-date", false)
        .await
        .unwrap();
    assert_eq!(
        updated["snapshot"]["schedules"][0]["next_ms"],
        EDITED + 60_000
    );
    assert_eq!(
        updated["snapshot"]["schedules"][0]["spec"]["zone"],
        serde_json::to_value(zone_rules("America/New_York", EDITED).unwrap()).unwrap()
    );
    let mut recurring = params;
    recurring["spec"]["kind"] = json!({"Daily":{"hour":9,"minute":30}});
    let updated = f
        .call("assistant/schedule/update", recurring, "new-kind", false)
        .await
        .unwrap();
    assert_eq!(
        updated["snapshot"]["schedules"][0]["spec"]["zone"],
        serde_json::to_value(zone_rules("UTC", EDITED).unwrap()).unwrap()
    );
    assert!(
        updated["snapshot"]["schedules"][0]["next_ms"]
            .as_i64()
            .unwrap()
            > EDITED
    );
    assert_eq!(f.io.count("turn/start"), turns);
    f.stop().await;
}

#[tokio::test]
async fn retained_one_shot_edit_cannot_widen_authority_or_replace_its_project() {
    let (mut f, original) = completed_once().await;
    let params = edit_params(&original, "run_once");
    let before = f.read().await;
    let mut widened = params.clone();
    widened["spec"]["writes"] = true.into();
    assert!(
        f.call("assistant/schedule/update", widened, "widen", false)
            .await
            .is_err()
    );
    assert_eq!(f.read().await["schedules"], before["schedules"]);
    let mut redirected = params.clone();
    redirected["spec"]["directory"] = json!(f.root.path());
    let changed = f
        .call(
            "assistant/schedule/update",
            redirected,
            "ignore-phone-directory",
            false,
        )
        .await
        .unwrap();
    assert_eq!(
        changed["snapshot"]["schedules"][0]["spec"]["directory"],
        original["spec"]["directory"]
    );
    assert_eq!(changed["snapshot"]["schedules"][0]["spec"]["writes"], false);
    f.io.0.lock().unwrap().permissions.remove("desktop-thread");
    assert!(
        f.call("assistant/schedule/update", params, "revoked-source", false)
            .await
            .is_err()
    );
    f.stop().await;
}

#[tokio::test]
async fn retained_one_shot_requires_explicit_exact_zone_name_even_for_default_zone() {
    let (mut f, original) = completed_once_in_zone("Asia/Shanghai").await;
    let before = f.read().await;
    for (index, zone) in [json!({}), json!({"name":null}), json!({"name":42})]
        .into_iter()
        .enumerate()
    {
        let mut params = edit_params(&original, "skip");
        params["spec"]["zone"] = zone;
        assert!(
            f.call(
                "assistant/schedule/update",
                params,
                &format!("missing-zone-{index}"),
                false
            )
            .await
            .is_err()
        );
        assert_eq!(f.read().await["schedules"], before["schedules"]);
    }
    f.stop().await;
}
