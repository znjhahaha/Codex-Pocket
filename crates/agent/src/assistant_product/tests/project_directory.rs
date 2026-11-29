use super::*;
use crate::assistant::project_directory::{self, DirectoryRequest};

#[tokio::test]
async fn coordinator_project_read_reads_selected_readme_without_a_job() {
    let mut f=Fixture::new(false).await;
    std::fs::write(f.project.path().join("README.md"), "# Pocket\nA Windows and Android assistant.\n").unwrap();
    let first=f.send("read-readme").await;
    let scope=Fixture::mapping(&Fixture::op(&first,"Coordinator"));
    for (id,name,path) in [(81,"assistant_list_project_files",""),(82,"assistant_read_project_file","README.md")] {
        f.io.tool(json!(id),&scope,&format!("direct-{id}"),name,json!({"directory":f.project.path(),"path":path}));
        let snapshot=f.read().await;
        let result=housekeeping_answer(&f.io,&json!(id));
        assert_eq!(result["readOnly"],true);
        if id==82 {assert_eq!(result["text"],"# Pocket\nA Windows and Android assistant.\n");}
        assert!(snapshot["tasks"].as_array().unwrap().is_empty());
        assert!(snapshot["jobs"].as_array().unwrap().is_empty());
    }
    assert_eq!(f.io.count("thread/start"),1);
    assert_eq!(f.io.count("turn/start"),1);
    let params=f.io.0.lock().unwrap().calls.iter().find(|(_,m,_)|m=="thread/start").unwrap().2.clone();
    assert_eq!(params["sandbox"],"read-only");
    assert!(params["baseInstructions"].as_str().unwrap().contains("Handle simple work directly"));
    assert!(!params["baseInstructions"].as_str().unwrap().contains("never explore a repository"));
    f.stop().await;
}

struct DirectoryReader {
    calls: Arc<Mutex<Vec<DirectoryRequest>>>,
    rows: Vec<Value>,
}

#[tokio::test]
async fn coordinator_project_read_rejects_unselected_escape_binary_and_revoked_source() {
    let mut f=Fixture::new(false).await;
    std::fs::write(f.project.path().join("README.md"),"selected project").unwrap();
    std::fs::write(f.project.path().join("binary.bin"),b"hidden\0data").unwrap();
    let first=f.send("read-boundary").await;
    let scope=Fixture::mapping(&Fixture::op(&first,"Coordinator"));
    for (id,directory,path) in [
        (91,f.root.path(),"assistant/assistant.db"),
        (92,f.project.path(),"../outside.txt"),
        (93,f.project.path(),"binary.bin"),
    ] {
        f.io.tool(json!(id),&scope,&format!("rejected-{id}"),"assistant_read_project_file",json!({"directory":directory,"path":path}));
        let snapshot=f.read().await;
        let answer=f.io.answers().into_iter().find(|(native,_)|native==&json!(id)).unwrap().1;
        assert_eq!(answer["success"],false,"{answer}");
        assert!(snapshot["jobs"].as_array().unwrap().is_empty());
    }
    f.io.0.lock().unwrap().permissions.remove("desktop-thread");
    f.io.tool(json!(94),&scope,"revoked","assistant_read_project_file",json!({"directory":f.project.path(),"path":"README.md"}));
    let snapshot=f.read().await;
    let answer=f.io.answers().into_iter().find(|(native,_)|native==&json!(94)).unwrap().1;
    assert_eq!(answer["success"],false,"{answer}");
    assert!(!answer.to_string().contains("selected project"));
    assert_eq!(snapshot["projectAuthorization"][0]["verified"],false);
    assert!(snapshot["tasks"].as_array().unwrap().is_empty());
    assert_eq!(f.io.count("turn/start"),1);
    f.stop().await;
}

#[tokio::test]
async fn coordinator_project_read_pages_text_and_preserves_read_only_grant() {
    let mut f=Fixture::new(false).await;
    f.io.0.lock().unwrap().permissions.get_mut("desktop-thread").unwrap().settings["sandboxPolicy"]=json!({"type":"readOnly"});
    let body="中".repeat(3500);
    std::fs::write(f.project.path().join("README.md"),&body).unwrap();
    let first=f.send("read-pages").await;
    let scope=Fixture::mapping(&Fixture::op(&first,"Coordinator"));
    let mut offset=0;
    let mut collected=String::new();
    for id in 101..103 {
        f.io.tool(json!(id),&scope,&format!("page-{id}"),"assistant_read_project_file",json!({"directory":f.project.path(),"path":"README.md","offset":offset}));
        let snapshot=f.read().await;
        let result=housekeeping_answer(&f.io,&json!(id));
        collected.push_str(result["text"].as_str().unwrap());
        offset=result["nextOffset"].as_u64().unwrap_or(0);
        assert_eq!(snapshot["projectAuthorization"][0]["writable"],false);
        assert!(snapshot["jobs"].as_array().unwrap().is_empty());
        assert_eq!(result["truncated"],false);
    }
    assert_eq!(collected,body);
    assert_eq!(offset,0);
    f.stop().await;
}
impl ProjectPermissionReader for DirectoryReader {
    fn read(&self, _: &str, _: &str, _: &Path) -> Result<ProjectPermissionProof> {
        anyhow::bail!("Read-only catalog must not request a project grant")
    }
    fn directory(&self, request: DirectoryRequest) -> Result<Value> {
        self.calls.lock().unwrap().push(request.clone());
        match request {
            DirectoryRequest::SearchProjects {query,limit,cursor} => project_directory::search_page(&self.rows,&query,limit,true,cursor.as_deref()),
            DirectoryRequest::ListProjectSessions {config_store_id,directory,limit,cursor} =>
                project_directory::project_sessions_page(&self.rows,&config_store_id,&directory,limit,true,cursor.as_deref()),
            DirectoryRequest::ReadSession {config_store_id,thread_id,..} => {
                let row=self.rows.iter().find(|r|r["configStoreId"]==config_store_id && r["id"]==thread_id).context("Wrong session")?;
                Ok(json!({"session":project_directory::session(row)?,"messages":[{"role":"agentMessage","text":"Tests are running"}],"readOnly":true}))
            }
        }
    }
}

#[tokio::test]
async fn project_directory_dynamic_tools_reach_reader_and_reply_without_dispatching_work() {
    let mut f=Fixture::new(false).await;
    let calls=Arc::new(Mutex::new(Vec::new()));
    let thread="00000000-0000-0000-0000-000000000001";
    f.io.source_reader(Arc::new(DirectoryReader {
        calls:calls.clone(),
        rows:vec![json!({"id":thread,"configStoreId":"home","runtimeId":"desktop","cwd":"D:/codex2",
            "name":"Run verification","status":{"type":"active","activeFlags":[]}})],
    }));
    let first=f.call("assistant/send",json!({"message":"帮我看看codex2项目"}),"catalog-query",false).await.unwrap();
    let scope=Fixture::mapping(&Fixture::op(&first["snapshot"],"Coordinator"));
    let tools=f.io.0.lock().unwrap().calls.iter().find(|(_,m,_)|m=="thread/start").unwrap().2["dynamicTools"].clone();
    for name in ["assistant_search_projects","assistant_list_project_sessions","assistant_read_session"] {
        assert!(tools.as_array().unwrap().iter().any(|tool|tool["name"]==name));
    }
    for (n,name,args) in [
        (1,"assistant_search_projects",json!({"query":"codex2","limit":10})),
        (2,"assistant_list_project_sessions",json!({"config_store_id":"home","directory":"D:/codex2","limit":10})),
        (3,"assistant_read_session",json!({"config_store_id":"home","thread_id":thread,"limit":5})),
        (4,"assistant_search_projects",json!({"query":"查看code2项目","limit":10})),
    ] {
        f.io.tool(json!(n),&scope,&format!("catalog-{n}"),name,args);
        let snapshot=f.read().await;
        assert!(snapshot["tasks"].as_array().unwrap().is_empty());
        assert!(snapshot["jobs"].as_array().unwrap().is_empty());
        assert!(snapshot["projectAuthorization"].as_array().unwrap().is_empty());
    }
    let answers=f.io.answers();
    assert_eq!(answers.len(),4);
    assert!(answers[1].1.to_string().contains("running"));
    assert!(answers[2].1.to_string().contains("codex://threads/00000000-0000-0000-0000-000000000001"));
    assert!(answers[3].1.to_string().contains("approximate"));
    assert_eq!(calls.lock().unwrap().len(),4);
    assert_eq!(f.io.count("thread/start"),1);
    assert_eq!(f.io.count("turn/start"),1);
    f.call("assistant/send",json!({"message":"帮我看看codex2项目"}),"catalog-query",false).await.unwrap();
    assert_eq!(f.io.count("turn/start"),1);
    f.stop().await;
}

#[tokio::test]
async fn project_directory_rc76_typed_selection_without_attachment_reads_but_never_grants_files_or_jobs() {
    let mut f=Fixture::new(false).await;
    let directory=f.project.path().to_string_lossy().to_string();
    let name=f.project.path().file_name().unwrap().to_string_lossy().to_string();
    std::fs::write(f.project.path().join("README.md"),"file content must remain private").unwrap();
    let thread="00000000-0000-0000-0000-000000000001";
    let calls=Arc::new(Mutex::new(Vec::new()));
    f.io.source_reader(Arc::new(DirectoryReader {calls:calls.clone(),rows:vec![
        json!({"id":thread,"configStoreId":"home","runtimeId":"desktop","cwd":directory,
            "name":"当前验证会话","preview":"stale preview","status":{"type":"notLoaded"}}),
        json!({"id":"worktree-one","configStoreId":"home","cwd":format!("D:/worktrees/one/{name}")}),
        json!({"id":"worktree-two","configStoreId":"home","cwd":format!("D:/worktrees/two/{name}")}),
    ]}));
    let first=f.call("assistant/send",json!({"message":format!("查看{name}项目")}),"rc76-discover",false).await.unwrap();
    let scope=Fixture::mapping(&Fixture::op(&first["snapshot"],"Coordinator"));
    f.io.tool(json!(201),&scope,"rc76-discover","assistant_search_projects",json!({"query":name,"limit":10}));
    f.read().await;
    let found=housekeeping_answer(&f.io,&json!(201));
    assert_eq!(found["candidateCount"],3);assert_eq!(found["requiresSelection"],true);
    f.io.complete(&scope,"请选择完整项目目录");f.read().await;

    let selected=f.call("assistant/send",json!({"message":format!("看 {directory}")}),"rc76-select",false).await.unwrap();
    let running=selected["snapshot"]["operations"].as_array().unwrap().iter()
        .find(|op|op["role"]=="Coordinator" && op["phase"]=="Running").unwrap();
    let scope=Fixture::mapping(running);
    {
        let state=f.io.0.lock().unwrap();
        let start=&state.calls.iter().rev().find(|(_,method,_)|method=="turn/start").unwrap().2;
        let text=start["input"][0]["text"].as_str().unwrap();
        let handoffs:Value=serde_json::from_str(text.strip_prefix("User handoffs: ").unwrap().split('\n').next().unwrap()).unwrap();
        assert_eq!(handoffs[0]["authorizedDirectories"],json!([]));
    }
    for (id,name,args) in [
        (202,"assistant_search_projects",json!({"query":directory,"limit":10})),
        (203,"assistant_list_project_sessions",json!({"config_store_id":"home","directory":directory,"limit":10})),
        (204,"assistant_read_session",json!({"config_store_id":"home","thread_id":thread,"limit":5})),
    ] {
        f.io.tool(json!(id),&scope,&format!("rc76-read-{id}"),name,args);
        let snapshot=f.read().await;
        let answer=housekeeping_answer(&f.io,&json!(id));
        assert_eq!(answer["readOnly"],true);
        if id==202 {assert_eq!(answer["requiresSelection"],false);assert_eq!(answer["candidateCount"],1);}
        if id==203 {assert_eq!(answer["sessionCount"],1);}
        if id==204 {
            assert_eq!(answer["session"]["title"],"当前验证会话");
            assert_eq!(answer["session"]["reference"]["configStoreId"],"home");
            assert_eq!(answer["messages"][0]["text"],"Tests are running");
        }
        for field in ["tasks","jobs","projectAuthorization"] {assert_eq!(snapshot[field],json!([]));}
    }
    for (id,name,args) in [
        (205,"assistant_list_project_sessions",json!({"config_store_id":"wrong-profile","directory":directory,"limit":10})),
        (206,"assistant_read_session",json!({"config_store_id":"wrong-profile","thread_id":thread,"limit":5})),
        (207,"assistant_list_project_files",json!({"directory":directory})),
        (208,"assistant_read_project_file",json!({"directory":directory,"path":"README.md"})),
        (209,"assistant_dispatch_session",json!({"title":"Unselected work","prompt":"Run commands","directory":directory,"writes":false})),
        (210,"assistant_dispatch_session",json!({"title":"Unselected writes","prompt":"Edit README","directory":directory,"writes":true})),
    ] {
        f.io.tool(json!(id),&scope,&format!("rc76-denied-{id}"),name,args);
        let snapshot=f.read().await;
        let answer=f.io.answers().into_iter().find(|(native,_)|native==&json!(id)).unwrap().1;
        assert_eq!(answer["success"],false,"{name}: {answer}");
        assert!(!answer.to_string().contains("file content must remain private"));
        for field in ["tasks","jobs","projectAuthorization"] {assert_eq!(snapshot[field],json!([]));}
    }
    assert_eq!(calls.lock().unwrap().len(),6);
    assert_eq!(f.io.count("thread/start"),1);assert_eq!(f.io.count("turn/start"),2);
    f.stop().await;
}

#[tokio::test]
async fn project_directory_pagination_cursor_round_trips_through_dynamic_tool_bridge() {
    let mut f=Fixture::new(false).await;
    let calls=Arc::new(Mutex::new(Vec::new()));
    f.io.source_reader(Arc::new(DirectoryReader {
        calls:calls.clone(), rows:(0..38).map(|n|json!({"id":format!("session-{n}"),"configStoreId":"home",
            "runtimeId":"desktop","cwd":"D:/work","status":{"type":"idle"}})).collect(),
    }));
    let first=f.call("assistant/send",json!({"message":"Read all project sessions"}),"paged-query",false).await.unwrap();
    let scope=Fixture::mapping(&Fixture::op(&first["snapshot"],"Coordinator"));
    let mut args=json!({"config_store_id":"home","directory":"D:/work","limit":30});
    for page in 1..=2 {
        f.io.tool(json!(page),&scope,&format!("page-{page}"),"assistant_list_project_sessions",args.clone());
        let snapshot=f.read().await;
        let answers=f.io.answers();
        let answer=&answers.last().unwrap().1;
        assert_eq!(answer["success"],true);
        let result:Value=serde_json::from_str(answer["contentItems"][0]["text"].as_str().unwrap()).unwrap();
        assert_eq!(result["sessions"].as_array().unwrap().len(),if page==1 {30} else {8});
        assert_eq!(result["sessions"][0]["threadId"],if page==1 {"session-0"} else {"session-30"});
        if page==1 { assert!(result["nextCursor"].is_string());args["cursor"]=result["nextCursor"].clone(); }
        else {assert!(result["nextCursor"].is_null());assert_eq!(result["truncated"],false);}
        assert!(snapshot["tasks"].as_array().unwrap().is_empty());
        assert!(snapshot["jobs"].as_array().unwrap().is_empty());
        assert!(snapshot["projectAuthorization"].as_array().unwrap().is_empty());
    }
    assert!(matches!(&calls.lock().unwrap()[1],DirectoryRequest::ListProjectSessions {cursor:Some(_),..}));
    assert_eq!(f.io.count("thread/start"),1);assert_eq!(f.io.count("turn/start"),1);
    f.stop().await;
}

#[tokio::test]
async fn project_directory_unavailable_is_a_tool_error_without_fallback_job() {
    let mut f=Fixture::new(false).await;
    let first=f.call("assistant/send",json!({"message":"看看项目"}),"query",false).await.unwrap();
    let scope=Fixture::mapping(&Fixture::op(&first["snapshot"],"Coordinator"));
    f.io.tool(json!(1),&scope,"unavailable","assistant_search_projects",json!({"query":"work","limit":5}));
    let result=f.read().await;
    assert!(result["tasks"].as_array().unwrap().is_empty());
    assert!(f.io.answers()[0].1.to_string().contains("unavailable"));
    assert_eq!(f.io.count("turn/start"),1);
    f.stop().await;
}
