use super::*;

/// Helpers that search what was said in persisted conversations say so with this.
pub(super) const SEARCH: &str = "threads.search.v1";

/// A search under way. However it ends, it leaves the place it took for its device.
struct Searching<'a>{broker:&'a Broker,device:&'a str,stop:Arc<std::sync::atomic::AtomicBool>}
impl Drop for Searching<'_> {
    fn drop(&mut self) {
        let mut searches=self.broker.searches.lock().unwrap_or_else(|e|e.into_inner());
        if searches.get(self.device).is_some_and(|current|Arc::ptr_eq(current,&self.stop)){searches.remove(self.device);}
    }
}

impl Broker {
    pub(super) async fn history_homes(&self) -> BTreeMap<String,PathBuf> {
        let mut homes=self.config.codex_homes.clone();
        // An agent's home holds no Codex history: it is never read as a profile.
        homes.extend(self.state.lock().await.runtimes.values().filter(|r|r.role.agent().is_none()).map(|r|r.config_home.clone()));
        homes.into_iter().filter_map(|home|storage::config_store(&home).ok().map(|id|(id,home))).collect()
    }
    pub(super) async fn persisted_history(&self, device:&str, p:&Value)->Result<Value> {
        let store=field(p,"configStoreId")?;let thread=field(p,"threadId")?;
        if !crate::settings::valid_thread(thread) {return Err(classify(anyhow::anyhow!("Invalid thread identity"),Code::InvalidParams))}
        if p["computerId"].as_str().is_some_and(|id|id!=self.config.computer_id){bail!("History computer mismatch")}
        let homes=self.history_homes().await;
        let home=homes.get(store).context("Unknown history profile")?.clone();
        if self.coordinator_visibility()?.internal(store,Some(thread)){return Err(classify(anyhow::anyhow!("Private assistant thread"),Code::NotFound))}
        let cursor=p["cursor"].as_str().map(str::to_owned);let thread=thread.to_owned();
        let limit=p["limit"].as_u64().unwrap_or(20).clamp(1,100)as usize;
        // A phone polling an open conversation sends the version it last read. The rollout
        // grows with every persisted event, so an unchanged one means an unchanged page.
        // The version is taken before reading: a write during the read shows up next poll.
        let version={let home=home.clone();let thread=thread.clone();
            tokio::task::spawn_blocking(move||crate::history_catalog::rollout_version(&home,&thread).ok()).await?};
        let first_page=cursor.is_none();
        if first_page && let (Some(known),Some(current))=(p["ifVersion"].as_str(),&version) && known==current {
            if !self.device_exists(device).await{return Err(classify(anyhow::anyhow!("Device revoked"),Code::Revoked))}
            return Ok(json!({"notModified":true,"version":current}));
        }
        let native_page=self.native_history_page(store,&thread,cursor.as_deref(),limit).await?;
        let media=self.media.clone();let runtime=format!("history:{store}");let store=store.to_owned();
        let mut roots=image_roots(&self.state_dir);roots.push(home.join("generated_images"));
        let result=tokio::task::spawn_blocking(move|| -> Result<Value> {
            // history_catalog::read already marks internal context; a second pass
            // would reread and reparse the whole rollout.
            let mut result=match native_page {
                Some(mut page)=>{crate::history_catalog::mark_internal_context(&home,&thread,&mut page);page},
                None=>crate::history_catalog::read(&home,&thread,cursor.as_deref(),limit)?,
            };
            let mut native=result["thread"].clone();native["turns"]=result["data"].clone();
            if let Some(cwd)=native["cwd"].as_str(){roots.push(PathBuf::from(cwd));}
            let roots=roots.into_iter().filter_map(|r|crate::workspace::native_image_root(&r).ok()).take(32).collect();
            let proof=crate::media::NativeHistory::from_native_thread(&native,&runtime,"persisted").ok()
                .map(|p|p.with_image_roots(roots).with_viewed_output_profile(&home, &store));
            let mut raw=json!({"thread":native});history_questions::sanitize_history(&mut raw);
            let mut projected=match proof {Some(proof)=>media.project_with_history(&raw,&runtime,"persisted",&thread,&proof),None=>media.project(&raw,&runtime,"persisted",&thread)};
            media_connection_refs(&mut projected,&runtime,"persisted",0);
            result["data"]=projected["thread"]["turns"].take();
            result["thread"]=projected["thread"].take();
            if let Some(meta)=result["thread"].as_object_mut(){meta.remove("path");meta.remove("firstUserMessage");}
            Ok(result)
        }).await?
            .map_err(|e|classify(e,Code::NativeHistoryUnavailable))?;
        if !self.device_exists(device).await{return Err(classify(anyhow::anyhow!("Device revoked"),Code::Revoked))}
        let mut result=result;
        if first_page && let Some(version)=version {result["version"]=json!(version);}
        Ok(result)
    }
    /// What was said in every persisted conversation, newest conversation first. It reads only what the helper's own
    /// reader can, on a blocking thread and for a bounded time; nothing here loads or resumes a conversation.
    pub(super) async fn threads_search(&self, device:&str, p:&Value, agents:bool)->Result<Value> {
        use crate::history_catalog::search;
        let known=p.as_object().is_some_and(|o|o.keys().all(|k|matches!(k.as_str(),"query"|"limit"|"cursor"|"archived")));
        let cursor=p["cursor"].is_null()||p["cursor"].as_object().is_some_and(|c|c.values().all(|v|v.is_string()||*v==false));
        if !known||!cursor||search::needle(p).is_none()||!(p["limit"].is_null()||p["limit"].is_u64())||!(p["archived"].is_null()||p["archived"].is_boolean()) {
            return Err(classify(anyhow::anyhow!("Invalid conversation search"),Code::InvalidParams))
        }
        let stop=Arc::new(std::sync::atomic::AtomicBool::new(false));
        if let Some(older)=self.searches.lock().unwrap_or_else(|e|e.into_inner()).insert(device.to_owned(),stop.clone()) {
            older.store(true,std::sync::atomic::Ordering::Relaxed);
        }
        let searching=Searching{broker:self,device,stop:stop.clone()};
        let deadline=std::time::Instant::now()+search::BUDGET;
        // Codex's profiles, then the homes of the other agents: theirs are read from their adapters' own journals,
        // and only for a connection that is told of other agents at all.
        let mut homes:Vec<(String,PathBuf,Option<String>)>=self.history_homes().await.into_iter()
            .filter(|(_,home)|home.join("state_5.sqlite").is_file()).map(|(store,home)|(store,home,None)).collect();
        if agents {homes.extend(self.agent_homes().into_iter().map(|(agent,_,home,store)|(store,home,Some(agent))));}
        let owners:BTreeMap<String,String>=homes.iter().filter_map(|(store,_,agent)|Some((store.clone(),agent.clone()?))).collect();
        let mut found=Vec::new();let mut cursors=serde_json::Map::new();let mut errors=Vec::new();
        let (mut truncated,mut more)=(false,false);
        for(store,home,agent)in homes{
            let previous=p["cursor"][&store].clone();
            if previous==false{cursors.insert(store,Value::Bool(false));continue}
            let mut query=json!({"query":p["query"],"limit":p["limit"],"archived":p["archived"]});
            if previous.is_string(){query["cursor"]=previous;}
            let token=stop.clone();
            let result=tokio::task::spawn_blocking(move||{
                let bounds=search::Bounds{deadline,thread_bytes:search::THREAD_BYTES,stop:&token};
                if agent.is_some(){search::search_agent(&home,&query,&bounds)}else{search::search(&home,&query,&bounds)}
            }).await?;
            let result=match result{
                Ok(r)=>r,
                Err(e)if crate::error::classification(&e)==Some(Code::InvalidParams)=>return Err(e),
                Err(_)=>{errors.push(json!({"configStoreId":store,"code":"native_history_unavailable"}));continue}
            };
            truncated|=result["truncated"]==true;
            more|=result["nextCursor"].is_string();
            cursors.insert(store.clone(),if result["nextCursor"].is_string(){result["nextCursor"].clone()}else{Value::Bool(false)});
            found.push((store,result));
        }
        let superseded=stop.load(std::sync::atomic::Ordering::Relaxed);
        drop(searching);
        if !self.device_exists(device).await{return Err(classify(anyhow::anyhow!("Device revoked"),Code::Revoked))}
        let mut data=Vec::new();
        {
            let s=self.state.lock().await;let directory=self.directory(&s)?;let visibility=self.coordinator_visibility()?;
            for(store,result)in &found{
                for thread in result["data"].as_array().into_iter().flatten(){
                    let Some(id)=thread["id"].as_str()else{continue};
                    if visibility.internal(store,Some(id)){continue}
                    let owner=directory.resolve_write(&ThreadKey{computer_id:self.config.computer_id.clone(),config_store_id:store.clone(),native_thread_id:id.into()});
                    let mut row=thread.clone();
                    row["configStoreId"]=json!(store);
                    // Another agent's conversation lives in that agent's one runtime, loaded or not; with the agent stopped it has none.
                    let home=owners.get(store).and_then(|agent|s.runtimes.iter().find(|(_,r)|r.rpc.online()&&r.role.agent()==Some(agent.as_str())).map(|(id,_)|id.clone()));
                    row["runtimeId"]=json!(owner.as_ref().ok().map(|o|o.runtime_id.clone()).or(home).unwrap_or_else(||format!("history:{store}")));
                    row["source"]=json!(if thread["source"]=="cli"{"cli"}else{"desktop"});
                    if let Some(agent)=owners.get(store){row["agent"]=json!(agent);}
                    data.push(row);
                }
            }
        }
        data.sort_by(|a,b|b["updatedAt"].as_i64().cmp(&a["updatedAt"].as_i64()));
        let mut reply=json!({"data":data,"errors":errors,"nextCursor":if more{Value::Object(cursors)}else{Value::Null},"truncated":truncated});
        if superseded{reply["superseded"]=json!(true);}
        Ok(reply)
    }
    pub(super) async fn persisted_directory(&self,p:&Value)->Result<(Vec<Value>,serde_json::Map<String,Value>,BTreeSet<String>,Vec<Value>)> {
        let homes=self.history_homes().await;
        let mut data=Vec::new();let mut cursors=serde_json::Map::new();let mut covered=BTreeSet::new();let mut errors=Vec::new();
        for(store,home)in homes{
            if !home.join("state_5.sqlite").is_file(){continue}
            let previous=&p["cursor"][&store];
            if previous==false{covered.insert(store.clone());cursors.insert(store,Value::Bool(false));continue}
            // A native cursor cannot be reused by the disk index after reconnect.
            let mut query=p.clone();query["cursor"]=previous.clone();
            let result=tokio::task::spawn_blocking(move||crate::history_catalog::list(&home,&query)).await?;
            let result=match result{Ok(r)=>r,Err(_)=>{errors.push(json!({"configStoreId":store,"code":"native_history_unavailable"}));continue}};
            covered.insert(store.clone());
            cursors.insert(store.clone(),if result["nextCursor"].is_string(){result["nextCursor"].clone()}else{Value::Bool(false)});
            let s=self.state.lock().await;let directory=self.directory(&s)?;let visibility=self.coordinator_visibility()?;
            for thread in result["data"].as_array().into_iter().flatten(){
                let Some(id)=thread["id"].as_str()else{continue};
                if visibility.internal(&store,Some(id)){continue}
                let owner=directory.resolve_write(&ThreadKey{computer_id:self.config.computer_id.clone(),config_store_id:store.clone(),native_thread_id:id.into()});
                // The Android reader uses the history route for an unowned thread. An unrelated online runtime in the same profile cannot claim it.
                let runtime=owner.as_ref().ok().map(|o|o.runtime_id.clone());
                // A desktop follower holds the thread's live status; the disk index only knows it is not loaded here.
                let live=runtime.as_ref().and_then(|id|s.runtimes.get(id)).and_then(|r|r.rpc.desktop_status());
                let mut row=thread.clone();
                if let Some(status)=live { row["status"]=status; }
                row["runtimeId"]=json!(runtime.unwrap_or_else(||format!("history:{store}")));
                row["configStoreId"]=json!(store);row["nativeSource"]=thread["source"].clone();
                row["source"]=json!(if thread["source"]=="cli"{"cli"}else{"desktop"});
                row["readable"]=json!(true);row["controllable"]=json!(owner.is_ok());
                row["controlReason"]=json!(if owner.is_ok(){"connected"}else{"history_only"});
                row["ownerRuntimeId"]=json!(owner.as_ref().ok().map(|o|&o.runtime_id));
                row["conflict"]=json!(matches!(owner,Err(ResolveError::AmbiguousOwners|ResolveError::UncertainOwner)));
                row["ownershipReason"]=json!(session_access::ownership_reason(&owner));
                row.as_object_mut().unwrap().remove("firstUserMessage");
                row.as_object_mut().unwrap().remove("path");
                row.as_object_mut().unwrap().remove("turns");
                data.push(row);
            }
        }
        Ok((data,cursors,covered,errors))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use rusqlite::{Connection,params};
    use std::io::Write;
    #[tokio::test]
    async fn nested_view_images_replay_the_exec_result_in_return_order() {
        use base64::{Engine, engine::general_purpose::STANDARD};
        let (dir, b) = super::super::tests::fixture().await;
        let sessions = dir.path().join("sessions");
        std::fs::create_dir(&sessions).unwrap();
        let path = sessions.join("fixture.jsonl");
        let mut output = vec![json!({"type":"input_text","text":"Script completed"})];
        let pictures: Vec<_> = [178765,134722,35969].into_iter().enumerate().map(|(i, size)| {
            let mut bytes = vec![i as u8; size];
            bytes[..3].copy_from_slice(&[0xff,0xd8,0xff]);
            output.push(json!({"type":"input_image","image_url":format!("data:image/jpeg;base64,{}",STANDARD.encode(&bytes))}));
            bytes
        }).collect();
        let mut records = vec![
            json!({"type":"session_meta","payload":{"id":"t"}}),
            json!({"type":"response_item","payload":{"type":"custom_tool_call","name":"exec","call_id":"call-views"}}),
        ];
        let mut views = Vec::new();
        for i in (1..=3).rev() {
            let source = dir.path().join(format!("review-{i}.jpg"));
            if i == 2 { std::fs::write(&source, &pictures[i-1]).unwrap(); }
            let id = format!("exec-{i}");
            views.push(json!({"type":"imageView","id":id,"path":source}));
            records.push(json!({"type":"event_msg","payload":{"type":"item_completed","thread_id":"t","turn_id":"u",
                "item":{"type":"ImageView","id":id,"path":url::Url::from_file_path(&source).unwrap().as_str()}}}));
        }
        records.push(json!({"type":"token_usage_record","payload":{"thread_id":"t","turn_id":"u"}}));
        records.push(json!({"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"call-views",
            "internal_chat_message_metadata_passthrough":{"turn_id":"u"},"output":output}}));
        std::fs::write(
            &path,
            records
                .iter()
                .map(Value::to_string)
                .collect::<Vec<_>>()
                .join("\n")
                + "\n",
        )
        .unwrap();
        let mut native = super::super::tests::peer(&b, "reader", "cli").await;
        let request =
            json!({"threadId":"t","configStoreId":storage::config_store(dir.path()).unwrap()});
        let serve = async {
            let q = native.recv().await;
            native
                .reply(
                    &q,
                    json!({"thread":{"id":"t","path":path,"cwd":dir.path()}}),
                )
                .await;
            let q = native.recv().await;
            native
                .reply(&q, json!({"data":[{"id":"u","items":views}]}))
                .await;
        };
        let (result, ()) = tokio::join!(b.request("phone", "threads/history/read", request), serve);
        let page = result.unwrap();
        let items = page["data"][0]["items"].as_array().unwrap();
        assert_eq!(items.len(), 1, "one gallery for the enclosing call");
        let item = &items[0];
        assert_eq!(item["id"], "call-views");
        assert_eq!(item["pocketViewedImageGallery"], true);
        let blocks = item["toolOutputBlocks"].as_array().unwrap();
        assert_eq!(blocks.len(), 4);
        assert_eq!(blocks[0]["text"], "Script completed");
        assert!(!page.to_string().contains("data:image"));
        let mut ids = BTreeSet::new();
        for (image, expected) in blocks[1..].iter().zip(&pictures) {
            assert!(ids.insert(image["mediaId"].as_str().unwrap()));
            assert_eq!(image["status"], "ready");
            assert_eq!(image["byteLength"], expected.len());
            let mut read = json!({"runtimeId":image["runtimeId"],"threadId":"t","turnId":"u","itemId":item["id"],"mediaId":image["mediaId"],"maxBytes":65536});
            let mut actual = Vec::new();
            while actual.len() < expected.len() {
                read["offset"] = json!(actual.len());
                let chunk = b
                    .request("phone", "thread/media/read", read.clone())
                    .await
                    .unwrap();
                assert_eq!(chunk["offset"], actual.len());
                assert_eq!(chunk["size"], expected.len());
                assert_eq!(chunk["mimeType"], "image/jpeg");
                actual.extend(STANDARD.decode(chunk["data"].as_str().unwrap()).unwrap());
                assert_eq!(chunk["eof"], actual.len() == expected.len());
            }
            assert!(actual == *expected);
            read["itemId"] = json!("exec-1");
            assert!(b.request("phone", "thread/media/read", read).await.is_err());
        }
        // Similar neighboring reads must never borrow an output from a different call/turn.
        let scope = storage::config_store(dir.path()).unwrap();
        let mut raw = json!({"thread":{"id":"t","path":path,"turns":[{"id":"u","items":views}]}});
        for mismatch in ["call", "turn", "path", "interleaved"] {
            let mut changed = records.clone();
            match mismatch {
                "call" => changed[6]["payload"]["call_id"] = json!("other"),
                "turn" => {
                    changed[6]["payload"]["internal_chat_message_metadata_passthrough"]["turn_id"] =
                        json!("other")
                }
                "path" => changed[2]["payload"]["item"]["path"] = json!("file:///different.jpg"),
                _ => changed.insert(
                    5,
                    json!({"type":"response_item","payload":{"type":"message"}}),
                ),
            }
            std::fs::write(
                &path,
                changed
                    .iter()
                    .map(Value::to_string)
                    .collect::<Vec<_>>()
                    .join("\n")
                    + "\n",
            )
            .unwrap();
            let proof =
                crate::media::NativeHistory::from_native_thread(&raw["thread"], "reader", "one")
                    .unwrap()
                    .with_viewed_output_profile(dir.path(), &scope);
            let projected = b
                .media
                .project_with_history(&raw, "reader", "one", "t", &proof);
            assert!(
                projected["thread"]["turns"][0]["items"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .all(|i| i["type"] == "imageView" && i["toolOutputBlocks"][0]["status"] != "ready"),
                "{mismatch}"
            );
        }
        let untrusted = dir.path().join("outside-sessions.jsonl");
        std::fs::write(
            &untrusted,
            records
                .iter()
                .map(Value::to_string)
                .collect::<Vec<_>>()
                .join("\n")
                + "\n",
        )
        .unwrap();
        raw["thread"]["path"] = json!(untrusted);
        let proof = crate::media::NativeHistory::from_native_thread(&raw["thread"], "reader", "one")
            .unwrap()
            .with_viewed_output_profile(dir.path(), &scope);
        let projected = b
            .media
            .project_with_history(&raw, "reader", "one", "t", &proof);
        assert_eq!(
            projected["thread"]["turns"][0]["items"][0]["type"],
            "imageView"
        );
    }
    #[tokio::test]
    async fn native_history_reads_unowned_reverted_thread_without_resuming() {
        let (dir,b)=super::super::tests::fixture().await;
        let store=storage::config_store(dir.path()).unwrap();
        let mut peer=super::super::tests::peer(&b,"reader","cli").await;
        let p=json!({"configStoreId":store,"threadId":"saved","limit":2});
        let serving=async {
            let r=peer.recv().await; assert_eq!(r["method"],"thread/read");
            assert_eq!(r["params"]["includeTurns"],false);
            peer.reply(&r,json!({"thread":{"id":"saved","cwd":"","status":{"type":"notLoaded"}}})).await;
            let r=peer.recv().await; assert_eq!(r["method"],"thread/turns/list");
            peer.reply(&r,json!({"data":[{"id":"turn","status":"completed","items":[]}],"nextCursor":"native-next"})).await;
        };
        let (reply,served)=tokio::join!(b.persisted_history("phone",&p),tokio::time::timeout(Duration::from_secs(2),serving));
        assert!(served.is_ok(),"Read must use native history even when there is no loaded owner or rollout file");
        let reply=reply.unwrap();assert_eq!(reply["data"][0]["id"],"turn");assert!(reply["nextCursor"].is_string());
        assert!(b.state.lock().await.runtimes["reader"].loaded.is_empty());
        let mut wrong=p.clone();wrong["threadId"]=json!("other");wrong["cursor"]=reply["nextCursor"].clone();
        assert!(b.persisted_history("phone",&wrong).await.is_err());peer.assert_idle().await;
        let mut next=p.clone();next["cursor"]=reply["nextCursor"].clone();
        let serving=async {
            let r=peer.recv().await;assert_eq!(r["method"],"thread/read");
            peer.reply(&r,json!({"thread":{"id":"saved","status":{"type":"notLoaded"}}})).await;
            let r=peer.recv().await;assert_eq!(r["params"]["cursor"],"native-next");
            peer.reply(&r,json!({"data":[{"id":"older","items":[]}],"nextCursor":null})).await;
        };
        let (reply,())=tokio::join!(b.persisted_history("phone",&next),serving);
        assert_eq!(reply.unwrap()["data"][0]["id"],"older");
        b.state.lock().await.runtimes.get_mut("reader").unwrap().connection_id="restarted".into();
        assert!(b.persisted_history("phone",&next).await.is_err());peer.assert_idle().await;
    }
    #[tokio::test]
    async fn directory_history_and_images_work_without_runtime_and_reject_foreign_profile() {
        let (dir,b)=super::super::tests::fixture().await;
        let store=storage::config_store(dir.path()).unwrap();
        let index=Connection::open(dir.path().join("state_5.sqlite")).unwrap();
        index.execute_batch("CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT,history_mode TEXT); INSERT INTO threads VALUES('disk-thread','cli','Saved','preview','',1,0,'','paginated');").unwrap();
        let history=Connection::open(dir.path().join("thread_history_1.sqlite")).unwrap();
        history.execute_batch("CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,error_json TEXT,started_at INTEGER,completed_at INTEGER,duration_ms INTEGER); CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT); INSERT INTO thread_turns VALUES('disk-thread','turn',1,'completed',NULL,1,2,1000);").unwrap();
        use base64::Engine;
        let encoded=base64::engine::general_purpose::STANDARD.encode(b"\x89PNG\r\n\x1a\nx");
        let item=json!({"id":"image","type":"userMessage","content":[{"type":"image","url":format!("data:image/png;base64,{encoded}")} ]});
        history.execute("INSERT INTO thread_items VALUES('disk-thread','turn','image',1,?1)",params![item.to_string()]).unwrap();
        let list=b.request("phone","threads/list",json!({})).await.unwrap();
        let row=&list["data"][0];assert_eq!(row["id"],"disk-thread");assert_eq!(row["controllable"],false);assert_eq!(row["readable"],true);
        let p=json!({"configStoreId":store,"threadId":"disk-thread","computerId":b.config.computer_id});
        let reply=b.request("phone","threads/history/read",p.clone()).await.unwrap();
        let media=&reply["data"][0]["items"][0]["content"][0];assert_eq!(media["status"],"ready");
        let mut read=media.clone();read.as_object_mut().unwrap().retain(|k,_|["runtimeId","threadId","turnId","itemId","mediaId"].contains(&k.as_str()));read["itemId"]=json!("image");read["offset"]=json!(0);
        assert_eq!(b.request("phone","thread/media/read",read).await.unwrap()["status"],"ready");
        let mut foreign=p;foreign["configStoreId"]=json!("other");assert!(b.request("phone","threads/history/read",foreign).await.is_err());
        assert!(b.state.lock().await.runtimes.is_empty());
    }
    #[tokio::test]
    async fn conversation_text_is_searched_without_a_runtime() {
        let (dir,b)=super::super::tests::fixture().await;
        let store=storage::config_store(dir.path()).unwrap();
        Connection::open(dir.path().join("state_5.sqlite")).unwrap().execute_batch("CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT,history_mode TEXT); INSERT INTO threads VALUES('disk-thread','vscode','Saved','preview','D:/work',7,0,'','paginated'); INSERT INTO threads VALUES('other','cli','Other','preview','',3,0,'','paginated');").unwrap();
        let history=Connection::open(dir.path().join("thread_history_1.sqlite")).unwrap();
        history.execute_batch("CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT);").unwrap();
        for (thread,item) in [("disk-thread",json!({"id":"answer","type":"agentMessage","text":"The migration plan is ready."})),
            ("other",json!({"id":"ask","type":"userMessage","content":[{"type":"text","text":"Is the Migration Plan ready?"}]})),
            ("other",json!({"id":"run","type":"commandExecution","aggregatedOutput":"migration plan"}))] {
            history.execute("INSERT INTO thread_items VALUES(?1,'turn',?2,1,?3)",params![thread,item["id"].as_str().unwrap(),item.to_string()]).unwrap();
        }
        assert!(b.hello().await["capabilities"].as_array().unwrap().contains(&json!(SEARCH)));
        let reply=b.request("phone","threads/search",json!({"query":" Migration PLAN ","limit":1})).await.unwrap();
        assert_eq!(reply["data"].as_array().unwrap().len(),1);
        let row=&reply["data"][0];
        assert_eq!(row["id"],"disk-thread");assert_eq!(row["configStoreId"],store);assert_eq!(row["runtimeId"],format!("history:{store}"));
        assert_eq!(row["source"],"desktop");assert_eq!(row["name"],"Saved");assert_eq!(row["cwd"],"D:/work");
        assert_eq!(row["updatedAt"],7);assert_eq!(row["archived"],false);assert_eq!(row["hitCount"],1);
        let hit=&row["hits"][0];
        assert_eq!(hit["role"],"assistant");assert_eq!(hit["turnId"],"turn");assert_eq!(hit["itemId"],"answer");
        assert_eq!(hit["snippet"],"The migration plan is ready.");assert_eq!(hit["start"],4);assert_eq!(hit["end"],18);
        assert_eq!(reply["truncated"],false);
        let next=b.request("phone","threads/search",json!({"query":"migration plan","limit":1,"cursor":reply["nextCursor"]})).await.unwrap();
        assert_eq!(next["data"][0]["id"],"other");assert_eq!(next["data"][0]["source"],"cli");
        assert_eq!(next["data"][0]["hits"][0]["role"],"user");assert_eq!(next["data"][0]["hitCount"],1);
        assert!(next["nextCursor"].is_null());
        for bad in [json!({}),json!({"query":"m"}),json!({"query":"migration","limit":"3"}),json!({"query":"migration","search":"x"}),
            json!({"query":"migration","archived":"no"}),json!({"query":"migration","cursor":"x"}),
            json!({"query":"other words","cursor":reply["nextCursor"]}),json!({"query":"migration","cursor":{store.clone():"not a cursor"}})] {
            let error=b.request("phone","threads/search",bad.clone()).await.unwrap_err();
            assert_eq!(crate::error::code(&error),Code::InvalidParams,"{bad}");
        }
        assert!(b.request("stranger","threads/search",json!({"query":"migration"})).await.is_err());
        assert!(b.searches.lock().unwrap().is_empty());
        assert!(b.state.lock().await.runtimes.is_empty());
    }
    #[tokio::test]
    async fn a_newer_search_of_the_same_device_ends_the_older_one() {
        let (_dir,b)=super::super::tests::fixture().await;
        let older=Arc::new(std::sync::atomic::AtomicBool::new(false));
        b.searches.lock().unwrap().insert("phone".into(),older.clone());
        let other=Arc::new(std::sync::atomic::AtomicBool::new(false));
        b.searches.lock().unwrap().insert("tablet".into(),other.clone());
        b.request("phone","threads/search",json!({"query":"anything"})).await.unwrap();
        assert!(older.load(std::sync::atomic::Ordering::Relaxed));
        assert!(!other.load(std::sync::atomic::Ordering::Relaxed));
        assert_eq!(b.searches.lock().unwrap().len(),1);
    }
    #[tokio::test]
    async fn unrelated_online_runtime_does_not_claim_persisted_cli_history() {
        let (dir, b) = super::super::tests::fixture().await;
        let store = storage::config_store(dir.path()).unwrap();
        let db = Connection::open(dir.path().join("state_5.sqlite")).unwrap();
        db.execute_batch("CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT); INSERT INTO threads VALUES('normal-cli','cli','CLI saved','','',1,0,'');").unwrap();
        let mut desktop = super::super::tests::peer(&b, "live-desktop", "desktop").await;
        let (result, ()) = tokio::join!(
            b.request("phone", "threads/list", json!({})),
            super::super::tests::loaded(&mut desktop, &["another-thread"])
        );
        let result = result.unwrap();
        let row = &result["data"][0];
        assert_eq!(row["runtimeId"], format!("history:{store}"));
        assert_eq!(row["source"], "cli");
        assert_eq!(row["controllable"], false);
    }
    #[tokio::test]
    async fn persisted_project_history_reads_the_current_rollout_without_a_runtime() {
        let (dir,b)=super::super::tests::fixture().await;
        let thread="00000000-0000-0000-0000-000000000001";
        let rollout="00000000-0000-0000-0000-000000000002";
        let sessions=dir.path().join("sessions");std::fs::create_dir(&sessions).unwrap();
        let path=sessions.join(format!("rollout-2026-11-19T00-00-00-{thread}_{rollout}.jsonl"));
        std::fs::write(&path,json!({"type":"session_meta","payload":{"id":thread,"history_mode":"paginated"}}).to_string()+"\n").unwrap();
        let index=Connection::open(dir.path().join("state_5.sqlite")).unwrap();
        index.execute_batch("CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT,history_mode TEXT);").unwrap();
        // std canonicalization preserves the \\?\ drive prefix used by Codex on Windows.
        let workspace=tempfile::Builder::new().prefix(".pocket-viewed-image-").tempdir_in(std::env::current_dir().unwrap()).unwrap();
        let native_cwd=std::fs::canonicalize(workspace.path()).unwrap();
        index.execute("INSERT INTO threads VALUES(?1,'vscode','Project chat','preview',?2,1,0,?3,'paginated')",params![thread,native_cwd.to_str().unwrap(),path.to_str().unwrap()]).unwrap();
        let history=Connection::open(dir.path().join("thread_history_1.sqlite")).unwrap();
        history.execute_batch("CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,rollout_ordinal INTEGER,status TEXT,error_json TEXT,started_at INTEGER,completed_at INTEGER,duration_ms INTEGER); CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT);").unwrap();
        for(id,turn,status)in [(thread,"old","completed"),(rollout,"current","inProgress")] {
            history.execute("INSERT INTO thread_turns VALUES(?1,?2,1,?3,NULL,1,NULL,NULL)",params![id,turn,status]).unwrap();
            history.execute("INSERT INTO thread_items VALUES(?1,?2,'item',2,?3)",params![id,turn,json!({"id":"item","type":"agentMessage","text":turn}).to_string()]).unwrap();
        }
        let viewed = workspace.path().join("viewed.png");
        std::fs::write(&viewed,b"\x89PNG\r\n\x1a\nviewed").unwrap();
        history.execute("INSERT INTO thread_items VALUES(?1,'current','view',3,?2)",params![rollout,
            json!({"id":"view","type":"imageView","path":viewed}).to_string()]).unwrap();
        let store=storage::config_store(dir.path()).unwrap();
        let p=json!({"configStoreId":store,"threadId":thread,"computerId":b.config.computer_id,"limit":1});
        let reply=b.request("phone","threads/history/read",p.clone()).await.unwrap();
        let version=reply["version"].as_str().expect("first pages carry a version").to_owned();
        let mut conditional=p.clone();conditional["ifVersion"]=json!(version);
        let unchanged=b.request("phone","threads/history/read",conditional.clone()).await.unwrap();
        assert_eq!(unchanged,json!({"notModified":true,"version":version}));
        std::fs::OpenOptions::new().append(true).open(&path).unwrap().write_all(b"{}
").unwrap();
        let changed=b.request("phone","threads/history/read",conditional).await.unwrap();
        assert_ne!(changed["version"],json!(version));assert_eq!(changed["data"][0]["id"],"current");
        assert_eq!(reply["data"][0]["id"],"current");assert_eq!(reply["data"][0]["status"],"inProgress");
        assert_eq!(reply["data"][0]["items"][0]["text"],"current");
        assert_eq!(reply["thread"]["id"],thread);assert_eq!(reply["readOnly"],true);
        assert!(reply["thread"].get("path").is_none());assert!(b.state.lock().await.runtimes.is_empty());
        let image=&reply["data"][0]["items"][1]["toolOutputBlocks"][0];
        assert_eq!(image["status"],"ready");
        assert_eq!(image["connectionId"],"persisted");
        let params=json!({"runtimeId":image["runtimeId"],"threadId":thread,"turnId":"current","itemId":"view","mediaId":image["mediaId"],"offset":0});
        let media=b.request("phone","thread/media/read",params.clone()).await.unwrap();
        assert_eq!(media["status"],"ready");
        let mut foreign=params;foreign["threadId"]=json!("other");
        assert!(b.request("phone","thread/media/read",foreign).await.is_err());
    }
    #[cfg(windows)]
    #[tokio::test]
    #[ignore = "requires the officially launched desktop and a real Codex home with saved CLI history"]
    async fn clean_broker_recognizes_official_desktop_and_reads_cli_without_bridge() {
        let (dir, seed) = super::super::tests::fixture().await;
        let home = PathBuf::from(std::env::var_os("USERPROFILE").unwrap()).join(".codex");
        let store = storage::config_store(&home).unwrap();
        let mut cfg = seed.config.clone();
        cfg.codex_homes = vec![home];
        let isolated = dir.path().join("isolated");
        storage::private_directory(&isolated).unwrap();
        let (broker, _) = Broker::open(cfg, isolated).unwrap();
        broker.state.lock().await.devices.add("phone".into(), "Test fixture".into(), "fixture".into(), storage::now()).unwrap();
        let status = broker.diagnostics().await;
        assert_eq!(status["nativeObservation"]["desktop"]["state"], "detected");
        assert_eq!(status["nativeInstallation"]["cliInstalled"], true);
        assert_eq!(status["runtimes"], json!([]));
        for (source, filter) in [("cli", "cli"), ("desktop", "vscode")] {
            let page = broker.request("phone", "threads/list", json!({"source":filter,"limit":100})).await.unwrap();
            assert_eq!(page["errors"], json!([]));
            let rows = page["data"].as_array().unwrap();
            assert!(!rows.is_empty(), "missing saved {source} sessions");
            let mut readable = 0;
            for row in rows {
                assert_eq!(row["source"], source);
                assert_eq!(row["runtimeId"], format!("history:{store}"));
                assert_eq!(row["controllable"], false);
                let history = broker.request("phone", "threads/history/read", json!({"configStoreId":store,"threadId":row["id"],"limit":3})).await;
                if history.is_ok_and(|h| h["data"].as_array().is_some_and(|data| data.iter().any(|turn|
                    turn["items"].as_array().is_some_and(|items| !items.is_empty())))) {
                    readable += 1;
                    if source == "desktop" { break; }
                }
            }
            assert!(readable > 0, "no saved {source} sessions had readable items");
            println!("Verified {source} history via read-only broker: {} rows returned, {readable} read with items", rows.len());
        }
        assert!(broker.state.lock().await.runtimes.is_empty());
    }
}
