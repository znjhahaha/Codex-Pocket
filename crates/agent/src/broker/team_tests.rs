use super::super::agent_hosts::tests::{agent_peer, code, talked};
use super::super::tests::{fixture, peer};
use super::*;
use crate::native::test_peer::Peer;

/// A runtime with conversations that the test also speaks through. A read gives `thread` under
/// the id asked for, a start begins `fresh`, turns are accepted as `turn-1`, `turn-2` and so on,
/// and what the test says is said as a native would say it.
struct Live {
    asked: Arc<std::sync::Mutex<Vec<Value>>>,
    say: mpsc::UnboundedSender<Value>,
    /// The conversations this runtime will neither take up again nor begin a turn in.
    lost: Arc<std::sync::Mutex<Vec<String>>>,
    /// A file made as the next conversation is begun and taken away a moment later.
    passing: Arc<std::sync::Mutex<Option<std::path::PathBuf>>>,
    /// The next request of this method is answered only once `release` is told to go on.
    pause: Arc<std::sync::Mutex<Option<&'static str>>>,
    release: Arc<tokio::sync::Notify>,
}
impl Live {
    /// The next `method` this runtime is asked waits for `release`, and what it is asked after it waits too.
    fn hold(&self, method: &'static str) {
        *self.pause.lock().unwrap() = Some(method);
    }
    fn release(&self) {
        self.release.notify_one();
    }
    fn asked(&self, method: &str) -> Vec<Value> {
        self.asked.lock().unwrap().iter().filter(|request| request["method"] == method).map(|request| request["params"].clone()).collect()
    }
    /// The words each turn was begun with, in the order they were begun.
    fn begun(&self) -> Vec<String> {
        self.asked("turn/start").iter().map(|turn| turn["input"].as_array().unwrap().iter().filter_map(|item| item["text"].as_str()).collect::<Vec<_>>().join("")).collect()
    }
    /// The words each turn of `thread` was begun with: a member's, apart from the lead's turns in the same runtime.
    fn begun_in(&self, thread: &str) -> Vec<String> {
        self.asked("turn/start").iter().filter(|turn| turn["threadId"] == thread)
            .map(|turn| turn["input"].as_array().unwrap().iter().filter_map(|item| item["text"].as_str()).collect::<Vec<_>>().join("")).collect()
    }
    /// `turn` of `thread` ends, having answered `text`.
    fn answers(&self, thread: &str, turn: &str, text: &str) {
        self.say.send(json!({"method":"item/completed","params":{"threadId":thread,"turnId":turn,"item":{"type":"agentMessage","id":format!("m-{turn}"),"text":text}}})).unwrap();
        self.ends(thread, turn, "completed");
    }
    fn ends(&self, thread: &str, turn: &str, status: &str) {
        self.say.send(json!({"method":"turn/completed","params":{"threadId":thread,"turn":{"id":turn,"status":status}}})).unwrap();
    }
    /// `turn` of `thread` is under way: said only where a test needs the lead to be known at work.
    fn starts(&self, thread: &str, turn: &str) {
        self.say.send(json!({"method":"turn/started","params":{"threadId":thread,"turn":{"id":turn,"status":"inProgress"}}})).unwrap();
    }
}
fn live(mut native: Peer, thread: Value, loaded: &[&str], fresh: &str) -> Live {
    let asked = Arc::new(std::sync::Mutex::new(Vec::new()));
    let seen = asked.clone();
    let (say, mut said) = mpsc::unbounded_channel::<Value>();
    let (mut loaded, fresh): (Vec<String>, String) = (loaded.iter().map(|id| (*id).to_owned()).collect(), fresh.to_owned());
    let lost = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let gone = lost.clone();
    let passing = Arc::new(std::sync::Mutex::new(None::<std::path::PathBuf>));
    let trip = passing.clone();
    let pause = Arc::new(std::sync::Mutex::new(None::<&'static str>));
    let paused = pause.clone();
    let release = Arc::new(tokio::sync::Notify::new());
    let go_on = release.clone();
    tokio::spawn(async move {
        let (mut turns, mut begun) = (0, 0);
        // Begun here, with nothing said in them yet. Codex has nothing to resume one such from, and says so.
        let mut unsaid = Vec::<String>::new();
        loop {
            let request = tokio::select! {
                event = said.recv() => match event {
                    Some(event) => { native.send(event).await; continue }
                    None => return,
                },
                request = native.recv() => request,
            };
            seen.lock().unwrap().push(request.clone());
            let wait = {
                let mut paused = paused.lock().unwrap();
                let wait = paused.is_some_and(|method| request["method"] == method);
                if wait {
                    *paused = None;
                }
                wait
            };
            if wait {
                go_on.notified().await;
            }
            let refused = (matches!(request["method"].as_str(), Some("thread/resume" | "turn/start"))
                && gone.lock().unwrap().iter().any(|thread| request["params"]["threadId"] == thread.as_str()))
                || (request["method"] == "thread/resume" && unsaid.iter().any(|thread| request["params"]["threadId"] == thread.as_str()));
            if refused {
                native.send(json!({"id":request["id"],"error":{"code":-32600,"message":"no rollout found for thread id"}})).await;
                continue;
            }
            // An adapter from before sessions could be brought in: it knows nothing of the method.
            if request["method"] == "thread/import/list" && request["params"]["cwd"] == "C:/old" {
                native.send(json!({"id":request["id"],"error":{"code":-32601,"message":"method not found"}})).await;
                continue;
            }
            if request["method"] == "turn/start" && request["params"]["model"] == "retired" {
                native.send(json!({"id":request["id"],"error":{"code":-32602,"message":"unsupported model"}})).await;
                continue;
            }
            let result = match request["method"].as_str() {
                Some("model/list") if fresh == "a1" && request["params"]["cursor"].is_null() => json!({"data":[
                    {"model":"sonnet","displayName":"Sonnet","isDefault":true},{"model":"hidden","hidden":true}],"nextCursor":"next"}),
                Some("model/list") if fresh == "a1" => json!({"data":[{"model":"sonnet"},{"model":"opus"}]}),
                Some("model/list") => json!({"data":[{"model":"gpt"}]}),
                Some("thread/loaded/list") => json!({"data":loaded,"nextCursor":null}),
                Some("thread/list") => json!({"data":[],"nextCursor":null}),
                Some("thread/read") => {
                    let mut thread = thread.clone();
                    thread["id"] = request["params"]["threadId"].clone();
                    if thread["cwd"].is_null() { thread["cwd"] = json!("C:/work"); }
                    json!({"thread":thread})
                }
                Some("thread/start") => {
                    if let Some(path) = trip.lock().unwrap().take() {
                        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
                        std::fs::write(&path, b"").unwrap();
                        tokio::spawn(async move {
                            tokio::time::sleep(Duration::from_millis(400)).await;
                            std::fs::remove_file(path).unwrap();
                        });
                    }
                    // The first conversation begun is `fresh`; the ones after it are numbered.
                    begun += 1;
                    let id = if begun == 1 { fresh.clone() } else { format!("{fresh}-{begun}") };
                    loaded.push(id.clone());
                    unsaid.push(id.clone());
                    json!({"thread":{"id":id,"cwd":request["params"]["cwd"],"status":{"type":"idle"}}})
                }
                Some("thread/resume") => json!({"thread":{"id":request["params"]["threadId"],"status":{"type":"idle"}}}),
                // The sessions an agent keeps: one begun elsewhere, and the one 前端 is at work in.
                Some("thread/import/list") => json!({"data":[{"sessionId":"cli-1","cwd":"C:/work","title":"Fix the build","updatedAt":5,"threadId":null},
                    {"sessionId":"s-a1","cwd":"C:/work","title":"Team","updatedAt":4,"threadId":"a1"}],"nextCursor":"offset:50"}),
                Some("thread/import") => json!({"thread":{"id":"imp-1","name":"Fix the build","preview":"Why?","cwd":"C:/work","updatedAt":5,"imported":true},"imported":true}),
                Some("turn/start") => {
                    unsaid.retain(|thread| request["params"]["threadId"] != thread.as_str());
                    turns += 1;
                    json!({"turn":{"id":format!("turn-{turns}"),"items":[],"status":"inProgress","error":null}})
                }
                _ => json!({}),
            };
            native.reply(&request, result).await;
        }
    });
    Live { asked, say, lost, passing, pause, release }
}
/// The next word of the team in which the room is as `when` says.
async fn room_when(events: &mut broadcast::Receiver<Value>, what: &str, when: impl Fn(&Value) -> bool) -> Value {
    tokio::time::timeout(Duration::from_secs(3), async {
        loop {
            let event = events.recv().await.unwrap();
            if event["method"] == "team/changed" && when(&event["params"]["room"]) {
                return event["params"]["room"].clone();
            }
        }
    }).await.unwrap_or_else(|_| panic!("the team never came to: {what}"))
}
/// Waits for what no word of the team says: a turn asked of a runtime, something only the record shows.
async fn until(what: &str, when: impl Fn() -> bool) {
    tokio::time::timeout(Duration::from_secs(3), async {
        while !when() {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    }).await.unwrap_or_else(|_| panic!("it never came to: {what}"))
}
fn member<'a>(room: &'a Value, name: &str) -> &'a Value {
    room["members"].as_array().unwrap().iter().find(|member| member["name"] == name).unwrap_or_else(|| panic!("no member {name} in {room}"))
}
/// A helper that has already looked for the agents installed on this computer. A fake runtime gives up when nothing
/// is asked of it for three seconds, and that search, made by every test of this file at once, has taken longer.
async fn ready() -> (tempfile::TempDir, Arc<Broker>) {
    let (dir, b) = fixture().await;
    b.agent_catalogue(false).await;
    (dir, b)
}
/// A conversation of Codex's (`c1`, in which something was said) with 前端 played by Claude Code and 后端 by Codex.
async fn team() -> (tempfile::TempDir, Arc<Broker>, Live, Live, String) {
    let (dir, b) = ready().await;
    let codex = live(peer(&b, "codex-cli", "cli").await, talked(), &["c1"], "c2");
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = live(agent, json!({}), &[], "a1");
    let members = json!([{"name":"前端","agent":"claude","brief":"web/ only"},{"name":"后端","agent":"codex"}]);
    b.request_as("phone", "team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":members}), true).await.unwrap();
    (dir, b, codex, agent, store)
}
fn send(text: &str) -> Value {
    json!({"runtimeId":"codex-cli","threadId":"c1","text":text})
}

#[tokio::test]
async fn a_role_gets_its_own_agents_catalog_without_starting_a_conversation() {
    let (_dir, b, codex, agent, _) = team().await;
    let method = "team/models";
    assert!(b.hello_as("phone", true).await["capabilities"].as_array().unwrap().contains(&json!(method)));
    assert_eq!(code(b.request("phone", method, json!({"agent":"claude"})).await), "unsupported");
    let id = b.team_local("team/list", &json!({})).await.unwrap()["rooms"][0]["id"].clone();
    let who = json!({"agent":"claude","roomId":id,"member":"前端"});
    assert_eq!(code(b.team_local(method, &json!({"agent":"claude"})).await), "invalid_params");
    assert_eq!(code(b.team_local(method, &json!({"agent":"codex","roomId":id,"member":"前端"})).await), "not_found");
    let choices = b.request_as("phone", method, who.clone(), true).await.unwrap();
    assert_eq!(choices, json!({"agent":"claude","data":[{"model":"sonnet","displayName":"Sonnet","isDefault":true},
        {"model":"opus","displayName":"opus","isDefault":false}]}));
    assert_eq!(agent.asked("model/list")[1]["cursor"], "next");
    assert_eq!(b.team_local(method, &who).await.unwrap(), choices);
    let new = b.request_as("phone", method, json!({"agent":"codex"}), true).await.unwrap();
    assert_eq!(new["data"][0]["model"], "gpt");
    for native in [&codex, &agent] {
        assert!(native.asked("thread/start").is_empty() && native.asked("turn/start").is_empty());
    }
}

#[tokio::test]
async fn member_models_are_pinned_per_turn_without_replacing_threads_or_the_leads_settings() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let seat = |model: &str| json!({"runtimeId":"codex-cli","threadId":"c1","members":[
        {"name":"前端","agent":"claude","model":model},{"name":"后端","agent":"codex","model":"gpt"}]});
    b.request_as("phone", "team/save", seat("sonnet"), true).await.unwrap();
    b.request_as("phone", "team/send", send("@前端 @后端 开始"), true).await.unwrap();
    assert_eq!(agent.asked("thread/start")[0]["model"], "sonnet");
    assert_eq!(agent.asked("turn/start")[0]["model"], "sonnet");
    assert_eq!(codex.asked("turn/start")[0]["model"], "gpt");
    b.request_as("phone", "team/send", send("@前端 再来"), true).await.unwrap();
    b.request_as("phone", "team/save", seat("opus"), true).await.unwrap();
    assert_eq!(Teams::open(&b.state_dir).list()["rooms"][0]["members"][0]["model"], "opus");
    assert_eq!(agent.asked("turn/start").len(), 1);
    agent.answers("a1", "turn-1", "好");
    room_when(&mut events, "queued turn", |room| member(room,"前端")["turn"] == "turn-2").await;
    assert_eq!(agent.asked("turn/start")[1]["model"], "opus");
    agent.answers("a1", "turn-2", "好");
    room_when(&mut events, "idle", |room| member(room,"前端")["status"] == "idle").await;
    b.request_as("phone", "team/save", seat("retired"), true).await.unwrap();
    let failed = b.request_as("phone", "team/send", send("@前端 检查"), true).await.unwrap();
    assert_eq!(member(&failed["room"], "前端")["status"], "failed");
    b.request_as("phone", "team/save", seat(""), true).await.unwrap();
    b.request_as("phone", "team/retry", json!({"roomId":failed["room"]["id"],"member":"前端"}), true).await.unwrap();
    assert_eq!(agent.asked("thread/start").len(), 1);
    let turns = agent.asked("turn/start");
    assert_eq!(turns.len(), 4);
    assert!(turns.iter().all(|turn| turn["threadId"] == "a1"));
    assert!(turns[3].get("model").is_none());
    lead_turn(&b,"command-lead","继续").await;
    assert!(codex.asked("turn/start")[1].get("model").is_none());
}

#[tokio::test]
async fn a_member_whose_queue_is_full_refuses_the_reader_and_holds_what_the_team_asks_of_it() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    b.request_as("phone", "team/send", send("@前端 开始"), true).await.unwrap();
    for n in 1..=4 {
        b.request_as("phone", "team/send", send(&format!("@前端 第 {n} 件")), true).await.unwrap();
    }
    let before = Teams::open(&b.state_dir).list()["rooms"][0].clone();
    assert_eq!(member(&before, "前端")["waiting"], 4);
    // The reader is told, and nothing of it is kept or begun: the words go back where they were written.
    assert_eq!(code(b.request_as("phone", "team/send", send("@前端 @后端 第 5 件"), true).await), "team_queue_full");
    assert_eq!(Teams::open(&b.state_dir).list()["rooms"][0], before);
    assert!(codex.asked("thread/start").is_empty(), "后端, named beside it, was not started either");
    // What another member asks of it is held for the reader to start or forget, not let go.
    b.request_as("phone", "team/send", send("@后端 出接口"), true).await.unwrap();
    codex.answers("c2", "turn-1", "接口好了。\n\n@前端 请接上 /login");
    let room = room_when(&mut events, "the ask held", |room| held(room) == 1).await;
    let kept = &room["held"][0];
    assert_eq!((&kept["by"], &kept["to"], &kept["text"], &kept["reason"]), (&json!("后端"), &json!("前端"), &json!("@前端 请接上 /login"), &json!("queue_full")));
    assert_eq!((&member(&room, "前端")["waiting"], agent.asked("turn/start").len()), (&json!(4), 1));
}

#[tokio::test]
async fn a_member_stopped_while_it_is_being_started_begins_nothing_more_and_ends_what_it_began() {
    let (_dir, b, codex, agent, _) = team().await;
    let id = b.team_local("team/list", &json!({})).await.unwrap()["rooms"][0]["id"].as_str().unwrap().to_owned();
    let stop = |name: &str| json!({"roomId":id,"member":name});
    let sending = |text: &'static str| {
        let b = b.clone();
        tokio::spawn(async move { b.request_as("phone", "team/send", send(text), true).await })
    };
    // Stopped while its turn is being asked for: the turn it was given is ended as soon as it is there.
    agent.hold("turn/start");
    let sent = sending("@前端 开始");
    until("前端's turn asked for", || agent.asked("turn/start").len() == 1).await;
    let stopped = b.request_as("phone", "team/stop", stop("前端"), true).await.unwrap();
    assert_eq!(member(&stopped["room"], "前端")["status"], "idle");
    agent.release();
    let room = sent.await.unwrap().unwrap()["room"].clone();
    assert_eq!((&member(&room, "前端")["status"], &member(&room, "前端")["error"], &member(&room, "前端")["thread"]), (&json!("idle"), &Value::Null, &json!("a1")));
    until("its turn ended", || !agent.asked("turn/interrupt").is_empty()).await;
    assert_eq!(agent.asked("turn/interrupt"), [json!({"threadId":"a1","turnId":"turn-1"})]);
    // Stopped while its conversation is being begun: no turn is asked for at all, and it has not failed.
    codex.hold("thread/start");
    let sent = sending("@后端 出接口");
    until("后端's conversation asked for", || codex.asked("thread/start").len() == 1).await;
    b.request_as("phone", "team/stop", stop("后端"), true).await.unwrap();
    codex.release();
    let room = sent.await.unwrap().unwrap()["room"].clone();
    assert_eq!((&member(&room, "后端")["status"], &member(&room, "后端")["error"]), (&json!("idle"), &Value::Null));
    assert!(codex.asked("turn/start").is_empty() && codex.asked("turn/interrupt").is_empty());
    // Asked again, it goes to work as it would have.
    let again = b.request_as("phone", "team/send", send("@后端 再出接口"), true).await.unwrap();
    assert_eq!(member(&again["room"], "后端")["status"], "running");
    assert_eq!(codex.asked("turn/start").len(), 1);
}

#[tokio::test]
async fn a_reader_addresses_members_in_one_conversation_and_each_works_in_a_conversation_of_its_own() {
    let (_dir, b) = ready().await;
    let codex = live(peer(&b, "codex-cli", "cli").await, talked(), &["c1"], "c2");
    let (agent, store) = agent_peer(&b, "agent-host", "claude").await;
    let agent = live(agent, json!({}), &[], "a1");
    let members = json!([{"name":"前端","agent":"claude","brief":"web/ only"},{"name":"后端","agent":"codex"}]);
    let seated = json!({"runtimeId":"codex-cli","threadId":"c1","members":members});
    assert_eq!(code(b.request("phone", "team/save", seated.clone()).await), "unsupported", "only for a connection that is told of other agents");
    assert_eq!(code(b.request("phone", "team/list", json!({})).await), "unsupported");
    for bad in [json!({"runtimeId":"codex-cli","threadId":"c1","members":[{"name":"前 端","agent":"claude"}]}), json!({"runtimeId":"codex-cli","threadId":"c1","members":"前端"}),
        json!({"runtimeId":"codex-cli","threadId":"c1","members":[],"lead":"claude"})] {
        assert_eq!(code(b.request_as("phone", "team/save", bad, true).await), "invalid_params");
    }
    let room = b.request_as("phone", "team/save", seated, true).await.unwrap()["room"].clone();
    assert_eq!(room["lead"], json!({"store":b.state.lock().await.runtimes["codex-cli"].store,"thread":"c1","agent":"codex","name":"Codex"}));
    assert_eq!((&room["cwd"], &room["title"]), (&json!("C:/work"), &json!("Fix the login page")));
    assert_eq!(room["members"][0], json!({"name":"前端","agent":"claude","agentName":"Claude Code","model":null,"brief":"web/ only","store":"","thread":"","status":"idle","turn":null,"error":null,"waiting":0,
        "asked":null,"said":null,"queued":[],"startedAt":null,"turns":0}));
    assert_eq!((&room["rules"], &room["held"]), (&json!({"delegate":true,"relay":true,"conclude":true,"depth":2}), &json!([])));
    assert!(agent.asked("thread/start").is_empty() && codex.asked("thread/start").is_empty(), "a member has no conversation until it is addressed");
    assert_eq!(b.request_as("phone", "team/list", json!({}), true).await.unwrap()["rooms"], json!([room]));

    // Addressing no member is not the team's to send, and a conversation without a team has none to address.
    assert_eq!(code(b.request_as("phone", "team/send", send("没有叫谁"), true).await), "invalid_params");
    assert_eq!(code(b.request_as("phone", "team/send", json!({"runtimeId":"codex-cli","threadId":"c9","text":"@前端 在吗"}), true).await), "not_found");
    let said = "@前端 做登录页，@后端 出接口";
    let mut asked = send(said);
    asked["commandId"] = json!("send-1");
    let sent = b.request_as("phone", "team/send", asked.clone(), true).await.unwrap();
    assert_eq!(sent["members"], json!(["前端", "后端"]));
    let (front, back) = (member(&sent["room"], "前端"), member(&sent["room"], "后端"));
    assert_eq!((&front["store"], &front["thread"], &front["status"], &front["turn"]), (&json!(store), &json!("a1"), &json!("running"), &json!("turn-1")));
    assert_eq!((&back["store"], &back["thread"], &back["status"]), (&room["lead"]["store"], &json!("c2"), &json!("running")));

    // Each is begun as a phone would begin it, in the lead's folder, and named for the team it is of.
    assert_eq!(agent.asked("thread/start").iter().map(|asked| asked["cwd"].clone()).collect::<Vec<_>>(), [json!("C:/work")]);
    assert_eq!(agent.asked("thread/name/set"), [json!({"threadId":"a1","name":"Fix the login page \u{b7} 前端"})]);
    let text = agent.begun()[0].clone();
    let head = format!("<pocket-context kind=\"team\" dispatch=\"{}\" by=\"user\" member=\"前端\" from=\"User\" agent=\"user\" title=\"Fix the login page\" chain=\"{}\" depth=\"0\">\nYou are \u{300c}前端\u{300d}, one member of a team",
        sent["dispatch"].as_str().unwrap(), front["asked"]["chain"].as_str().unwrap());
    assert!(text.starts_with(&head), "{text}");
    assert!(text.contains("Your part: web/ only") && text.contains("The lead is Codex") && text.contains("- \u{300c}后端\u{300d} (Codex)") && !text.contains("- \u{300c}前端\u{300d}"), "{text}");
    assert!(text.ends_with(&format!("</pocket-context>\n\n{said}")), "{text}");
    assert!(!text.contains("Said in the conversation"), "nothing was said that it has not just been given");
    assert_eq!(codex.asked("turn/start").iter().map(|turn| turn["threadId"].clone()).collect::<Vec<_>>(), [json!("c2")], "nothing is written to the lead's conversation");
    assert!(codex.begun()[0].contains("member=\"后端\"") && codex.begun()[0].contains("Your part: not set out"));
    // The same send asked again is answered as it was, and begins nothing more.
    assert_eq!(b.request_as("phone", "team/send", asked, true).await.unwrap(), sent);
    assert_eq!(agent.asked("turn/start").len(), 1);
    // Kept for the helper that starts next.
    assert_eq!(Teams::open(&b.state_dir).list()["rooms"][0]["members"][0]["thread"], "a1");
}

#[tokio::test]
async fn a_member_addresses_another_at_the_start_of_a_line_and_what_is_asked_of_one_at_work_waits_for_it() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    b.request_as("phone", "team/send", send("@前端 做登录页 @后端 出接口"), true).await.unwrap();
    // 前端 is done first and asks something of 后端, which is still at work.
    agent.answers("a1", "turn-1", "登录页做好了，按 @后端 说的字段。\n\n@后端 请让 /login 返回 token");
    let room = room_when(&mut events, "前端 free, its ask waiting for 后端", |room| member(room, "前端")["status"] == "idle" && member(room, "后端")["waiting"] == 1).await;
    assert_eq!((&member(&room, "后端")["status"], &member(&room, "前端")["turn"]), (&json!("running"), &Value::Null));
    assert_eq!(codex.asked("turn/start").len(), 1, "nothing is said to a member in the middle of its turn");
    // 后端 ends its turn: what waited is given to it, with what it was not there for.
    codex.answers("c2", "turn-1", "接口有了：POST /login。");
    room_when(&mut events, "后端 at work again", |room| member(room, "后端")["turn"] == "turn-2" && member(room, "后端")["waiting"] == 0).await;
    let text = codex.begun()[1].clone();
    assert!(text.starts_with("<pocket-context kind=\"team\" dispatch=\""), "{text}");
    assert!(text.contains(" by=\"前端\" member=\"后端\" from=\"前端\" agent=\"claude\" "), "{text}");
    assert!(text.contains("Said in the conversation since you last worked:\n\n\u{300c}前端\u{300d}: 登录页做好了，按 @后端 说的字段。"), "{text}");
    assert!(!text.contains("接口有了"), "its own answer is not told back to it");
    assert!(text.ends_with("</pocket-context>\n\n\u{300c}前端\u{300d} asks you:\n@后端 请让 /login 返回 token"), "{text}");
    assert_eq!(agent.asked("turn/start").len(), 1, "a name in passing is not a request, and 后端 addressed no one");
}

#[tokio::test]
async fn members_pass_work_on_only_so_far_by_themselves() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    b.request_as("phone", "team/send", send("@前端 开始吧"), true).await.unwrap();
    agent.answers("a1", "turn-1", "@后端 一");
    room_when(&mut events, "后端 begun by 前端", |room| member(room, "后端")["turn"] == "turn-1").await;
    codex.answers("c2", "turn-1", "@前端 二");
    room_when(&mut events, "前端 begun by 后端", |room| member(room, "前端")["turn"] == "turn-2").await;
    assert!(agent.begun()[1].ends_with("\u{300c}后端\u{300d} asks you:\n@前端 二"));
    // Two steps from what the reader said is as far as it goes without the reader.
    agent.answers("a1", "turn-2", "@后端 三");
    let room = room_when(&mut events, "the chain stopped", |room| room["notice"] == "chain_limit").await;
    assert_eq!((&room["held"][0]["by"], &room["held"][0]["to"], &room["held"][0]["text"], &room["held"][0]["reason"]), (&json!("前端"), &json!("后端"), &json!("@后端 三"), &json!("chain_limit")));
    assert_eq!((&member(&room, "前端")["status"], &member(&room, "后端")["status"]), (&json!("idle"), &json!("idle")));
    assert_eq!(codex.asked("turn/start").len(), 1);
    // The reader speaking again begins anew.
    let sent = b.request_as("phone", "team/send", send("@后端 三"), true).await.unwrap();
    assert_eq!((&sent["room"]["notice"], &member(&sent["room"], "后端")["status"]), (&Value::Null, &json!("running")));
    assert!(codex.begun()[1].contains("\u{300c}前端\u{300d}: @后端 三"), "what was not passed on is still told");
}

#[tokio::test]
async fn the_lead_is_told_of_its_team_once_and_of_what_members_said_ahead_of_its_next_turn() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let turn = |command: &str, text: &str| json!({"runtimeId":"codex-cli","commandId":command,"method":"turn/start",
        "params":{"threadId":"c1","input":[{"type":"text","text":text}],"clientUserMessageId":command}});
    b.request_as("phone", "codex/request", turn("lead-1", "先看看登录流程"), true).await.unwrap();
    let first = codex.asked("turn/start")[0]["input"].clone();
    let told = first[0]["text"].as_str().unwrap();
    assert!(told.starts_with("<pocket-context kind=\"team\" by=\"user\" member=\"\" from=\"User\" agent=\"user\" title=\"Fix the login page\">\nThis conversation has a team, and you lead it"), "{told}");
    assert!(told.contains("- \u{300c}前端\u{300d} (Claude Code): web/ only\n- \u{300c}后端\u{300d} (Codex)") && told.ends_with("</pocket-context>\n\n"), "{told}");
    assert_eq!(first[1], json!({"type":"text","text":"先看看登录流程"}), "what the reader said is as it was said");
    // Nothing new to tell: the next turn is the reader's words alone.
    codex.answers("c1", "turn-1", "登录流程在 src/login.rs。\n\n@前端 请把登录页的按钮改成蓝色");
    room_when(&mut events, "前端 begun by the lead", |room| member(room, "前端")["status"] == "running").await;
    let asked = agent.begun()[0].clone();
    assert!(asked.contains(" by=\"lead\" member=\"前端\" from=\"Codex\" agent=\"codex\" "), "{asked}");
    assert!(asked.contains("User (to the lead): 先看看登录流程") && asked.ends_with("The lead (Codex) asks you:\n@前端 请把登录页的按钮改成蓝色"), "{asked}");
    b.request_as("phone", "codex/request", turn("lead-2", "好"), true).await.unwrap();
    assert_eq!(codex.asked("turn/start")[1]["input"], json!([{"type":"text","text":"好"}]));
    // The lead is at work on that when 前端 answers: it is given no turn to conclude, and is told ahead of its next as it always was.
    codex.starts("c1", "turn-2");
    until("the lead at work", || b.teams.held().rooms[0].lead_busy).await;
    // What a member answered since is told, and who the members are is not said again.
    agent.answers("a1", "turn-1", "按钮改成蓝色了。");
    room_when(&mut events, "前端 free", |room| member(room, "前端")["status"] == "idle").await;
    b.request_as("phone", "codex/request", turn("lead-3", "然后呢"), true).await.unwrap();
    let third = codex.asked("turn/start")[2]["input"][0]["text"].as_str().unwrap().to_owned();
    assert!(!third.contains("you lead it") && third.contains("Said in the conversation since your last turn:\n\n\u{300c}前端\u{300d}: 按钮改成蓝色了。"), "{third}");
    // A member that is someone else now is said again.
    let members = json!([{"name":"前端","agent":"claude","brief":"web/ only"},{"name":"测试","agent":"codex","brief":"run the tests"}]);
    let room = b.request_as("phone", "team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":members}), true).await.unwrap()["room"].clone();
    assert_eq!((&member(&room, "前端")["thread"], &member(&room, "测试")["thread"]), (&json!("a1"), &json!("")), "one that stays keeps its conversation");
    b.request_as("phone", "codex/request", turn("lead-4", "继续"), true).await.unwrap();
    assert!(codex.asked("turn/start")[3]["input"][0]["text"].as_str().unwrap().contains("- \u{300c}测试\u{300d} (Codex): run the tests"));
}

#[tokio::test]
async fn a_member_is_stopped_alone_or_with_the_rest_and_a_team_can_be_taken_out_of_its_conversation() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let sent = b.request_as("phone", "team/send", send("@前端 @后端 开始"), true).await.unwrap();
    let id = sent["room"]["id"].as_str().unwrap().to_owned();
    b.request_as("phone", "team/send", send("@前端 还有一件"), true).await.unwrap();
    assert_eq!(member(&room_when(&mut events, "one more waits for 前端", |room| member(room, "前端")["waiting"] == 1).await, "前端")["status"], "running");
    assert_eq!(code(b.request_as("phone", "team/stop", json!({"roomId":id,"member":"谁"}), true).await), "not_found");
    let stopped = b.request_as("phone", "team/stop", json!({"roomId":id,"member":"前端"}), true).await.unwrap()["room"].clone();
    assert_eq!(member(&stopped, "前端")["waiting"], 0, "what waited for it is forgotten");
    assert_eq!(agent.asked("turn/interrupt"), [json!({"threadId":"a1","turnId":"turn-1"})]);
    assert!(codex.asked("turn/interrupt").is_empty());
    agent.ends("a1", "turn-1", "interrupted");
    room_when(&mut events, "前端 free", |room| member(room, "前端")["status"] == "idle").await;
    assert_eq!(agent.asked("turn/start").len(), 1);
    // The computer's own window stops them all, for the phone that last spoke there; it says nothing to a member.
    let local = b.team_local("team/stop", &json!({"roomId":id})).await.unwrap();
    assert_eq!(local["room"]["id"], json!(id));
    assert_eq!(codex.asked("turn/interrupt"), [json!({"threadId":"c2","turnId":"turn-1"})]);
    assert_eq!(code(b.team_local("team/send", &send("@前端 x")).await), "unsupported");
    assert_eq!(b.team_local("team/list", &json!({})).await.unwrap()["rooms"][0]["id"], json!(id));
    // Its roles are changed there, and it is an ordinary conversation again when it has none.
    let roles = json!([{"name":"前端","agent":"claude","brief":"only web/src"}]);
    assert_eq!(b.team_local("team/members", &json!({"roomId":id,"members":roles})).await.unwrap()["room"]["members"][0]["brief"], "only web/src");
    let gone = b.request_as("phone", "team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":[]}), true).await.unwrap()["room"].clone();
    assert_eq!((&gone["id"], &gone["removed"]), (&json!(id), &json!(true)));
    assert_eq!(b.request_as("phone", "team/list", json!({}), true).await.unwrap()["rooms"], json!([]));
    assert_eq!(code(b.request_as("phone", "team/send", send("@前端 在吗"), true).await), "not_found");
}

#[tokio::test]
async fn a_member_whose_conversation_cannot_be_taken_up_again_begins_a_new_one_and_is_told_all_that_was_said() {
    let (_dir, b, codex, _agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    b.request_as("phone", "team/send", send("@后端 出接口"), true).await.unwrap();
    // A new conversation is named once its first turn is under way, not before.
    let order: Vec<String> = codex.asked.lock().unwrap().iter().filter_map(|request| request["method"].as_str().map(str::to_owned))
        .filter(|method| matches!(method.as_str(), "thread/start" | "turn/start" | "thread/name/set")).collect();
    assert_eq!(order, ["thread/start", "turn/start", "thread/name/set"]);
    codex.answers("c2", "turn-1", "接口有了。");
    room_when(&mut events, "后端 free", |room| member(room, "后端")["status"] == "idle").await;
    // The runtime no longer has that conversation: the member goes on in a new one, with what was said before it.
    codex.lost.lock().unwrap().push("c2".into());
    let sent = b.request_as("phone", "team/send", send("@后端 再加一个 /me"), true).await.unwrap();
    let back = member(&sent["room"], "后端");
    assert_eq!((&back["thread"], &back["status"], &back["error"]), (&json!("c2-2"), &json!("running"), &Value::Null));
    // The lead's own turns (it sums up what 后端 did) are in the same runtime, and are not 后端's.
    let turns = codex.asked("turn/start");
    assert_eq!(turns.iter().map(|turn| turn["threadId"].clone()).filter(|thread| thread != "c1").collect::<Vec<_>>(), [json!("c2"), json!("c2"), json!("c2-2")]);
    let text = codex.begun_in("c2-2")[0].clone();
    assert!(text.contains("User (to 后端): @后端 出接口") && text.ends_with("</pocket-context>\n\n@后端 再加一个 /me"), "{text}");
    assert!(!codex.begun_in("c2")[1].contains("User (to 后端): @后端 出接口"), "in its own conversation it had been told that already");
    // What went wrong stays on the computer, for whoever looks into it, and is said to no phone.
    assert!(sent["room"].to_string().find("rollout").is_none());
}

#[tokio::test]
async fn a_refusal_that_passes_by_itself_does_not_fail_a_member() {
    let (_dir, b, codex, _agent, _) = team().await;
    // Records of the assistant with no profile beside them: every request about a conversation is refused
    // (`rejected`) for as long as that lasts. It lasts from the moment the member's conversation is begun.
    *codex.passing.lock().unwrap() = Some(b.state_dir.join("assistant").join("executor.db"));
    let started = std::time::Instant::now();
    let sent = b.request_as("phone", "team/send", send("@后端 出接口"), true).await.unwrap();
    let back = member(&sent["room"], "后端");
    assert_eq!((&back["status"], &back["error"], &back["thread"]), (&json!("running"), &Value::Null, &json!("c2")));
    assert!(started.elapsed() >= REFUSED, "it was asked for again only after a moment");
    assert_eq!(codex.asked("turn/start").len(), 1, "the turn refused never reached the runtime");
    assert_eq!(codex.asked("thread/start").len(), 1, "and no second conversation was begun for it");
}

#[tokio::test]
async fn a_member_that_cannot_be_started_says_why_and_teams_are_kept_to_be_used_again() {
    let (_dir, b) = ready().await;
    let _codex = live(peer(&b, "codex-cli", "cli").await, talked(), &["c1"], "c2");
    let members = json!([{"name":"评审","agent":"gemini"}]);
    b.request_as("phone", "team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":members}), true).await.unwrap();
    let sent = b.request_as("phone", "team/send", send("@评审 看一下"), true).await.unwrap();
    assert_eq!((&member(&sent["room"], "评审")["status"], &member(&sent["room"], "评审")["error"]), (&json!("failed"), &json!("agent_not_installed")));

    let kept = b.request_as("phone", "team/template/save", json!({"name":"全栈小组","cwd":"C:/work","roles":[{"name":"前端","agent":"claude"},{"name":"后端","agent":"codex","brief":"api/"}]}), true).await.unwrap();
    let id = kept["template"]["id"].as_str().unwrap().to_owned();
    assert_eq!(kept["template"]["roles"][1], json!({"name":"后端","agent":"codex","model":null,"brief":"api/"}));
    let renamed = b.request_as("phone", "team/template/save", json!({"id":id,"name":"全栈","roles":[{"name":"前端","agent":"claude"}]}), true).await.unwrap();
    assert_eq!((renamed["templates"].as_array().unwrap().len(), &renamed["templates"][0]["name"], &renamed["templates"][0]["cwd"]), (1, &json!("全栈"), &Value::Null));
    assert_eq!(code(b.request_as("phone", "team/template/save", json!({"name":"空","roles":[]}), true).await), "invalid_params");
    assert_eq!(b.request_as("phone", "team/list", json!({}), true).await.unwrap()["templates"][0]["id"], json!(id));
    assert_eq!(b.request_as("phone", "team/template/delete", json!({"id":id}), true).await.unwrap()["templates"], json!([]));
}

const SEATED: &str = r#"[{"name":"前端","agent":"claude","brief":"web/ only"},{"name":"后端","agent":"codex"}]"#;
/// The team of `team()` as it is, with these rules from now on.
async fn ruled(b: &Arc<Broker>, rules: Value) -> Value {
    let members: Value = serde_json::from_str(SEATED).unwrap();
    b.request_as("phone", "team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":members,"rules":rules}), true).await.unwrap()["room"].clone()
}
/// A turn of the lead begun from the phone, as what addresses no one is.
async fn lead_turn(b: &Arc<Broker>, command: &str, text: &str) {
    let turn = json!({"runtimeId":"codex-cli","commandId":command,"method":"turn/start","params":{"threadId":"c1","input":[{"type":"text","text":text}],"clientUserMessageId":command}});
    b.request_as("phone", "codex/request", turn, true).await.unwrap();
}
fn held(room: &Value) -> usize {
    room["held"].as_array().map_or(0, Vec::len)
}

#[tokio::test]
async fn a_room_keeps_its_rules_and_a_helper_that_has_them_says_so() {
    let (_dir, b, _codex, _agent, _) = team().await;
    assert!(b.hello_as("phone", true).await["capabilities"].as_array().unwrap().contains(&json!("team.v2")));
    let room = ruled(&b, json!({"relay":false,"depth":3})).await;
    assert_eq!(room["rules"], json!({"delegate":true,"relay":false,"conclude":true,"depth":3}));
    // Seated again with nothing said of them they stay, and one that is named changes alone.
    let members: Value = serde_json::from_str(SEATED).unwrap();
    let seated = json!({"runtimeId":"codex-cli","threadId":"c1","members":members});
    assert_eq!(b.request_as("phone", "team/save", seated.clone(), true).await.unwrap()["room"]["rules"], room["rules"]);
    assert_eq!(ruled(&b, json!({"conclude":false})).await["rules"], json!({"delegate":true,"relay":false,"conclude":false,"depth":3}));
    for bad in [json!({"depth":4}), json!({"depth":0}), json!({"relay":"no"}), json!({"lead":false}), json!([true])] {
        let mut asked = seated.clone();
        asked["rules"] = bad.clone();
        assert_eq!(code(b.request_as("phone", "team/save", asked, true).await), "invalid_params", "{bad}");
    }
    // The computer's own window changes them with the roles, and the phone hears of it.
    let id = room["id"].as_str().unwrap();
    let mut events = b.notifications.subscribe();
    let local = b.team_local("team/members", &json!({"roomId":id,"members":members,"rules":{"delegate":false}})).await.unwrap()["room"].clone();
    assert_eq!(local["rules"], json!({"delegate":false,"relay":false,"conclude":false,"depth":3}));
    assert_eq!(room_when(&mut events, "the rules changed", |room| room["rules"]["delegate"] == false).await["id"], json!(id));
    assert_eq!(code(b.team_local("team/members", &json!({"roomId":id,"members":members,"rules":{"depth":9}})).await), "invalid_params");
    assert_eq!(code(b.team_local("team/members", &json!({"roomId":id,"members":members,"lead":"claude"})).await), "invalid_params");
    // Kept for the helper that starts next.
    assert_eq!(Teams::open(&b.state_dir).list()["rooms"][0]["rules"], local["rules"]);
}

#[tokio::test]
async fn with_relay_off_what_a_member_asks_of_another_is_held_until_the_reader_starts_it() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let id = ruled(&b, json!({"relay":false})).await["id"].as_str().unwrap().to_owned();
    b.request_as("phone", "team/send", send("@前端 做登录页"), true).await.unwrap();
    agent.answers("a1", "turn-1", "登录页好了。\n\n@后端 请让 /login 返回 token");
    let room = room_when(&mut events, "the ask held", |room| held(room) == 1).await;
    let kept = &room["held"][0];
    assert_eq!((&kept["by"], &kept["to"], &kept["text"], &kept["reason"]), (&json!("前端"), &json!("后端"), &json!("@后端 请让 /login 返回 token"), &json!("relay_off")));
    assert!(kept["at"].as_u64().is_some_and(|at| at > 1_000_000_000_000) && kept["id"].as_str().is_some_and(|id| !id.is_empty()));
    assert_eq!((&room["notice"], &member(&room, "后端")["status"]), (&Value::Null, &json!("idle")), "a rule is no limit reached");
    assert!(codex.asked("turn/start").is_empty(), "nothing was started");
    // Starting what is not there is not done; whether to start has to be said.
    assert_eq!(code(b.request_as("phone", "team/held", json!({"roomId":id,"id":"gone","start":true}), true).await), "not_found");
    assert_eq!(code(b.request_as("phone", "team/held", json!({"roomId":id,"id":kept["id"]}), true).await), "invalid_params");
    let started = b.request_as("phone", "team/held", json!({"roomId":id,"id":kept["id"],"start":true}), true).await.unwrap()["room"].clone();
    assert_eq!((&started["held"], &member(&started, "后端")["status"]), (&json!([]), &json!("running")));
    // It is started as the member asked it, in a chain of its own.
    let asked = &member(&started, "后端")["asked"];
    assert_eq!((&asked["by"], &asked["text"]), (&json!("前端"), &json!("@后端 请让 /login 返回 token")));
    assert_ne!(asked["chain"], member(&room, "前端")["asked"]["chain"]);
    let text = codex.begun()[0].clone();
    assert!(text.contains(" by=\"前端\" member=\"后端\" ") && text.contains(&format!(" chain=\"{}\" depth=\"1\">\n", asked["chain"].as_str().unwrap())), "{text}");
    assert!(text.ends_with("\u{300c}前端\u{300d} asks you:\n@后端 请让 /login 返回 token"), "{text}");
}

#[tokio::test]
async fn with_delegate_off_what_the_lead_asks_is_held_for_the_reader_to_start_to_forget_or_to_speak_past() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let id = ruled(&b, json!({"delegate":false})).await["id"].as_str().unwrap().to_owned();
    lead_turn(&b, "lead-1", "分一下工").await;
    codex.answers("c1", "turn-1", "我来分。\n\n@前端 做登录页\n\n@后端 出接口");
    let room = room_when(&mut events, "both asks held", |room| held(room) == 2).await;
    let kept: Vec<_> = room["held"].as_array().unwrap().iter().map(|held| (held["by"].clone(), held["to"].clone(), held["reason"].clone())).collect();
    assert_eq!(kept, [(json!("lead"), json!("前端"), json!("delegate_off")), (json!("lead"), json!("后端"), json!("delegate_off"))]);
    assert!(agent.asked("turn/start").is_empty() && codex.asked("turn/start").len() == 1, "the lead started no one");
    // One is forgotten, from the computer's own window as from a phone; forgetting it again is done already.
    let first = room["held"][0]["id"].clone();
    let left = b.team_local("team/held", &json!({"roomId":id,"id":first,"start":false})).await.unwrap()["room"].clone();
    assert_eq!((held(&left), &left["held"][0]["to"]), (1, &json!("后端")));
    assert_eq!(b.request_as("phone", "team/held", json!({"roomId":id,"id":first,"start":false}), true).await.unwrap()["room"]["held"], left["held"]);
    // The rest is started by the reader, as the lead asked it.
    let started = b.request_as("phone", "team/held", json!({"roomId":id,"start":true}), true).await.unwrap()["room"].clone();
    assert_eq!((held(&started), &member(&started, "后端")["status"], &member(&started, "前端")["status"]), (0, &json!("running"), &json!("idle")));
    assert_eq!(member(&started, "后端")["asked"]["by"], "lead");
    assert!(codex.begun()[1].ends_with("The lead (Codex) asks you:\n@后端 出接口"));
    // What the lead asked is the lead's to conclude, though the reader had to allow it.
    codex.answers("c2", "turn-2", "接口有了。");
    until("the lead concluding", || codex.asked("turn/start").len() == 3).await;
    let told = codex.begun()[2].clone();
    assert!(told.contains(" intent=\"conclude\" ") && told.contains("\u{300c}后端\u{300d}: 接口有了。"), "{told}");
    // Whom it asks in that turn is held like the first, and the reader speaking leaves it behind.
    codex.answers("c1", "turn-3", "@前端 做登录页");
    room_when(&mut events, "held again", |room| held(room) == 1 && room["held"][0]["to"] == "前端").await;
    lead_turn(&b, "lead-2", "不用了，你自己做").await;
    room_when(&mut events, "forgotten when the reader spoke to the lead", |room| held(room) == 0).await;
    codex.answers("c1", "turn-4", "@前端 做登录页");
    room_when(&mut events, "held once more", |room| held(room) == 1).await;
    let sent = b.request_as("phone", "team/send", send("@后端 再看一下"), true).await.unwrap();
    assert_eq!(sent["room"]["held"], json!([]), "and when the reader spoke to a member");
    assert!(agent.asked("turn/start").is_empty());
}

#[tokio::test]
async fn members_are_addressed_beside_the_text_as_well_as_in_it() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut asked = send("两位都看一下，@后端 先来");
    asked["to"] = json!(["前端", "后端"]);
    let sent = b.request_as("phone", "team/send", asked, true).await.unwrap();
    assert_eq!(sent["members"], json!(["后端", "前端"]), "the one the text names comes first");
    assert!(agent.begun()[0].ends_with("</pocket-context>\n\n两位都看一下，@后端 先来") && codex.begun()[0].contains("member=\"后端\""));
    // With a member named beside it the text need address no one.
    let mut asked = send("没有叫谁");
    asked["to"] = json!(["前端"]);
    let sent = b.request_as("phone", "team/send", asked, true).await.unwrap();
    assert_eq!((&sent["members"], &member(&sent["room"], "前端")["queued"][0]["text"]), (&json!(["前端"]), &json!("没有叫谁")));
    for bad in [json!({"to":["谁"]}), json!({"to":"前端"}), json!({"to":[1]}), json!({"to":vec!["前端"; 9]}), json!({"to":["前端"],"of":["后端"]}),
        json!({"to":["前端"],"intent":"praise"}), json!({"to":["前端"],"intent":"review","of":["谁"]}), json!({"to":["前端"],"intent":"review","of":"lead"})] {
        let mut asked = send("看一下");
        asked.as_object_mut().unwrap().extend(bad.as_object().unwrap().clone());
        assert_eq!(code(b.request_as("phone", "team/send", asked, true).await), "invalid_params", "{bad}");
    }
    assert_eq!(agent.asked("turn/start").len(), 1);
}

#[tokio::test]
async fn a_review_is_asked_for_in_what_pocket_puts_ahead_and_never_in_the_readers_words() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut asked = send("看看登录这块");
    asked.as_object_mut().unwrap().extend(json!({"to":["后端"],"intent":"review","of":["前端","lead"]}).as_object().unwrap().clone());
    let sent = b.request_as("phone", "team/send", asked, true).await.unwrap();
    let back = &member(&sent["room"], "后端")["asked"];
    assert_eq!((&back["intent"], &back["text"], &back["by"], &back["id"]), (&json!("review"), &json!("看看登录这块"), &json!("user"), &sent["dispatch"]));
    let text = codex.begun()[0].clone();
    let (context, words) = text.split_once("</pocket-context>\n\n").unwrap();
    assert_eq!(words, "看看登录这块", "the words are the reader's alone");
    assert!(context.lines().next().unwrap().ends_with(&format!(" title=\"Fix the login page\" chain=\"{}\" depth=\"0\" intent=\"review\" of=\"前端,lead\">", back["chain"].as_str().unwrap())), "{context}");
    assert!(context.contains("Review the work of \u{300c}前端\u{300d}, the lead (Codex): look at what changed in this folder (`git status`, `git diff`)") && context.contains("Do not change any file.\n"), "{context}");
    assert!(context.contains("\n::code-comment{title=\"short title\" body=\"what is wrong and what to do\" file=\"relative/path\" start=12 end=14 priority=1}\n"), "{context}");
    assert!(context.ends_with("`::review{verdict=\"pass\"}` when nothing must be fixed, else `::review{verdict=\"changes\"}`.\n"), "{context}");
    // With no one named it is everyone's work, and what is no review says nothing of one.
    let mut asked = send("@前端 也看一遍");
    asked["intent"] = json!("review");
    b.request_as("phone", "team/send", asked, true).await.unwrap();
    let all = agent.begun()[0].clone();
    assert!(all.lines().next().unwrap().ends_with(" depth=\"0\" intent=\"review\">") && all.contains("Review the work of everyone in this conversation:"), "{all}");
    let sent = b.request_as("phone", "team/send", send("@后端 顺便把 /me 加上"), true).await.unwrap();
    assert_eq!(member(&sent["room"], "后端")["queued"][0]["text"], "@后端 顺便把 /me 加上");
    let mut events = b.notifications.subscribe();
    codex.answers("c2", "turn-1", "::review{verdict=\"pass\"}");
    room_when(&mut events, "后端 at work on what waited", |room| member(room, "后端")["turn"] == "turn-2").await;
    let plain = codex.begun()[1].clone();
    assert!(!plain.contains("intent=") && !plain.contains("::code-comment") && member(&b.team_local("team/list", &json!({})).await.unwrap()["rooms"][0], "后端")["asked"]["intent"].is_null(), "{plain}");
}

#[tokio::test]
async fn a_member_is_asked_again_what_it_was_last_asked() {
    let (_dir, b, _codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let sent = b.request_as("phone", "team/send", send("@前端 做登录页"), true).await.unwrap();
    let id = sent["room"]["id"].as_str().unwrap().to_owned();
    let again = json!({"roomId":id,"member":"前端"});
    assert_eq!(code(b.request_as("phone", "team/retry", again.clone(), true).await), "rejected", "it is at work");
    assert_eq!(code(b.request_as("phone", "team/retry", json!({"roomId":id,"member":"后端"}), true).await), "rejected", "it was never asked");
    assert_eq!(code(b.request_as("phone", "team/retry", json!({"roomId":id,"member":"谁"}), true).await), "not_found");
    assert_eq!(code(b.request_as("phone", "team/retry", json!({"roomId":id}), true).await), "invalid_params");
    assert_eq!(code(b.request_as("phone", "team/retry", json!({"roomId":id,"member":"前端","text":"别的"}), true).await), "invalid_params");
    agent.ends("a1", "turn-1", "failed");
    let failed = room_when(&mut events, "前端 failed", |room| member(room, "前端")["status"] == "failed").await;
    assert_eq!((&member(&failed, "前端")["error"], &member(&failed, "前端")["turns"], &member(&failed, "前端")["startedAt"]), (&json!("turn_failed"), &json!(1), &Value::Null));
    let room = b.request_as("phone", "team/retry", again, true).await.unwrap()["room"].clone();
    let (front, first) = (member(&room, "前端"), &member(&sent["room"], "前端")["asked"]);
    assert_eq!((&front["status"], &front["turn"], &front["error"]), (&json!("running"), &json!("turn-2"), &Value::Null));
    assert_eq!((&front["asked"]["text"], &front["asked"]["by"]), (&first["text"], &json!("user")));
    assert!(front["asked"]["id"] != first["id"] && front["asked"]["chain"] != first["chain"], "said anew, as work of its own");
    let text = agent.begun()[1].clone();
    assert!(text.starts_with(&format!("<pocket-context kind=\"team\" dispatch=\"{}\" by=\"user\" member=\"前端\" ", front["asked"]["id"].as_str().unwrap())), "{text}");
    assert!(text.ends_with("</pocket-context>\n\n@前端 做登录页") && !text.contains("Said in the conversation"), "{text}");
}

#[tokio::test]
async fn what_waits_for_a_member_is_said_and_is_forgotten_one_thing_or_all_of_it() {
    let (_dir, b, _codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let sent = b.request_as("phone", "team/send", send("@前端 一"), true).await.unwrap();
    let id = sent["room"]["id"].as_str().unwrap().to_owned();
    let two = b.request_as("phone", "team/send", send("@前端 二"), true).await.unwrap();
    let three = b.request_as("phone", "team/send", send("@前端 三"), true).await.unwrap();
    let front = member(&three["room"], "前端");
    assert_eq!(front["queued"], json!([{"id":two["dispatch"],"by":"user","text":"@前端 二"},{"id":three["dispatch"],"by":"user","text":"@前端 三"}]));
    assert_eq!(front["waiting"], 2);
    // One thing is forgotten, from the computer's own window as from a phone.
    let left = b.team_local("team/unqueue", &json!({"roomId":id,"member":"前端","id":two["dispatch"]})).await.unwrap()["room"].clone();
    assert_eq!(member(&left, "前端")["queued"], json!([{"id":three["dispatch"],"by":"user","text":"@前端 三"}]));
    assert_eq!(room_when(&mut events, "one thing left waiting", |room| member(room, "前端")["waiting"] == 1 && member(room, "前端")["queued"][0]["id"] == three["dispatch"]).await["id"], json!(id));
    assert_eq!(code(b.request_as("phone", "team/unqueue", json!({"roomId":id,"member":"谁"}), true).await), "not_found");
    assert_eq!(code(b.request_as("phone", "team/unqueue", json!({"roomId":id}), true).await), "invalid_params");
    assert_eq!(code(b.request_as("phone", "team/unqueue", json!({"roomId":id,"member":"前端","id":7}), true).await), "invalid_params");
    // Then all of it; the member goes on with what it is doing, and begins nothing more when that is done.
    let none = b.request_as("phone", "team/unqueue", json!({"roomId":id,"member":"前端"}), true).await.unwrap()["room"].clone();
    assert_eq!((&member(&none, "前端")["queued"], &member(&none, "前端")["waiting"], &member(&none, "前端")["status"]), (&json!([]), &json!(0), &json!("running")));
    agent.answers("a1", "turn-1", "一 好了。");
    room_when(&mut events, "前端 free", |room| member(room, "前端")["status"] == "idle").await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(agent.asked("turn/start").len(), 1);
}

#[tokio::test]
async fn a_member_begins_anew_in_a_conversation_of_its_own_and_the_one_it_had_is_put_away() {
    let (_dir, b, codex, _agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let sent = b.request_as("phone", "team/send", send("@后端 出接口"), true).await.unwrap();
    let id = sent["room"]["id"].as_str().unwrap().to_owned();
    let anew = json!({"roomId":id,"member":"后端"});
    assert_eq!(code(b.request_as("phone", "team/reset", anew.clone(), true).await), "rejected", "it is at work");
    assert_eq!(code(b.request_as("phone", "team/reset", json!({"roomId":id,"member":"谁"}), true).await), "not_found");
    codex.answers("c2", "turn-1", "接口有了。");
    room_when(&mut events, "后端 free", |room| member(room, "后端")["status"] == "idle").await;
    let room = b.request_as("phone", "team/reset", anew.clone(), true).await.unwrap()["room"].clone();
    let back = member(&room, "后端");
    assert_eq!((&back["store"], &back["thread"], &back["status"], &back["turns"], &back["error"]), (&json!(""), &json!(""), &json!("idle"), &json!(0), &Value::Null));
    assert_eq!((&back["said"], &back["asked"]["text"]), (&Value::Null, &json!("@后端 出接口")), "what it was asked stays, to be asked of it again");
    assert_eq!(codex.asked("thread/archive"), [json!({"threadId":"c2"})], "its old conversation is put away");
    assert_eq!(room_when(&mut events, "后端 without a conversation", |room| member(room, "后端")["thread"] == "").await["id"], json!(id));
    // One that has no conversation yet begins anew as readily, and nothing is put away for it.
    b.request_as("phone", "team/reset", anew, true).await.unwrap();
    assert_eq!(codex.asked("thread/archive").len(), 1);
    // Asked again, it is begun in a new conversation and told all that was said.
    let sent = b.request_as("phone", "team/send", send("@后端 再加一个 /me"), true).await.unwrap();
    assert_eq!((&member(&sent["room"], "后端")["thread"], &member(&sent["room"], "后端")["status"]), (&json!("c2-2"), &json!("running")));
    let text = codex.begun_in("c2-2")[0].clone();
    assert!(text.contains("User (to 后端): @后端 出接口") && text.ends_with("</pocket-context>\n\n@后端 再加一个 /me"), "{text}");
}

#[tokio::test]
async fn the_lead_is_given_a_turn_to_conclude_once_the_members_it_started_have_finished() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    lead_turn(&b, "lead-1", "把登录做完").await;
    assert!(codex.begun()[0].contains("you are given a turn of your own to check what they did"), "it is told not to wait for them in its own turn");
    codex.answers("c1", "turn-1", "分两块。\n\n@前端 做登录页\n\n@后端 出接口");
    let room = room_when(&mut events, "both begun by the lead", |room| member(room, "前端")["status"] == "running" && member(room, "后端")["status"] == "running").await;
    let chain = member(&room, "前端")["asked"]["chain"].as_str().unwrap().to_owned();
    assert_eq!(member(&room, "后端")["asked"]["chain"], json!(chain), "what one answer asked is one chain");
    assert!(agent.begun()[0].contains(&format!(" chain=\"{chain}\" depth=\"1\">\n")), "{}", agent.begun()[0]);
    // One of them is done: the other is still at work, and the lead waits for it.
    agent.answers("a1", "turn-1", "登录页好了。");
    room_when(&mut events, "前端 free", |room| member(room, "前端")["status"] == "idle").await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(codex.asked("turn/start").len(), 2);
    codex.answers("c2", "turn-2", "接口有了。");
    until("the lead concluding", || codex.asked("turn/start").len() == 3).await;
    let turn = codex.asked("turn/start")[2].clone();
    let input = turn["input"].as_array().unwrap();
    assert_eq!((&turn["threadId"], input.len()), (&json!("c1"), 1), "one text in the lead's own conversation, and nothing of the reader's");
    let text = input[0]["text"].as_str().unwrap();
    let head = format!("<pocket-context kind=\"team\" by=\"team\" member=\"\" intent=\"conclude\" chain=\"{chain}\" from=\"Pocket\" agent=\"pocket\" title=\"Fix the login page\">\nThe members you asked have finished.");
    assert!(text.starts_with(&head), "{text}");
    assert!(text.contains("since your last turn:\n\n\u{300c}前端\u{300d}: 登录页好了。\n\n\u{300c}后端\u{300d}: 接口有了。\n\nCheck what they did"), "{text}");
    assert!(text.ends_with("say what you need.\n</pocket-context>") && !text.contains("you lead it"), "{text}");
    // What it answers there goes on in the same chain: whom it asks again is counted with the rest, and concluded again.
    codex.answers("c1", "turn-3", "还差一点。\n\n@前端 把按钮改成蓝色");
    room_when(&mut events, "前端 asked again by the lead", |room| member(room, "前端")["turn"] == "turn-2").await;
    assert!(agent.begun()[1].contains(&format!(" by=\"lead\" member=\"前端\" from=\"Codex\" agent=\"codex\" title=\"Fix the login page\" chain=\"{chain}\" depth=\"1\">\n")), "{}", agent.begun()[1]);
    agent.answers("a1", "turn-2", "改好了。");
    until("the lead concluding again", || codex.asked("turn/start").len() == 4).await;
    let again = codex.begun()[3].clone();
    assert!(again.contains("\u{300c}前端\u{300d}: 改好了。") && !again.contains("登录页好了"), "it is told what it has not been told: {again}");
    // The turn after it, begun by the reader, has nothing left to be told.
    codex.ends("c1", "turn-4", "completed");
    lead_turn(&b, "lead-2", "好").await;
    assert_eq!(codex.asked("turn/start")[4]["input"], json!([{"type":"text","text":"好"}]));
}

#[tokio::test]
async fn the_lead_sums_up_what_the_reader_asked_of_members_but_not_while_it_is_at_work_with_the_rule_off_or_when_all_is_called_off() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let free = |room: &Value, name: &str, turns: u64| member(room, name)["status"] == "idle" && member(room, name)["turns"] == turns;
    // The reader addressed them: once both are done the lead sums up, told that it was the reader who asked.
    let sent = b.request_as("phone", "team/send", send("@前端 做登录页 @后端 出接口"), true).await.unwrap();
    let id = sent["room"]["id"].as_str().unwrap().to_owned();
    agent.answers("a1", "turn-1", "登录页好了。");
    room_when(&mut events, "前端 free", |room| free(room, "前端", 1)).await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert!(codex.begun_in("c1").is_empty(), "后端 is still at work");
    codex.answers("c2", "turn-1", "接口有了。");
    until("the lead summing up", || codex.begun_in("c1").len() == 1).await;
    let told = codex.begun_in("c1")[0].clone();
    assert!(told.contains(" intent=\"conclude\" ") && told.contains(">\nThe members the user addressed directly have finished. Said in the conversation since your last turn:\n\n\
        User (to 前端, 后端): @前端 做登录页 @后端 出接口\n\n\u{300c}前端\u{300d}: 登录页好了。\n\n\u{300c}后端\u{300d}: 接口有了。\n\nCheck what they did"), "{told}");
    codex.ends("c1", "turn-2", "completed");
    // With the rule off the lead starts a member as before, and is told what it answered ahead of its next turn.
    ruled(&b, json!({"conclude":false})).await;
    lead_turn(&b, "lead-1", "再来").await;
    assert!(codex.begun_in("c1")[1].contains("you lead it") && !codex.begun_in("c1")[1].contains("you are given a turn of your own"));
    codex.answers("c1", "turn-3", "@前端 把按钮改成蓝色");
    room_when(&mut events, "前端 begun by the lead", |room| member(room, "前端")["turn"] == "turn-2").await;
    agent.answers("a1", "turn-2", "改好了。");
    room_when(&mut events, "前端 free again", |room| free(room, "前端", 2)).await;
    // The lead is at work when its member ends: it is told ahead of its next turn.
    ruled(&b, json!({"conclude":true})).await;
    lead_turn(&b, "lead-2", "还有呢").await;
    codex.answers("c1", "turn-4", "@前端 再检查一遍");
    room_when(&mut events, "前端 begun by the lead once more", |room| member(room, "前端")["turn"] == "turn-3").await;
    lead_turn(&b, "lead-3", "顺便问一句").await;
    codex.starts("c1", "turn-5");
    until("the lead at work", || b.teams.held().rooms[0].lead_busy).await;
    agent.answers("a1", "turn-3", "检查过了。");
    room_when(&mut events, "前端 free a third time", |room| free(room, "前端", 3)).await;
    // Everyone stopped at once is the reader calling all of it off: there is nothing to sum up.
    codex.answers("c1", "turn-5", "@后端 再出一个接口");
    room_when(&mut events, "后端 begun by the lead", |room| member(room, "后端")["turn"] == "turn-6").await;
    b.request_as("phone", "team/stop", json!({"roomId":id}), true).await.unwrap();
    codex.ends("c2", "turn-6", "interrupted");
    room_when(&mut events, "后端 stopped", |room| free(room, "后端", 2)).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    let begun = codex.begun_in("c1");
    assert_eq!(begun.iter().filter(|text| text.contains("intent=\"conclude\"")).count(), 1, "{begun:?}");
    assert_eq!(begun.len(), 4, "the one sum-up, and the turns the phone began");
    assert!(begun[2].contains("Said in the conversation since your last turn:\n\n\u{300c}前端\u{300d}: 改好了。"), "{}", begun[2]);
}

#[tokio::test]
async fn a_member_the_reader_stopped_is_told_to_the_lead_which_asks_it_again_only_if_the_reader_lets_it() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    lead_turn(&b, "lead-1", "把登录做完").await;
    codex.answers("c1", "turn-1", "@前端 做登录页\n\n@后端 出接口");
    let room = room_when(&mut events, "both begun by the lead", |room| member(room, "前端")["status"] == "running" && member(room, "后端")["status"] == "running").await;
    let id = room["id"].as_str().unwrap().to_owned();
    // 前端 is stopped at work: the lead waits for 后端, then is told who was stopped and what it was at.
    b.request_as("phone", "team/stop", json!({"roomId":id,"member":"前端"}), true).await.unwrap();
    agent.ends("a1", "turn-1", "interrupted");
    room_when(&mut events, "前端 stopped", |room| member(room, "前端")["status"] == "idle").await;
    tokio::time::sleep(Duration::from_millis(100)).await;
    assert_eq!(codex.begun_in("c1").len(), 1, "后端 is still at work");
    codex.answers("c2", "turn-2", "接口有了。");
    until("the lead concluding", || codex.begun_in("c1").len() == 2).await;
    let told = codex.begun_in("c1")[1].clone();
    assert!(told.contains(">\nThe members you asked have finished. Said in the conversation since your last turn:\n\n\u{300c}后端\u{300d}: 接口有了。\n\n"), "{told}");
    assert!(told.contains("The user stopped, before they answered: \u{300c}前端\u{300d} (asked: @前端 做登录页). Look at what they changed so far.\n\n\
        Do not ask those members again unless the user asks you to.\n\nCheck what they did"), "{told}");
    // Asked again by the lead there, 前端 is held for the reader, and 后端 is asked as before.
    codex.answers("c1", "turn-3", "@前端 接着做登录页\n\n@后端 补上测试");
    let room = room_when(&mut events, "前端 held, 后端 at work", |room| held(room) == 1 && member(room, "后端")["status"] == "running").await;
    assert_eq!((&room["held"][0]["by"], &room["held"][0]["to"], &room["held"][0]["reason"]), (&json!("lead"), &json!("前端"), &json!("stopped")));
    assert_eq!(agent.asked("turn/start").len(), 1);
    // The reader lets it go on.
    let started = b.request_as("phone", "team/held", json!({"roomId":id,"start":true}), true).await.unwrap()["room"].clone();
    assert_eq!(member(&started, "前端")["status"], "running");
    assert!(agent.begun()[1].ends_with("The lead (Codex) asks you:\n@前端 接着做登录页"), "{}", agent.begun()[1]);
}

#[tokio::test]
async fn the_lead_proposes_a_member_that_joins_once_the_reader_lets_it_and_is_asked_what_the_lead_would_have_it_do() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    assert!(b.hello_as("phone", true).await["capabilities"].as_array().unwrap().contains(&json!("team.v3")));
    lead_turn(&b, "lead-1", "需要有人来测").await;
    let told = codex.begun_in("c1")[0].clone();
    assert!(told.contains("not to sub-agents of your own (spawn_agent, Task and the like)"), "{told}");
    assert!(told.contains("`::team-member{name=\"测试\" agent=\"claude\" brief=\"its part\" task=\"what to ask it first\"}`, where `agent` is one of: codex (Codex), ") && told.contains("claude (Claude Code)"), "{told}");
    codex.answers("c1", "turn-1", "加一个测试员吧。\n\n::team-member{name=\"测试\" agent=\"claude\" brief=\"跑测试\" task=\"把登录测一遍\"}\n\
        ::team-member{name=\"文档\" agent=\"nobody-here\" brief=\"写文档\"}\n::team-member{name=\"前端\" agent=\"codex\"}");
    let room = room_when(&mut events, "the member proposed", |room| room["proposed"].as_array().is_some_and(|listed| !listed.is_empty())).await;
    let proposed = room["proposed"].as_array().unwrap();
    assert_eq!(proposed.len(), 1, "an agent that is not here, and a member the team has, are not proposed: {proposed:?}");
    assert_eq!((&proposed[0]["name"], &proposed[0]["agent"], &proposed[0]["agentName"], &proposed[0]["brief"], &proposed[0]["task"]),
        (&json!("测试"), &json!("claude"), &json!("Claude Code"), &json!("跑测试"), &json!("把登录测一遍")));
    let (id, proposal) = (room["id"].as_str().unwrap().to_owned(), proposed[0]["id"].clone());
    assert!(agent.asked("thread/start").is_empty(), "nothing is begun before the reader decides");
    // Only a phone lets one join, as it was proposed or changed; the computer's own window may turn one down.
    let join = json!({"roomId":id,"id":proposal,"accept":true,"role":{"name":"测试","agent":"claude","model":"haiku","brief":"跑测试"}});
    assert_eq!(code(b.team_local("team/proposal", &join).await), "unsupported");
    assert_eq!(code(b.request_as("phone", "team/proposal", json!({"roomId":id,"id":"gone","accept":true}), true).await), "not_found");
    assert_eq!(code(b.request_as("phone", "team/proposal", json!({"roomId":id,"id":proposal,"accept":true,"role":{"name":"测 试","agent":"claude"}}), true).await), "invalid_params");
    assert_eq!(code(b.request_as("phone", "team/proposal", json!({"roomId":id,"id":proposal}), true).await), "invalid_params");
    let joined = b.request_as("phone", "team/proposal", join, true).await.unwrap()["room"].clone();
    assert_eq!(joined["proposed"], json!([]));
    let tester = member(&joined, "测试");
    assert_eq!((&tester["model"], &tester["status"], &tester["asked"]["by"], &tester["asked"]["text"]), (&json!("haiku"), &json!("running"), &json!("lead"), &json!("把登录测一遍")));
    assert!(agent.begun()[0].ends_with("The lead (Codex) asks you:\n把登录测一遍") && agent.asked("turn/start")[0]["model"] == "haiku", "{}", agent.begun()[0]);
    // What it answers is the lead's to sum up, as what the lead asked.
    agent.answers("a1", "turn-1", "测过了，都通过。");
    until("the lead concluding", || codex.begun_in("c1").len() == 2).await;
    let summed = codex.begun_in("c1")[1].clone();
    assert!(summed.contains("The members you asked have finished.") && summed.contains("\u{300c}测试\u{300d}: 测过了，都通过。"), "{summed}");
    // What the lead proposes is forgotten when the reader next speaks to it; the lead is told then of the member that joined.
    codex.answers("c1", "turn-2", "::team-member{name=\"文档\" agent=\"codex\" brief=\"写文档\"}");
    let room = room_when(&mut events, "another proposed", |room| room["proposed"].as_array().is_some_and(|listed| listed.len() == 1)).await;
    assert_eq!(room["proposed"][0]["agentName"], "Codex");
    lead_turn(&b, "lead-2", "先不用").await;
    room_when(&mut events, "forgotten when the reader spoke to the lead", |room| room["proposed"] == json!([])).await;
    assert!(codex.begun_in("c1")[2].contains("- \u{300c}测试\u{300d} (Claude Code): 跑测试"), "{}", codex.begun_in("c1")[2]);
    // Turned down, from the computer's own window.
    codex.answers("c1", "turn-3", "::team-member{name=\"文档\" agent=\"codex\"}");
    let room = room_when(&mut events, "proposed again", |room| room["proposed"].as_array().is_some_and(|listed| listed.len() == 1)).await;
    let down = b.team_local("team/proposal", &json!({"roomId":id,"id":room["proposed"][0]["id"],"accept":false})).await.unwrap()["room"].clone();
    assert_eq!((&down["proposed"], down["members"].as_array().unwrap().len()), (&json!([]), 3));
}

#[tokio::test]
async fn a_room_says_what_each_member_was_asked_what_it_answered_and_how_long_it_has_been_at_it() {
    let (_dir, b, _codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let sent = b.request_as("phone", "team/send", send(&format!("@前端 {}", "很".repeat(400))), true).await.unwrap();
    let front = member(&sent["room"], "前端");
    let asked = &front["asked"];
    assert_eq!((&asked["id"], &asked["by"], &asked["intent"]), (&sent["dispatch"], &json!("user"), &Value::Null));
    let text = asked["text"].as_str().unwrap();
    assert!(text.chars().count() == 280 && text.starts_with("@前端 很") && text.ends_with('\u{2026}'), "the head of what was asked, without what Pocket put ahead: {text}");
    // Moments are said in milliseconds: a clock on the phone counts up from them.
    assert!(asked["at"].as_u64().is_some_and(|at| at > 1_000_000_000_000) && asked["chain"].as_str().is_some_and(|chain| !chain.is_empty()));
    assert!(front["startedAt"].as_u64().is_some_and(|at| at >= asked["at"].as_u64().unwrap()));
    assert_eq!((&front["said"], &front["turns"], &front["queued"], &member(&sent["room"], "后端")["asked"]), (&Value::Null, &json!(0), &json!([]), &Value::Null));
    // It answers, and asks 后端: its answer is kept in brief, its turn counted, and 后端 is asked by it in the same chain.
    agent.answers("a1", "turn-1", &format!("好了。{}\n\n@后端 出接口", "长".repeat(500)));
    let room = room_when(&mut events, "后端 begun by 前端", |room| member(room, "后端")["status"] == "running").await;
    let (front, back) = (member(&room, "前端"), member(&room, "后端"));
    let said = front["said"]["text"].as_str().unwrap();
    assert!(said.chars().count() == 400 && said.starts_with("好了。长") && said.ends_with('\u{2026}') && front["said"]["at"].as_u64().is_some_and(|at| at > 1_000_000_000_000), "{said}");
    assert_eq!((&front["turns"], &front["startedAt"], &front["status"], &front["asked"]["id"]), (&json!(1), &Value::Null, &json!("idle"), &sent["dispatch"]));
    assert_eq!((&back["asked"]["by"], &back["asked"]["text"], &back["asked"]["chain"], &back["turns"]), (&json!("前端"), &json!("@后端 出接口"), &asked["chain"], &json!(0)));
    assert!(back["startedAt"].as_u64().is_some() && back["asked"]["id"] != sent["dispatch"]);
    // What waits for one at work is said too, by whom and in brief.
    let more = b.request_as("phone", "team/send", send(&format!("@后端 {}", "多".repeat(300))), true).await.unwrap();
    let queued = &member(&more["room"], "后端")["queued"];
    assert_eq!((&queued[0]["id"], &queued[0]["by"], queued[0]["text"].as_str().unwrap().chars().count(), &member(&more["room"], "后端")["waiting"]), (&more["dispatch"], &json!("user"), 200, &json!(1)));
    // Kept for the helper that starts next, which knows of nothing being started.
    let kept = Teams::open(&b.state_dir).list()["rooms"][0].clone();
    assert_eq!((&member(&kept, "前端")["said"], &member(&kept, "后端")["asked"], &member(&kept, "后端")["queued"]), (&front["said"], &back["asked"], queued));
}

#[tokio::test]
async fn the_computers_own_window_starts_nothing_and_begins_no_member_anew() {
    let (_dir, b, _codex, agent, _) = team().await;
    let id = b.team_local("team/list", &json!({})).await.unwrap()["rooms"][0]["id"].as_str().unwrap().to_owned();
    let about = json!({"roomId":id,"member":"前端"});
    for (method, asked) in [("team/held", json!({"roomId":id,"start":true})), ("team/retry", about.clone()), ("team/reset", about.clone()),
        ("team/save", json!({"runtimeId":"codex-cli","threadId":"c1","members":[]})), ("team/send", send("@前端 x"))] {
        assert_eq!(code(b.team_local(method, &asked).await), "unsupported", "{method}");
    }
    // It may forget what waits and what was not started, and has to say that forgetting is what it asks.
    assert_eq!(b.team_local("team/held", &json!({"roomId":id,"start":false})).await.unwrap()["room"]["held"], json!([]));
    assert_eq!(b.team_local("team/unqueue", &about).await.unwrap()["room"]["id"], json!(id));
    assert_eq!(code(b.team_local("team/held", &json!({"roomId":id})).await), "invalid_params");
    assert_eq!(code(b.team_local("team/held", &json!({"roomId":"none","start":false})).await), "not_found");
    assert!(agent.asked("turn/start").is_empty() && agent.asked("thread/start").is_empty());
    // A connection that is not told of other agents is told of none of this.
    for method in ["team/retry", "team/unqueue", "team/reset", "team/held", "team/proposal"] {
        assert_eq!(code(b.request("phone", method, json!({"roomId":id,"member":"前端"})).await), "unsupported", "{method}");
    }
}

#[tokio::test]
async fn how_deep_work_is_passed_on_is_the_rooms_own_rule_and_the_reader_lets_it_go_on() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    let id = ruled(&b, json!({"depth":1})).await["id"].as_str().unwrap().to_owned();
    b.request_as("phone", "team/send", send("@前端 开始吧"), true).await.unwrap();
    agent.answers("a1", "turn-1", "@后端 一");
    room_when(&mut events, "后端 begun by 前端", |room| member(room, "后端")["turn"] == "turn-1").await;
    codex.answers("c2", "turn-1", "@前端 二");
    let room = room_when(&mut events, "the chain stopped one step on", |room| room["notice"] == "chain_limit").await;
    assert_eq!((&room["held"][0]["by"], &room["held"][0]["to"], &room["held"][0]["reason"], held(&room)), (&json!("后端"), &json!("前端"), &json!("chain_limit"), 1));
    assert_eq!(agent.asked("turn/start").len(), 1);
    // The reader lets it go on: it is started as work of its own, and there is nothing left to say of what was not.
    let started = b.request_as("phone", "team/held", json!({"roomId":id,"start":true}), true).await.unwrap()["room"].clone();
    assert_eq!((&started["notice"], held(&started), &member(&started, "前端")["turn"]), (&Value::Null, 0, &json!("turn-2")));
    assert!(agent.begun()[1].ends_with("\u{300c}后端\u{300d} asks you:\n@前端 二") && agent.begun()[1].contains(" depth=\"1\">\n"), "{}", agent.begun()[1]);
}

#[tokio::test]
async fn the_lead_is_told_which_of_its_members_ended_without_an_answer_and_concludes_nothing_where_none_answered() {
    let (_dir, b, codex, agent, _) = team().await;
    let mut events = b.notifications.subscribe();
    lead_turn(&b, "lead-1", "把登录做完").await;
    codex.answers("c1", "turn-1", "@前端 做登录页\n\n@后端 出接口");
    room_when(&mut events, "both begun by the lead", |room| member(room, "前端")["status"] == "running" && member(room, "后端")["status"] == "running").await;
    codex.ends("c2", "turn-2", "failed");
    room_when(&mut events, "后端 failed", |room| member(room, "后端")["status"] == "failed").await;
    agent.answers("a1", "turn-1", "登录页好了。");
    until("the lead concluding", || codex.asked("turn/start").len() == 3).await;
    let told = codex.begun()[2].clone();
    assert!(told.contains("\u{300c}前端\u{300d}: 登录页好了。\n\nEnded without an answer: \u{300c}后端\u{300d}.\n\nCheck what they did"), "{told}");
    // It asks the one that failed again, which fails again: no one answered, and there is nothing to conclude.
    codex.answers("c1", "turn-3", "@后端 再试一次");
    room_when(&mut events, "后端 begun again", |room| member(room, "后端")["turn"] == "turn-4").await;
    codex.ends("c2", "turn-4", "failed");
    room_when(&mut events, "后端 failed again", |room| member(room, "后端")["status"] == "failed" && member(room, "后端")["turns"] == 2).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(codex.asked("turn/start").len(), 4);
}

#[tokio::test]
async fn the_sessions_an_agent_keeps_are_listed_with_where_each_stands_here_and_one_is_brought_in() {
    let (_dir, b, _codex, agent, _) = team().await;
    assert!(b.hello_as("phone", true).await["capabilities"].as_array().unwrap().contains(&json!("agents.history.import")));
    b.request_as("phone", "team/send", send("@前端 开始"), true).await.unwrap();
    let listed = b.request_as("phone", "agents/history/list", json!({"agent":"claude","cwd":"C:/work"}), true).await.unwrap();
    assert_eq!(agent.asked("thread/import/list"), [json!({"cwd":"C:/work"})]);
    let rows = listed["data"].as_array().unwrap();
    assert_eq!((&rows[0]["sessionId"], &rows[0]["threadId"], rows[0].get("member")), (&json!("cli-1"), &Value::Null, None), "{listed}");
    assert_eq!((&rows[1]["threadId"], &rows[1]["team"], &rows[1]["member"]), (&json!("a1"), &json!("Fix the login page"), &json!("前端")), "{listed}");
    assert_eq!((&listed["agent"], &listed["nextCursor"]), (&json!("claude"), &json!("offset:50")));
    for bad in [json!({"agent":"Not An Id"}), json!({"agent":"claude","cursor":5}), json!({"agent":"claude","more":1}), json!({})] {
        assert_eq!(code(b.request_as("phone", "agents/history/list", bad.clone(), true).await), "invalid_params", "{bad}");
    }
    // Brought in, as the agent's adapter makes it a conversation; what it is told is only what identifies the session.
    let asked = json!({"agent":"claude","sessionId":"cli-1","cwd":"C:/work","title":"Fix the build","updatedAt":5});
    let imported = b.request_as("phone", "agents/history/import", asked, true).await.unwrap();
    assert_eq!(agent.asked("thread/import"), [json!({"sessionId":"cli-1","cwd":"C:/work","title":"Fix the build","updatedAt":5})]);
    assert_eq!((&imported["threadId"], &imported["imported"], &imported["thread"]["name"]), (&json!("imp-1"), &json!(true), &json!("Fix the build")));
    for bad in [json!({"agent":"claude","cwd":"C:/work"}), json!({"agent":"claude","sessionId":"x","cwd":"C:/work","updatedAt":-1}), json!({"agent":"claude","sessionId":"x\n","cwd":"C:/work"})] {
        assert_eq!(code(b.request_as("phone", "agents/history/import", bad.clone(), true).await), "invalid_params", "{bad}");
    }
    // The computer's own window asks the same; a connection that is not told of other agents is told of none of it.
    assert_eq!(b.history_local("agents/history/list", &json!({"agent":"claude"})).await.unwrap()["data"].as_array().unwrap().len(), 2);
    assert_eq!(code(b.request("phone", "agents/history/list", json!({"agent":"claude"})).await), "unsupported");
    // An adapter that knows nothing of it is asked again once its Host could be started anew; one that still does not
    // keeps no sessions that can be brought in.
    // (Here no Host can be started anew, there being no adapter beside the tests: the one there is is all there is.)
    assert_eq!(code(b.request_as("phone", "agents/history/list", json!({"agent":"claude","cwd":"C:/old"}), true).await), "unsupported");
    assert_eq!(agent.asked("thread/import/list").iter().filter(|asked| asked["cwd"] == "C:/old").count(), 1);
    // It is told which agents there are to look through: those installed here, whichever they are on this computer.
    let agents = b.history_local("agents/history/agents", &json!({})).await.unwrap();
    assert!(agents["data"].as_array().unwrap().iter().all(|row| row["installed"] == true && row["id"].is_string()), "{agents}");
    assert_eq!(code(b.history_local("agents/history/agents", &json!({"refresh":true})).await), "invalid_params");
    assert_eq!(code(b.history_local("agents/history/nothing", &json!({})).await), "unsupported");
}
