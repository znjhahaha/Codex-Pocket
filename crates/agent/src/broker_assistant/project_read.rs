//! Foreground permission observation; never starts or writes to the Actor.
use super::*;
use crate::assistant::project_directory::{self, DirectoryRequest};

#[cfg(test)]
mod directory_tests {
    use super::*;

    fn catalog(home: &Path) -> rusqlite::Connection {
        let db=rusqlite::Connection::open(home.join("state_5.sqlite")).unwrap();
        db.execute_batch("CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT);").unwrap();
        db
    }
    fn insert(db:&rusqlite::Connection,id:&str,cwd:&str,at:i64) {
        db.execute("INSERT INTO threads VALUES(?1,'cli','A saved conversation','',?2,?3,0,'')",rusqlite::params![id,cwd,at]).unwrap();
    }

    #[tokio::test]
    async fn project_directory_pagination_reads_all_sessions_without_duplicates_or_side_effects() {
        let (dir, broker) = crate::broker::tests::fixture().await;
        let db = catalog(dir.path());
        for n in 0..68 { insert(&db, &format!("session-{n:03}"), "D:/work", n); }
        insert(&db, "sibling", "D:/work-other", 100);
        let store = storage::config_store(dir.path()).unwrap();
        let mut args = json!({"config_store_id":store,"directory":"D:/work","limit":30});
        let mut ids = Vec::new();
        let mut pages = 0;
        let mut first_cursor = Value::Null;
        loop {
            let request = project_directory::decode("assistant_list_project_sessions", &args).unwrap();
            let page = broker.assistant_directory(request).await.unwrap();
            pages += 1;
            assert_eq!(page["sessionCount"], 68);
            assert_eq!(page["complete"], true);
            assert_eq!(page["readOnly"], true);
            ids.extend(page["sessions"].as_array().unwrap().iter().map(|row| row["threadId"].as_str().unwrap().to_owned()));
            if pages == 1 {
                assert!(page["nextCursor"].is_string(), "A truncated session list must be continuable");
                first_cursor = page["nextCursor"].clone();
            }
            if page["nextCursor"].is_null() { assert_eq!(page["truncated"], false); break; }
            assert!(pages < 4);
            args["cursor"] = page["nextCursor"].clone();
        }
        assert_eq!(pages, 3);
        assert_eq!(ids, (0..68).rev().map(|n|format!("session-{n:03}")).collect::<Vec<_>>());
        args["cursor"] = first_cursor;
        let request = project_directory::decode("assistant_list_project_sessions", &args).unwrap();
        let repeated = broker.assistant_directory(request.clone()).await.unwrap();
        assert_eq!(repeated["sessions"][0]["threadId"], "session-037");
        insert(&db, "new-session", "D:/work", 101);
        assert!(broker.assistant_directory(request).await.unwrap_err().to_string().contains("changed"));
        assert!(broker.state.lock().await.runtimes.is_empty());
        assert!(!dir.path().join("assistant/assistant.db").exists());
        assert_eq!(db.query_row("SELECT count(*) FROM threads", [], |r|r.get::<_,i64>(0)).unwrap(), 70);
    }

    #[tokio::test]
    async fn project_directory_pagination_observes_live_owner_on_remaining_page_only() {
        let (dir,broker)=crate::broker::tests::fixture().await;
        let db=catalog(dir.path());
        for n in 0..31 {insert(&db,&format!("session-{n:03}"),"D:/work",n);}
        let mut peer=crate::broker::tests::peer(&broker,"desktop","desktop").await;
        let store=storage::config_store(dir.path()).unwrap();
        let mut args=json!({"config_store_id":store,"directory":"D:/work","limit":30});
        for index in 0..2 {
            let read=broker.assistant_directory(project_directory::decode("assistant_list_project_sessions",&args).unwrap());
            let native=async {
                let inventory=peer.recv().await;
                assert_eq!(inventory["method"],"thread/loaded/list");
                peer.reply(&inventory,json!({"data":["session-000"],"nextCursor":null})).await;
                if index==1 {
                    let request=peer.recv().await;
                    assert_eq!(request["method"],"thread/read");
                    assert_eq!(request["params"],json!({"threadId":"session-000","includeTurns":false}));
                    peer.reply(&request,json!({"thread":{"id":"session-000","cwd":"D:/work",
                        "status":{"type":"active","activeFlags":["waitingOnUserInput"]}}})).await;
                }
            };
            let (page,())=tokio::join!(read,native);
            let page=page.unwrap();
            if index==0 {assert_eq!(page["sessions"].as_array().unwrap().len(),30);args["cursor"]=page["nextCursor"].clone();}
            else {
                assert_eq!(page["sessions"].as_array().unwrap().len(),1);
                assert_eq!(page["sessions"][0]["status"],"waiting");
                assert_eq!(page["sessions"][0]["statusSource"],"nativeOwner");
                assert!(page["nextCursor"].is_null());
            }
            peer.assert_idle().await;
        }
        assert!(broker.assistant.lock().await.is_none());
    }

    #[tokio::test]
    async fn project_directory_broker_reader_bridges_worker_to_saved_catalog() {
        let (dir,broker)=crate::broker::tests::fixture().await;
        let db=catalog(dir.path());
        insert(&db,"00000000-0000-0000-0000-000000000001","D:/work",1);
        let _=broker.assistant_permission_handle.set(tokio::runtime::Handle::current());
        let reader=BrokerPermissionReader(Arc::downgrade(&broker));
        let result=tokio::task::spawn_blocking(move||reader.directory(
            DirectoryRequest::SearchProjects {query:"work".into(),limit:5,cursor:None})).await.unwrap().unwrap();
        assert_eq!(result["projects"][0]["directory"],"D:/work");
        assert!(broker.state.lock().await.runtimes.is_empty());
        assert!(!dir.path().join("assistant/assistant.db").exists());
    }

    #[tokio::test]
    async fn project_directory_search_pages_saved_history_without_runtime_or_workspace_confusion() {
        let (dir,broker)=crate::broker::tests::fixture().await;
        let db=catalog(dir.path());
        for n in 0..105 {insert(&db,&format!("recent-{n}"),"D:/other",n+10);}
        let target="00000000-0000-0000-0000-000000000001";
        insert(&db,target,"D:/codex2",1);
        insert(&db,"private",&dir.path().join("assistant/workspace").to_string_lossy(),1000);
        let result=broker.assistant_directory(DirectoryRequest::SearchProjects {query:"帮我看看codex2项目".into(),limit:10,cursor:None}).await.unwrap();
        assert_eq!(result["candidateCount"],1);assert_eq!(result["complete"],true);
        assert_eq!(result["projects"][0]["directory"],"D:/codex2");
        assert_eq!(result["projects"][0]["sessions"][0]["threadId"],target);
        assert_eq!(result["projects"][0]["sessions"][0]["status"],"unloaded");
        let typo=broker.assistant_directory(DirectoryRequest::SearchProjects {query:"查看code2项目".into(),limit:10,cursor:None}).await.unwrap();
        assert_eq!(typo["requiresSelection"],true);assert_eq!(typo["projects"][0]["matchKind"],"approximate");
        let hidden=broker.assistant_directory(DirectoryRequest::SearchProjects {query:"workspace".into(),limit:10,cursor:None}).await.unwrap();
        assert_eq!(hidden["candidateCount"],0);
        assert!(broker.state.lock().await.runtimes.is_empty());
        assert!(!dir.path().join("assistant/assistant.db").exists());
        assert_eq!(db.query_row("SELECT count(*) FROM threads",[],|r|r.get::<_,i64>(0)).unwrap(),107);
    }

    #[tokio::test]
    async fn project_directory_session_read_uses_saved_history_without_creating_actor() {
        let (dir,broker)=crate::broker::tests::fixture().await;
        let db=catalog(dir.path());
        let thread="00000000-0000-0000-0000-000000000001";
        insert(&db,thread,"D:/work",1);
        let history=rusqlite::Connection::open(dir.path().join("thread_history_1.sqlite")).unwrap();
        history.execute_batch("CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,error_json TEXT,started_at INTEGER,completed_at INTEGER,duration_ms INTEGER); CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT);").unwrap();
        history.execute("INSERT INTO thread_turns VALUES(?1,'turn',1,'failed',?2,1,2,1000)",rusqlite::params![thread,json!({"message":"Build failed"}).to_string()]).unwrap();
        history.execute("INSERT INTO thread_items VALUES(?1,'turn','reply',2,?2)",rusqlite::params![thread,json!({"id":"reply","type":"agentMessage","text":"Saved result"}).to_string()]).unwrap();
        let store=storage::config_store(dir.path()).unwrap();
        let result=broker.assistant_directory(DirectoryRequest::ReadSession {config_store_id:store,thread_id:thread.into(),limit:10}).await.unwrap();
        assert_eq!(result["readSource"],"persistedHistory");
        assert_eq!(result["messages"][0]["text"],"Saved result");
        assert_eq!(result["recentTurns"][0]["status"],"failed");
        assert_eq!(result["recentTurns"][0]["error"],"Build failed");
        assert_eq!(result["session"]["status"],"unloaded");
        assert_eq!(result["session"]["reference"]["uri"],format!("codex://threads/{thread}"));
        assert!(broker.state.lock().await.runtimes.is_empty());
        assert!(!dir.path().join("assistant/assistant.db").exists());
    }

    #[tokio::test]
    async fn project_directory_rc76_saved_history_keeps_same_thread_id_in_its_exact_profile() {
        let dir=tempfile::tempdir().unwrap();
        let homes=[dir.path().join("one"),dir.path().join("two")];
        let thread="00000000-0000-0000-0000-000000000001";
        for (n,home) in homes.iter().enumerate() {
            std::fs::create_dir(home).unwrap();
            let db=catalog(home);insert(&db,thread,"D:/codex2",1);
            db.execute("UPDATE threads SET title=?1 WHERE id=?2",rusqlite::params![format!("Profile {n} title"),thread]).unwrap();
            let history=rusqlite::Connection::open(home.join("thread_history_1.sqlite")).unwrap();
            history.execute_batch("CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,error_json TEXT,started_at INTEGER,completed_at INTEGER,duration_ms INTEGER); CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT);").unwrap();
            history.execute("INSERT INTO thread_turns VALUES(?1,'turn',1,'completed',NULL,1,2,1000)",[thread]).unwrap();
            history.execute("INSERT INTO thread_items VALUES(?1,'turn','reply',2,?2)",rusqlite::params![thread,
                json!({"id":"reply","type":"agentMessage","text":format!("Profile {n} result")}).to_string()]).unwrap();
        }
        let mut config=Config::create("wss://example.org/pocket".into()).unwrap();
        config.codex_homes=homes.to_vec();config.runtime_directories=vec![];
        let (broker,_events)=Broker::open(config,dir.path().into()).unwrap();
        let found=broker.assistant_directory(DirectoryRequest::SearchProjects {query:"D:/codex2".into(),limit:10,cursor:None}).await.unwrap();
        assert_eq!(found["candidateCount"],2);assert_eq!(found["requiresSelection"],true);
        assert_eq!(found["complete"],true);
        for (n,home) in homes.iter().enumerate() {
            let store=storage::config_store(home).unwrap();
            let listed=broker.assistant_directory(DirectoryRequest::ListProjectSessions {
                config_store_id:store.clone(),directory:"D:/codex2".into(),limit:10,cursor:None}).await.unwrap();
            assert_eq!(listed["sessionCount"],1);
            assert_eq!(listed["sessions"][0]["title"],format!("Profile {n} title"));
            let result=broker.assistant_directory(DirectoryRequest::ReadSession {
                config_store_id:store.clone(),thread_id:thread.into(),limit:10}).await.unwrap();
            assert_eq!(result["messages"][0]["text"],format!("Profile {n} result"));
            assert_eq!(result["session"]["configStoreId"],store);
            assert_eq!(result["session"]["reference"]["configStoreId"],store);
            assert_eq!(result["session"]["reference"]["uri"],format!("codex://threads/{thread}"));
            assert_eq!(result["session"]["directory"],"D:/codex2");
            assert_eq!(result["readSource"],"persistedHistory");
        }
        assert!(broker.assistant_directory(DirectoryRequest::ReadSession {
            config_store_id:"unknown-profile".into(),thread_id:thread.into(),limit:10}).await.is_err());
        assert!(broker.assistant_directory(DirectoryRequest::ReadSession {
            config_store_id:storage::config_store(&homes[0]).unwrap(),
            thread_id:"00000000-0000-0000-0000-000000000002".into(),limit:10}).await.is_err());
        assert!(broker.state.lock().await.runtimes.is_empty());
        assert!(broker.assistant.lock().await.is_none());
        assert!(!dir.path().join("assistant/assistant.db").exists());
    }

    #[tokio::test]
    async fn project_directory_status_reads_live_owner_without_resuming() {
        let (_dir,broker)=crate::broker::tests::fixture().await;
        let mut peer=crate::broker::tests::peer(&broker,"desktop","desktop").await;
        let store={let mut state=broker.state.lock().await;let runtime=state.runtimes.get_mut("desktop").unwrap();
            runtime.loaded.insert("t".into());runtime.inventory_ready=true;runtime.store.clone()};
        let row=json!({"id":"t","configStoreId":store,"ownerRuntimeId":"desktop","runtimeId":"desktop","cwd":"D:/work","status":{"type":"notLoaded"}});
        let read=broker.assistant_session_status(row);
        let respond=async {
            let request=peer.recv().await;assert_eq!(request["method"],"thread/read");
            assert_eq!(request["params"],json!({"threadId":"t","includeTurns":false}));
            peer.reply(&request,json!({"thread":{"id":"t","cwd":"D:/work","status":{"type":"active","activeFlags":["waitingOnApproval"]}}})).await;
        };
        let (result,())=tokio::join!(read,respond);
        assert_eq!(project_directory::session(&result).unwrap()["status"],"waiting");
        assert_eq!(result["statusSource"],"nativeOwner");
        peer.assert_idle().await;
    }
}

impl Broker {
    /// Reuse the same persisted/connected directory as the phone. No owner is
    /// acquired and no project grant is read or changed by these observations.
    pub(super) async fn assistant_directory(&self, request: DirectoryRequest) -> Result<Value> {
        request.validate()?;
        let mut cursor = Value::Null;
        let mut seen = BTreeSet::new();
        let mut rows = Vec::new();
        let mut errors = Vec::new();
        let mut complete = false;
        let mut incomplete_reason = "catalog_page_limit";
        let workspace = project_directory::path_key(&self.state_dir.join("assistant/workspace").to_string_lossy());
        for _ in 0..10 {
            let page = self.threads(&json!({"limit":100,"archived":false,"cursor":cursor})).await?;
            errors.extend(page["errors"].as_array().into_iter().flatten().cloned());
            for row in page["data"].as_array().context("Invalid project directory page")? {
                let key = row["cwd"].as_str().map(project_directory::path_key).unwrap_or_default();
                if key.is_empty() || key==workspace || key.starts_with(&format!("{workspace}/")) {continue}
                if rows.iter().any(|existing:&Value|existing["configStoreId"]==row["configStoreId"] && existing["id"]==row["id"]) {continue}
                rows.push(row.clone());
            }
            cursor = page["nextCursor"].clone();
            if cursor.is_null() {complete=errors.is_empty();incomplete_reason="catalog_source_errors";break}
            if !seen.insert(cursor.to_string()) {incomplete_reason="catalog_cursor_repeated";break}
        }
        // Catalog pages from different homes can interleave, and equal update
        // times need a stable identity tie-breaker for repeatable continuation.
        rows.sort_by(|a,b|b["updatedAt"].as_i64().cmp(&a["updatedAt"].as_i64())
            .then(a["configStoreId"].as_str().cmp(&b["configStoreId"].as_str()))
            .then(b["id"].as_str().cmp(&a["id"].as_str())));
        let mut result = match request {
            DirectoryRequest::SearchProjects { query, limit, cursor } => project_directory::search_page(&rows,&query,limit,complete,cursor.as_deref())?,
            DirectoryRequest::ListProjectSessions { config_store_id, directory, limit, cursor } => {
                let mut page=project_directory::project_sessions_page(&rows,&config_store_id,&directory,limit,complete,cursor.as_deref())?;
                let selected=page["sessions"].as_array().unwrap().iter().map(|session| {
                    rows.iter().find(|r|r["configStoreId"]==config_store_id && r["id"]==session["threadId"]).unwrap().clone()
                }).collect::<Vec<_>>();
                let observations=futures_util::future::join_all(selected.into_iter().map(|row|async move {
                    project_directory::session(&self.assistant_session_status(row).await)
                })).await;
                page["sessions"]=json!(observations.into_iter().collect::<Result<Vec<_>>>()?);
                page
            }
            DirectoryRequest::ReadSession { config_store_id, thread_id, limit } => {
                let row=rows.iter().find(|row|row["configStoreId"]==config_store_id && row["id"]==thread_id)
                    .context("Session not present in the observed catalog; search its project again")?.clone();
                let row=self.assistant_session_status(row).await;
                let history=if let Some(page)=self.native_history_page(&config_store_id,&thread_id,None,limit).await? {page} else {
                    let home=self.history_homes().await.remove(&config_store_id).context("Unknown session profile")?;
                    let thread=thread_id.clone();
                    let mut page=tokio::task::spawn_blocking(move||crate::history_catalog::read(&home,&thread,None,limit)).await??;
                    page["readSource"]=json!("persistedHistory");page
                };
                anyhow::ensure!(history["thread"]["id"]==thread_id,"History session identity changed");
                let recent_turns=history["data"].as_array().into_iter().flatten().take(limit).map(|turn| {
                    let error=turn["error"]["message"].as_str().or_else(||turn["error"].as_str());
                    json!({"turnId":turn["id"],"status":turn["status"],
                        "error":error.map(|text|text.chars().take(1000).collect::<String>())})
                }).collect::<Vec<_>>();
                let mut entries=Vec::new();
                for turn in history["data"].as_array().into_iter().flatten().take(limit) {
                    for item in turn["items"].as_array().into_iter().flatten() {
                        let kind=item["type"].as_str().unwrap_or("");
                        if !matches!(kind,"agentMessage"|"userMessage") {continue}
                        let text=if kind=="agentMessage" {item["text"].as_str().unwrap_or("").to_owned()} else {
                            item["content"].as_array().into_iter().flatten().filter_map(|v|v["text"].as_str()).collect::<Vec<_>>().join("\n")
                        };
                        if text.is_empty() {continue}
                        entries.push(json!({"role":kind,"text":text.chars().take(2000).collect::<String>(),"truncated":text.chars().count()>2000}));
                        if entries.len()>=60 {break}
                    }
                    if entries.len()>=60 {break}
                }
                json!({"session":project_directory::session(&row)?,"messages":entries,"recentTurns":recent_turns,"readOnly":true,
                    "readSource":history["readSource"],"truncated":history["nextCursor"].is_string() || entries.len()>=60})
            }
        };
        result["observedAtMs"]=json!(chrono::Utc::now().timestamp_millis());
        result["catalogErrors"]=json!(errors);
        if !complete {result["catalogIncompleteReason"]=json!(incomplete_reason);}
        Ok(result)
    }

    async fn assistant_session_status(&self, mut row: Value) -> Value {
        let Some(runtime)=row["ownerRuntimeId"].as_str().map(str::to_owned) else {
            row["statusSource"]=json!("catalog");return row
        };
        let Some(thread)=row["id"].as_str().map(str::to_owned) else {return row};
        let store=row["configStoreId"].as_str().unwrap_or("").to_owned();
        let candidate={let state=self.state.lock().await;
            state.runtimes.get(&runtime).filter(|r|r.store==store && r.rpc.online() && r.loaded.contains(&thread))
                .map(|r|(r.connection_id.clone(),r.rpc.clone()))};
        let observed=async {
            let (generation,rpc)=candidate.context("Session owner unavailable")?;
            let metadata=rpc.call("thread/read",json!({"threadId":thread,"includeTurns":false})).await?;
            anyhow::ensure!(metadata["thread"]["id"]==thread,"Session identity changed");
            if let Some(cwd)=metadata["thread"]["cwd"].as_str() {
                anyhow::ensure!(project_directory::path_key(cwd)==project_directory::path_key(row["cwd"].as_str().unwrap_or("")),"Session project changed");
            }
            self.check_generation(&runtime,&generation).await?;
            let state=self.state.lock().await;
            let owner=self.directory(&state)?.resolve_write(&ThreadKey {computer_id:self.config.computer_id.clone(),config_store_id:store,native_thread_id:thread})
                .map_err(|e|anyhow::anyhow!("Session owner unavailable: {e:?}"))?;
            anyhow::ensure!(owner.runtime_id==runtime,"Session owner changed");
            Ok::<_,anyhow::Error>(metadata["thread"]["status"].clone())
        };
        match tokio::time::timeout(Duration::from_secs(2),observed).await {
            Ok(Ok(status))=>{row["status"]=status;row["statusSource"]=json!("nativeOwner");}
            _=>{row["status"]=Value::Null;row["statusSource"]=json!("unavailable");}
        }
        row
    }
}

impl Broker {
    pub(in crate::broker) async fn assistant_project_read(
        &self,
        device: &str,
        p: &Value,
    ) -> Result<Value> {
        let fields = [
            "runtimeId",
            "sourceRuntimeId",
            "sourceConfigStoreId",
            "threadId",
        ];
        if p.as_object().is_none_or(|o| o.len() != fields.len())
            || fields[..3].iter().any(|f| !valid_scope_id(&p[*f]))
            || !p["threadId"]
                .as_str()
                .is_some_and(|t| t.len() <= 256 && crate::settings::valid_thread(t))
        {
            return Err(classify(
                anyhow::anyhow!("Invalid assistant project selector"),
                Code::InvalidParams,
            ));
        }
        let runtime = field(p, "runtimeId")?;
        let source = field(p, "sourceRuntimeId")?;
        let store = field(p, "sourceConfigStoreId")?;
        let thread = field(p, "threadId")?;
        let actor = self
            .assistant
            .try_lock()
            .ok()
            .and_then(|a| a.clone())
            .filter(|a| a.is_alive() && a.snapshot()["runtimeId"] == runtime)
            .context("Selected assistant unavailable")?;
        let profile_path = self.state_dir.join("assistant/profile.json");
        let profile: Profile =
            serde_json::from_slice(&storage::read_physical(&profile_path, 16384)?)?;
        anyhow::ensure!(profile.schema == 1, "Invalid assistant profile");
        self.reject_coordinator_access(source, Some(thread)).await?;
        let (connection, process) = {
            let state = self.state.lock().await;
            let current = state
                .runtimes
                .get(source)
                .filter(|r| r.rpc.online())
                .context("Project source runtime offline")?;
            anyhow::ensure!(
                current.store == store,
                "Selected project config store changed"
            );
            self.require_assistant_project_owner(&state, source, thread, store)?;
            (
                current.connection_id.clone(),
                current
                    .native_process
                    .clone()
                    .context("Source native process identity unavailable")?,
            )
        };
        let proof = tokio::time::timeout(Duration::from_secs(10), async {
            let (workspace, _, generation, _) = self.workspace_proof(source, thread).await?;
            anyhow::ensure!(
                generation == connection,
                "Project source connection changed"
            );
            let cwd = workspace
                .roots()
                .first()
                .context("Native project cwd unavailable")?;
            self.read_assistant_project_permissions(source, thread, cwd)
                .await
        })
        .await
        .context("Project permission read timed out")??;
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        anyhow::ensure!(
            self.assistant.try_lock().ok().is_some_and(|a| a
                .as_ref()
                .is_some_and(|current| current.is_alive() && current.same_worker(&actor))),
            "Assistant changed during project read"
        );
        let current_profile: Profile =
            serde_json::from_slice(&storage::read_physical(&profile_path, 16384)?)?;
        anyhow::ensure!(
            profile == current_profile,
            "Assistant profile changed during project read"
        );
        let state = self.state.lock().await;
        let current = state
            .runtimes
            .get(source)
            .filter(|r| {
                r.rpc.online()
                    && r.connection_id == connection
                    && r.store == store
                    && r.native_process.as_ref() == Some(&process)
            })
            .context("Source changed during project read")?;
        self.require_assistant_project_owner(&state, source, thread, store)?;
        anyhow::ensure!(
            proof.generation == format!("{connection}:{}:{}", process.pid, process.created_at)
                && proof.settings
                    == crate::settings::canonical(&current.settings.read(thread)["settings"]),
            "Source permission changed during project read"
        );
        // This is an observation, not a DirectoryGrant. Send/schedule still
        // prove native authority again before creating or dispatching work.
        Ok(
            json!({"sourceRuntimeId":source,"sourceConfigStoreId":store,"threadId":thread,
            "verified":true,"writable":crate::assistant_product::project_writable(&proof.settings),
            "sourceGeneration":proof.generation,"permissionRevision":proof.revision}),
        )
    }
}
