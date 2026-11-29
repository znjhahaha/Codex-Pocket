use super::*;

#[tokio::test]
async fn job_continuation_uses_entrusted_execution_when_original_source_is_unloaded() {
    let mut f=Fixture::new(false).await;
    let s=f.send("original-job").await;
    let lead=Fixture::mapping(&Fixture::op(&s,"Coordinator"));
    f.io.tool(json!(9700),&lead,"original-job-tool","assistant_dispatch_session",
        json!({"title":"Report","prompt":"Write report","directory":f.project.path(),"writes":true,"use_worktree":false}));
    let first=f.read().await;
    let execution=Fixture::op(&first,"Execution");let mapping=Fixture::mapping(&execution);
    f.io.complete(&mapping,"Original report finished");f.read().await;
    {
        let mut native=f.io.0.lock().unwrap();
        let mut proof=native.permissions.remove("desktop-thread").unwrap();
        proof.thread_id=mapping.thread_id.clone();proof.generation="current-execution-owner".into();
        native.permissions.insert(mapping.thread_id.clone(),proof);
    }
    let starts=f.io.count("thread/start");let turns=f.io.count("turn/start");
    f.io.tool(json!(9701),&lead,"continue-original","assistant_steer_session",
        json!({"task_id":execution["task_id"],"instruction":"Add the requested conclusion"}));
    let s=f.read().await;
    let next=s["operations"].as_array().unwrap().iter().find(|o|o["role"]=="Execution"&&o["id"]!=execution["id"]).unwrap();
    assert_eq!(next["phase"],"Running","{s}");
    assert_eq!(next["mapping"]["thread_id"],mapping.thread_id);
    assert_eq!(f.io.count("thread/start"),starts,"A continuation must retain its native session");
    assert_eq!(f.io.count("turn/start"),turns+1);
    assert_eq!(s["projectAuthorization"][0]["verified"],false,"No replacement global project grant");
    f.read().await;assert_eq!(f.io.count("turn/start"),turns+1);
    // A missing execution proof pauses only the next child. Restoring proof
    // alone must not replay it; the existing task-resume action is explicit.
    let next_mapping=Fixture::mapping(next);
    f.io.complete(&next_mapping,"Updated report");f.read().await;
    let proof=f.io.0.lock().unwrap().permissions.remove(&mapping.thread_id).unwrap();
    f.io.tool(json!(9702),&lead,"third-stage","assistant_steer_session",
        json!({"task_id":execution["task_id"],"instruction":"Clarify the final recommendation"}));
    let paused=f.read().await;
    let child=paused["operations"].as_array().unwrap().iter().find(|o|o["role"]=="Execution"&&o["phase"]=="Paused").unwrap();
    let task=child["task_id"].clone();
    assert!(child["mapping"].is_null());
    f.io.0.lock().unwrap().permissions.insert(mapping.thread_id.clone(),proof);
    f.read().await;assert_eq!(f.io.count("turn/start"),turns+1);
    let result=f.call("assistant/task/resume",json!({"taskId":task}),"explicit-continue",false).await.unwrap();
    let running=result["snapshot"]["operations"].as_array().unwrap().iter()
        .find(|o|o["task_id"]==task&&o["phase"]=="Running").unwrap();
    assert_eq!(running["mapping"]["thread_id"],mapping.thread_id);
    f.call("assistant/task/resume",json!({"taskId":task}),"explicit-continue",false).await.unwrap();
    assert!(f.call("assistant/task/resume",json!({"taskId":execution["task_id"]}),"explicit-continue",false).await.is_err());
    assert_eq!(f.io.count("turn/start"),turns+2);
    assert_eq!(f.io.count("thread/start"),starts);
    f.stop().await;
}

#[tokio::test]
async fn artifact_review_tools_read_complete_immutable_text_with_exact_scope_and_version() {
    let mut f = Fixture::new(false).await;
    let s = f.send("review-report").await;
    let lead = Fixture::mapping(&Fixture::op(&s, "Coordinator"));
    let s = f.create(&lead, 9400, "Produce a report for review").await;
    let execution = Fixture::op(&s, "Execution");
    let report = f.project.path().join("report.md");
    let outside = f.root.path().join("outside.txt");
    let binary = f.project.path().join("binary.txt");
    std::fs::write(&outside,"Unauthorized content").unwrap();
    std::fs::write(&binary,b"binary\0data").unwrap();
    let original = "结论：项目具备离线读取能力；建议先验证权限。\n".repeat(600);
    std::fs::write(&report, &original).unwrap();
    f.io.complete(&Fixture::mapping(&execution), &format!("IQA_VERIFY_example exit 0\n[report]({}) [outside]({}) [binary]({})",
        report.display(),outside.display(),binary.display()));
    let s = f.read().await;
    let file = s["artifacts"].as_array().unwrap().iter().find(|a| a["name"]=="report.md").unwrap().clone();
    f.io.tool(json!(9401), &lead, "list-review", "assistant_list_artifacts", json!({"task_id":execution["task_id"],"limit":1}));
    f.read().await;
    let manifest = housekeeping_answer(&f.io, &json!(9401));
    assert_eq!(manifest["artifacts"].as_array().unwrap().len(), 1);
    assert_eq!(manifest["contentRead"], false);
    assert!(manifest["nextAfter"].is_string());
    let mut ids=vec![manifest["artifacts"][0]["id"].clone()];
    let mut after=manifest["nextAfter"].clone();
    for page in 0..8 {
        let id=9460+page;
        f.io.tool(json!(id),&lead,&format!("list-review-{page}"),"assistant_list_artifacts",
            json!({"task_id":execution["task_id"],"limit":1,"after":after}));
        f.read().await;
        let next=housekeeping_answer(&f.io,&json!(id));
        assert!(next["artifacts"][0].get("content").is_none());
        ids.push(next["artifacts"][0]["id"].clone());
        after=next["nextAfter"].clone();
        if after.is_null(){break;}
    }
    let mut expected=s["artifacts"].as_array().unwrap().iter().filter(|a|a["taskId"]==execution["task_id"])
        .map(|a|a["id"].clone()).collect::<Vec<_>>();
    expected.sort_by_key(Value::to_string);
    assert_eq!(ids,expected,"Every output is listed once, without content masquerading as a review");
    std::fs::write(&report, "Newer unreviewed content").unwrap();
    let starts = f.io.count("turn/start");
    let mut offset = 0;
    let mut text = String::new();
    for page in 0..20 {
        let id = 9410 + page;
        f.io.tool(json!(id), &lead, &format!("read-review-{page}"), "assistant_read_artifact",
            json!({"artifact_id":file["id"],"version":file["version"],"offset":offset}));
        f.read().await;
        let read = housekeeping_answer(&f.io, &json!(id));
        assert_eq!(read["contentRead"], true);
        assert_eq!(read["version"], file["version"]);
        text.push_str(read["text"].as_str().unwrap());
        let Some(next) = read["nextOffset"].as_u64() else { break; };
        assert!(next > offset); offset = next;
    }
    assert_eq!(text, original);
    for (id, args) in [(9450,json!({"artifact_id":file["id"],"version":"wrong"})),
        (9451,json!({"artifact_id":file["id"],"version":file["version"],"path":report}))] {
        f.io.tool(json!(id), &lead, &format!("bad-review-{id}"), "assistant_read_artifact", args);
        f.read().await;
        assert_eq!(f.io.answers().iter().find(|(native,_)|native==&json!(id)).unwrap().1["success"], false);
    }
    assert_eq!(f.io.count("turn/start"), starts, "Reviewing must not dispatch a second job");
    let result=s["artifacts"].as_array().unwrap().iter().find(|a|a["kind"]=="text" && a["taskId"]==execution["task_id"]).unwrap();
    f.io.tool(json!(9480),&lead,"result-review","assistant_read_artifact",json!({"artifact_id":result["id"],"version":result["version"]}));
    f.read().await;
    assert!(housekeeping_answer(&f.io,&json!(9480))["text"].as_str().unwrap().contains("IQA_VERIFY_example exit 0"),"Execution evidence remains intact");
    for (i,name) in ["outside.txt","binary.txt"].into_iter().enumerate() {
        let artifact=s["artifacts"].as_array().unwrap().iter().find(|a|a["name"]==name).unwrap();
        let id=9490+i;
        f.io.tool(json!(id),&lead,&format!("unreadable-{i}"),"assistant_read_artifact",json!({"artifact_id":artifact["id"],"version":artifact["version"]}));
        f.read().await;
        assert_eq!(f.io.answers().iter().find(|(native,_)|native==&json!(id)).unwrap().1["success"],false);
    }
    let created=f.call("assistant/v2/conversation/create",json!({"title":"Other"}),"other-review-chat",false).await.unwrap();
    let other=f.call("assistant/send",json!({"conversationId":created["conversation"]["id"],"message":"Review"}),"other-review-send",false).await.unwrap();
    let other_id=created["conversation"]["id"].clone();
    let snapshot=f.call("assistant/read",json!({"conversationId":other_id}),"other-review-read",false).await.unwrap();
    let other_lead=Fixture::mapping(&Fixture::op(&snapshot,"Coordinator"));
    drop(other);
    for (id,name,args) in [(9495,"assistant_list_artifacts",json!({"task_id":execution["task_id"]})),
        (9496,"assistant_read_artifact",json!({"artifact_id":file["id"],"version":file["version"]}))] {
        f.io.tool(json!(id),&other_lead,&format!("cross-conversation-{id}"),name,args);
        f.read().await;
        assert_eq!(f.io.answers().iter().find(|(native,_)|native==&json!(id)).unwrap().1["success"],false);
    }
    f.stop().await;
}

#[tokio::test]
async fn assistant_attachment_image_artifact_continuation_consumes_selected_immutable_version() {
    let mut f=Fixture::new(false).await;
    let s=f.send("image-artifact").await;
    let lead=Fixture::mapping(&Fixture::op(&s,"Coordinator"));
    let s=f.create(&lead,9302,"Create image").await;
    let execution=Fixture::mapping(&Fixture::op(&s,"Execution"));
    let image=f.project.path().join("diagram.png");let original=b"\x89PNG\r\n\x1a\noriginal-version";
    std::fs::write(&image,original).unwrap();
    f.io.complete(&execution,&format!("[diagram]({})",image.display()));
    let snapshot=f.read().await;
    let file=snapshot["artifacts"].as_array().unwrap().iter().find(|a|a["name"]=="diagram.png").unwrap().clone();
    assert_eq!(file["availability"],"available");
    std::fs::write(&image,b"\x89PNG\r\n\x1a\nnewer-version").unwrap();
    f.call("assistant/send",json!({"message":"Revise the selected image","taskId":file["taskId"],
        "artifactId":file["id"],"artifactVersion":file["version"]}),"continue-image",false).await.unwrap();
    let state=f.io.0.lock().unwrap();
    let input=state.calls.iter().rev().filter(|(_,method,_)|method=="turn/start").flat_map(|(_,_,p)|p["input"].as_array().unwrap())
        .find(|i|i["type"]=="localImage").expect("selected image must reach native input");
    let path=PathBuf::from(input["path"].as_str().unwrap());
    assert_ne!(path,image);assert_eq!(std::fs::read(path).unwrap(),original);
    drop(state);f.stop().await;
}

#[tokio::test]
async fn product_general_schedule_creates_owned_workspace_task_and_keeps_history() {
    let mut f=Fixture::new(false).await;
    let created=f.call("assistant/schedule/create",json!({"spec":{"prompt":"Make a daily brief","kind":{"Daily":{"hour":9,"minute":0}},"writes":false,"zone":{"name":"Asia/Shanghai"}}}),"general-schedule",false).await.unwrap();
    let schedule=created["snapshot"]["schedules"][0].clone();
    assert!(created["snapshot"]["projectAuthorization"].as_array().unwrap().is_empty());
    assert_eq!(schedule["missed_policy"],"skip");
    let id=schedule["id"].as_str().unwrap();
    f.call("assistant/schedule/run",json!({"scheduleId":id}),"manual",false).await.unwrap();
    f.call("assistant/schedule/run",json!({"scheduleId":id}),"manual",false).await.unwrap();
    let state=f.read().await;
    assert_eq!(state["tasks"].as_array().unwrap().len(),1);
    assert_eq!(state["scheduleRuns"].as_array().unwrap().len(),1);
    assert_eq!(state["scheduleRuns"][0]["task_id"],state["tasks"][0]["id"]);
    assert_eq!(PathBuf::from(state["tasks"][0]["directory"].as_str().unwrap()),dunce::canonicalize(f.root.path().join("assistant/workspace")).unwrap());
    f.stop().await;
}

#[tokio::test]
async fn product_artifact_snapshot_is_immutable_and_rejects_outside_task_scope() {
    let mut f=Fixture::new(false).await;
    let s=f.send("artifact").await;
    let coordinator=Fixture::mapping(&Fixture::op(&s,"Coordinator"));
    let s=f.create(&coordinator,9301,"Write report").await;
    let execution=Fixture::mapping(&Fixture::op(&s,"Execution"));
    let report=f.project.path().join("report.txt");
    let outside=f.root.path().join("outside.txt");
    std::fs::write(&report,b"original version").unwrap();
    std::fs::write(&outside,b"not authorized").unwrap();
    f.io.complete(&execution,&format!("[report]({}) [outside]({})",report.display(),outside.display()));
    let snapshot=f.read().await;
    let artifacts=snapshot["artifacts"].as_array().unwrap();
    let file=artifacts.iter().find(|a|a["name"]=="report.txt").unwrap().clone();
    assert_eq!(file["availability"],"available");
    assert_eq!(artifacts.iter().find(|a|a["name"]=="outside.txt").unwrap()["availability"],"unavailable");
    std::fs::write(&report,b"new overwritten version").unwrap();
    let content=f.call("assistant/artifact/read",json!({"artifactId":file["id"],"offset":0}),"download",false).await.unwrap();
    use base64::Engine;
    assert_eq!(base64::engine::general_purpose::STANDARD.decode(content["data"].as_str().unwrap()).unwrap(),b"original version");
    assert!(f.call("assistant/artifact/read",json!({"artifactId":file["id"],"path":outside}),"phone-path",false).await.is_err());
    assert!(f.call("assistant/send",json!({"message":"continue", "taskId":file["taskId"],"artifactId":file["id"],"artifactVersion":"wrong-version"}),"wrong-version",false).await.is_err());
    let continued=f.call("assistant/send",json!({"message":"continue", "taskId":file["taskId"],"artifactId":file["id"],"artifactVersion":file["version"]}),"continue-original",false).await.unwrap();
    assert!(continued["snapshot"]["deliveries"].as_array().unwrap().iter().any(|d|d["message"].as_str().is_some_and(|m|m.contains("Read-only source snapshot:") && m.contains(file["sha256"].as_str().unwrap()))));
    f.stop().await;
}
