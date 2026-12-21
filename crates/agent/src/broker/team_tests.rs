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
}
impl Live {
    fn asked(&self, method: &str) -> Vec<Value> {
        self.asked.lock().unwrap().iter().filter(|request| request["method"] == method).map(|request| request["params"].clone()).collect()
    }
    /// The words each turn was begun with, in the order they were begun.
    fn begun(&self) -> Vec<String> {
        self.asked("turn/start").iter().map(|turn| turn["input"].as_array().unwrap().iter().filter_map(|item| item["text"].as_str()).collect::<Vec<_>>().join("")).collect()
    }
    /// `turn` of `thread` ends, having answered `text`.
    fn answers(&self, thread: &str, turn: &str, text: &str) {
        self.say.send(json!({"method":"item/completed","params":{"threadId":thread,"turnId":turn,"item":{"type":"agentMessage","id":format!("m-{turn}"),"text":text}}})).unwrap();
        self.ends(thread, turn, "completed");
    }
    fn ends(&self, thread: &str, turn: &str, status: &str) {
        self.say.send(json!({"method":"turn/completed","params":{"threadId":thread,"turn":{"id":turn,"status":status}}})).unwrap();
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
            let refused = (matches!(request["method"].as_str(), Some("thread/resume" | "turn/start"))
                && gone.lock().unwrap().iter().any(|thread| request["params"]["threadId"] == thread.as_str()))
                || (request["method"] == "thread/resume" && unsaid.iter().any(|thread| request["params"]["threadId"] == thread.as_str()));
            if refused {
                native.send(json!({"id":request["id"],"error":{"code":-32600,"message":"no rollout found for thread id"}})).await;
                continue;
            }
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
    Live { asked, say, lost, passing }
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
fn member<'a>(room: &'a Value, name: &str) -> &'a Value {
    room["members"].as_array().unwrap().iter().find(|member| member["name"] == name).unwrap_or_else(|| panic!("no member {name} in {room}"))
}
/// A conversation of Codex's (`c1`, in which something was said) with 前端 played by Claude Code and 后端 by Codex.
async fn team() -> (tempfile::TempDir, Arc<Broker>, Live, Live, String) {
    let (dir, b) = fixture().await;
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
async fn a_reader_addresses_members_in_one_conversation_and_each_works_in_a_conversation_of_its_own() {
    let (_dir, b) = fixture().await;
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
    assert_eq!(room["members"][0], json!({"name":"前端","agent":"claude","agentName":"Claude Code","model":null,"brief":"web/ only","store":"","thread":"","status":"idle","turn":null,"error":null,"waiting":0}));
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
    let head = format!("<pocket-context kind=\"team\" dispatch=\"{}\" by=\"user\" member=\"前端\" from=\"User\" agent=\"user\" title=\"Fix the login page\">\nYou are \u{300c}前端\u{300d}, one member of a team", sent["dispatch"].as_str().unwrap());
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
    let turns = codex.asked("turn/start");
    assert_eq!(turns.iter().map(|turn| turn["threadId"].clone()).collect::<Vec<_>>(), [json!("c2"), json!("c2"), json!("c2-2")]);
    let text = codex.begun()[2].clone();
    assert!(text.contains("User (to 后端): @后端 出接口") && text.ends_with("</pocket-context>\n\n@后端 再加一个 /me"), "{text}");
    assert!(!codex.begun()[1].contains("User (to 后端): @后端 出接口"), "in its own conversation it had been told that already");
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
    let (_dir, b) = fixture().await;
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
