use super::*;
use rusqlite::Connection;
use serde_json::json;

fn home() -> tempfile::TempDir {
    let d = tempfile::tempdir().unwrap();
    Connection::open(d.path().join("state_5.sqlite")).unwrap().execute_batch(
        "CREATE TABLE threads(id TEXT PRIMARY KEY,source TEXT,title TEXT,preview TEXT,cwd TEXT,updated_at INTEGER,archived INTEGER,rollout_path TEXT,history_mode TEXT,first_user_message TEXT);",
    ).unwrap();
    Connection::open(d.path().join("thread_history_1.sqlite")).unwrap().execute_batch(
        "CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,created_at_ms INTEGER,item_json TEXT,item_type TEXT NOT NULL DEFAULT '');",
    ).unwrap();
    d
}
fn conversation(d: &Path, id: &str, updated: i64, archived: bool, path: &str, mode: &str) {
    Connection::open(d.join("state_5.sqlite")).unwrap().execute(
        "INSERT INTO threads VALUES(?1,'cli',?2,'preview','D:/project',?3,?4,?5,?6,'')",
        params![id, format!("Title of {id}"), updated, archived, path, mode],
    ).unwrap();
}
fn say(d: &Path, thread: &str, turn: &str, ordinal: i64, item: Value) {
    Connection::open(d.join("thread_history_1.sqlite")).unwrap().execute(
        "INSERT INTO thread_items VALUES(?1,?2,?3,?4,?5,?6,?7)",
        params![thread, turn, item["id"].as_str().unwrap(), ordinal, 1000 + ordinal, item.to_string(), item["type"].as_str().unwrap()],
    ).unwrap();
}
fn user(id: &str, text: &str) -> Value {
    json!({"id":id,"type":"userMessage","content":[{"type":"text","text":text}]})
}
fn agent(id: &str, text: &str) -> Value {
    json!({"id":id,"type":"agentMessage","text":text,"phase":"final_answer"})
}
fn bounded(d: &Path, p: Value, budget: Duration, bytes: u64) -> Value {
    let stop = AtomicBool::new(false);
    search(d, &p, &Bounds { deadline: Instant::now() + budget, thread_bytes: bytes, stop: &stop }).unwrap()
}
fn find(d: &Path, p: Value) -> Value {
    bounded(d, p, Duration::from_secs(60), THREAD_BYTES)
}
fn marked(hit: &Value) -> String {
    let (start, end) = (hit["start"].as_u64().unwrap() as usize, hit["end"].as_u64().unwrap() as usize);
    hit["snippet"].as_str().unwrap().chars().skip(start).take(end - start).collect()
}
fn ids(reply: &Value) -> Vec<&str> {
    reply["data"].as_array().unwrap().iter().map(|row| row["id"].as_str().unwrap()).collect()
}

#[test]
fn finds_user_and_assistant_text_newest_conversation_first() {
    let d = home();
    conversation(d.path(), "old", 5, false, "", "paginated");
    conversation(d.path(), "new", 9, false, "", "paginated");
    conversation(d.path(), "silent", 7, false, "", "paginated");
    say(d.path(), "old", "t1", 1, user("u1", "Where is the Deploy script kept?"));
    say(d.path(), "new", "t1", 1, user("u1", "please look at something else"));
    say(d.path(), "new", "t2", 2, agent("a2", "The deploy script lives in scripts/release."));
    say(d.path(), "silent", "t1", 1, agent("a1", "nothing to see"));
    let before = std::fs::read(d.path().join("thread_history_1.sqlite")).unwrap();
    let reply = find(d.path(), json!({"query":"  deploy SCRIPT "}));
    assert_eq!(ids(&reply), ["new", "old"]);
    assert_eq!(reply["truncated"], false);
    assert!(reply["nextCursor"].is_null());
    let new = &reply["data"][0];
    assert_eq!(new["name"], "Title of new");
    assert_eq!(new["cwd"], "D:/project");
    assert_eq!(new["updatedAt"], 9);
    assert_eq!(new["archived"], false);
    assert_eq!(new["hitCount"], 1);
    let hit = &new["hits"][0];
    assert_eq!(hit["role"], "assistant");
    assert_eq!(hit["turnId"], "t2");
    assert_eq!(hit["itemId"], "a2");
    assert_eq!(hit["at"], 1002);
    assert_eq!(marked(hit), "deploy script");
    let old = &reply["data"][1]["hits"][0];
    assert_eq!(old["role"], "user");
    assert_eq!(marked(old), "Deploy script");
    assert_eq!(std::fs::read(d.path().join("thread_history_1.sqlite")).unwrap(), before);
}

#[test]
fn snippets_are_cut_on_characters_and_carry_the_place_of_the_match() {
    let d = home();
    conversation(d.path(), "cjk", 3, false, "", "paginated");
    let lead = "前情提要。".repeat(30);
    let tail = "后面还有很多很多内容。".repeat(30);
    say(d.path(), "cjk", "t1", 1, agent("a1", &format!("{lead}\n\n这里把搜索功能\t做完了，{tail}")));
    say(d.path(), "cjk", "t2", 2, user("u2", "😀😀 搜索功能 好了吗"));
    let reply = find(d.path(), json!({"query":"搜索功能"}));
    let hits = reply["data"][0]["hits"].as_array().unwrap();
    assert_eq!(reply["data"][0]["hitCount"], 2);
    // The newest message of a conversation comes first.
    assert_eq!(hits[0]["itemId"], "u2");
    assert_eq!(hits[0]["snippet"], "😀😀 搜索功能 好了吗");
    assert_eq!(hits[0]["start"], 3);
    assert_eq!(hits[0]["end"], 7);
    let long = &hits[1];
    assert_eq!(marked(long), "搜索功能");
    let snippet = long["snippet"].as_str().unwrap();
    assert!(snippet.starts_with('…') && snippet.ends_with('…'), "{snippet}");
    assert!(snippet.contains("这里把搜索功能 做完了"), "{snippet}");
    assert!(!snippet.contains('\n') && !snippet.contains('\t'));
    let length = snippet.chars().count();
    assert!((100..=126).contains(&length), "{length}");
}

#[test]
fn ascii_letters_fold_and_everything_else_is_matched_as_written() {
    let d = home();
    conversation(d.path(), "t", 1, false, "", "paginated");
    say(d.path(), "t", "t1", 1, user("u1", "Résumé of the RELEASE notes"));
    assert_eq!(ids(&find(d.path(), json!({"query":"release NOTES"}))), ["t"]);
    assert_eq!(ids(&find(d.path(), json!({"query":"RéSUMé"}))), ["t"]);
    assert_eq!(ids(&find(d.path(), json!({"query":"RÉSUMÉ"}))), Vec::<&str>::new());
}

#[test]
fn tool_output_reasoning_pictures_and_generated_context_are_not_searched() {
    let d = home();
    conversation(d.path(), "t", 1, false, "", "paginated");
    say(d.path(), "t", "t1", 1, json!({"id":"c1","type":"commandExecution","command":"grep needle","aggregatedOutput":"needle in a haystack"}));
    say(d.path(), "t", "t1", 2, json!({"id":"r1","type":"reasoning","summary":["thinking about the needle"]}));
    say(d.path(), "t", "t1", 3, json!({"id":"u1","type":"userMessage","content":[{"type":"image","url":"data:image/png;base64,needleneedle"},{"type":"localImage","path":"C:/needle.png"}]}));
    say(d.path(), "t", "t1", 4, user("u2", "<environment_context><cwd>/needle</cwd></environment_context>"));
    assert!(find(d.path(), json!({"query":"needle"}))["data"].as_array().unwrap().is_empty());
    say(d.path(), "t", "t1", 5, agent("a1", "Found the needle."));
    let reply = find(d.path(), json!({"query":"needle"}));
    assert_eq!(reply["data"][0]["hitCount"], 1);
    assert_eq!(reply["data"][0]["hits"][0]["itemId"], "a1");
}

#[test]
fn a_database_without_item_types_is_read_by_each_item_s_own_type() {
    let d = home();
    Connection::open(d.path().join("thread_history_1.sqlite")).unwrap().execute_batch(
        "DROP TABLE thread_items; CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,item_json TEXT);",
    ).unwrap();
    conversation(d.path(), "t", 1, false, "", "paginated");
    let history = Connection::open(d.path().join("thread_history_1.sqlite")).unwrap();
    for (ordinal, item) in [json!({"id":"c1","type":"commandExecution","aggregatedOutput":"marker"}), agent("a1", "the marker is here")].iter().enumerate() {
        history.execute("INSERT INTO thread_items VALUES('t','t1',?1,?2,?3)", params![item["id"].as_str().unwrap(), ordinal as i64, item.to_string()]).unwrap();
    }
    let reply = find(d.path(), json!({"query":"marker"}));
    assert_eq!(reply["data"][0]["hitCount"], 1);
    assert_eq!(reply["data"][0]["hits"][0]["itemId"], "a1");
    assert!(reply["data"][0]["hits"][0].get("at").is_none());
}

#[test]
fn a_conversation_keeps_three_hits_and_counts_the_rest() {
    let d = home();
    conversation(d.path(), "t", 1, false, "", "paginated");
    for n in 1..=5 {
        say(d.path(), "t", &format!("t{n}"), n, agent(&format!("a{n}"), &format!("answer {n} mentions pocket twice: pocket")));
    }
    let row = &find(d.path(), json!({"query":"pocket"}))["data"][0];
    assert_eq!(row["hitCount"], 5);
    let hits: Vec<_> = row["hits"].as_array().unwrap().iter().map(|hit| hit["itemId"].as_str().unwrap()).collect();
    assert_eq!(hits, ["a5", "a4", "a3"]);
}

#[test]
fn archived_conversations_are_searched_only_when_asked_for() {
    let d = home();
    conversation(d.path(), "live", 2, false, "", "paginated");
    conversation(d.path(), "kept", 1, true, "", "paginated");
    say(d.path(), "live", "t1", 1, user("u1", "shared words"));
    say(d.path(), "kept", "t1", 1, user("u1", "shared words"));
    assert_eq!(ids(&find(d.path(), json!({"query":"shared"}))), ["live"]);
    let archived = find(d.path(), json!({"query":"shared","archived":true}));
    assert_eq!(ids(&archived), ["kept"]);
    assert_eq!(archived["data"][0]["archived"], true);
}

#[test]
fn pages_follow_a_cursor_bound_to_the_query() {
    let d = home();
    for n in 1..=5 {
        let id = format!("c{n}");
        conversation(d.path(), &id, n, false, "", "paginated");
        say(d.path(), &id, "t1", 1, user("u1", if n == 3 { "nothing" } else { "paging word" }));
    }
    let first = find(d.path(), json!({"query":"paging","limit":2}));
    assert_eq!(ids(&first), ["c5", "c4"]);
    assert_eq!(first["truncated"], false);
    let second = find(d.path(), json!({"query":"paging","limit":2,"cursor":first["nextCursor"]}));
    assert_eq!(ids(&second), ["c2", "c1"]);
    assert!(second["nextCursor"].is_null());
    let stop = AtomicBool::new(false);
    let bounds = Bounds { deadline: Instant::now() + Duration::from_secs(60), thread_bytes: THREAD_BYTES, stop: &stop };
    assert!(search(d.path(), &json!({"query":"other","cursor":first["nextCursor"]}), &bounds).is_err());
    assert!(search(d.path(), &json!({"query":"paging","archived":true,"cursor":first["nextCursor"]}), &bounds).is_err());
    assert!(search(d.path(), &json!({"query":"p"}), &bounds).is_err());
    assert!(search(d.path(), &json!({"query":"p".repeat(201)}), &bounds).is_err());
    assert!(search(d.path(), &json!({"query":"字".repeat(200)}), &bounds).is_ok());
}

#[test]
fn a_spent_budget_answers_with_what_it_has_and_where_to_go_on() {
    let d = home();
    for n in 1..=3 {
        let id = format!("c{n}");
        conversation(d.path(), &id, n, false, "", "paginated");
        say(d.path(), &id, "t1", 1, user("u1", "budget word"));
    }
    let none = bounded(d.path(), json!({"query":"budget"}), Duration::ZERO, THREAD_BYTES);
    assert!(none["data"].as_array().unwrap().is_empty());
    assert_eq!(none["truncated"], true);
    let rest = find(d.path(), json!({"query":"budget","cursor":none["nextCursor"]}));
    assert_eq!(ids(&rest), ["c3", "c2", "c1"]);
    assert_eq!(rest["truncated"], false);
    assert!(rest["nextCursor"].is_null());
    // A search another one has replaced stops the same way.
    let stop = AtomicBool::new(true);
    let replaced = search(d.path(), &json!({"query":"budget"}), &Bounds { deadline: Instant::now() + Duration::from_secs(60), thread_bytes: THREAD_BYTES, stop: &stop }).unwrap();
    assert_eq!(replaced["truncated"], true);
    assert!(replaced["nextCursor"].is_string());
}

#[test]
fn a_long_conversation_is_read_a_stretch_at_a_time() {
    let d = home();
    conversation(d.path(), "long", 2, false, "", "paginated");
    conversation(d.path(), "short", 1, false, "", "paginated");
    for n in 1..=6 {
        say(d.path(), "long", &format!("t{n}"), n, agent(&format!("a{n}"), &format!("stretch word {n} {}", "x".repeat(200))));
    }
    say(d.path(), "short", "t1", 1, user("u1", "stretch word"));
    let mut cursor = Value::Null;
    let (mut found, mut rounds, mut conversations) = (Vec::new(), 0, Vec::new());
    loop {
        let reply = bounded(d.path(), json!({"query":"stretch word","cursor":cursor}), Duration::from_secs(60), 600);
        rounds += 1;
        for row in reply["data"].as_array().unwrap() {
            conversations.push(row["id"].as_str().unwrap().to_owned());
            found.extend(row["hits"].as_array().unwrap().iter().map(|hit| hit["itemId"].as_str().unwrap().to_owned()));
        }
        if reply["nextCursor"].is_null() {
            assert_eq!(reply["truncated"], false);
            break;
        }
        assert_eq!(reply["truncated"], true);
        cursor = reply["nextCursor"].clone();
        assert!(rounds < 10);
    }
    assert!(rounds > 1);
    assert_eq!(found, ["a6", "a5", "a4", "a3", "a2", "a1", "u1"]);
    assert_eq!(conversations.last().unwrap(), "short");
}

fn rollout_lines(thread: &str) -> Vec<Value> {
    vec![
        json!({"type":"session_meta","payload":{"id":thread}}),
        json!({"type":"turn_context","payload":{"turn_id":"turn-a","cwd":"/project"}}),
        json!({"timestamp":"2026-11-23T00:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context><cwd>/legacy</cwd></environment_context>"}]}}),
        json!({"timestamp":"2026-11-23T00:00:02Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Find the legacy token"},{"type":"input_image","image_url":"data:image/png;base64,legacy"}]}}),
        json!({"type":"response_item","payload":{"type":"function_call_output","call_id":"c","output":"legacy legacy legacy"}}),
        json!({"type":"response_item","payload":{"type":"reasoning","summary":[{"text":"legacy thoughts"}]}}),
        json!({"type":"event_msg","payload":{"type":"task_started","turn_id":"turn-b"}}),
        json!({"type":"response_item","payload":{"type":"message","id":"msg-9","role":"assistant","content":[{"type":"output_text","text":"The LEGACY token is in the vault."}]}}),
    ]
}
fn write_rollout(d: &Path, name: &str, lines: &[Value]) -> String {
    let sessions = d.join("sessions");
    std::fs::create_dir_all(&sessions).unwrap();
    let path = sessions.join(name);
    std::fs::write(&path, lines.iter().map(Value::to_string).collect::<Vec<_>>().join("\n") + "\n").unwrap();
    path.to_str().unwrap().to_owned()
}

#[test]
fn a_rollout_without_projected_history_is_read_the_way_the_legacy_reader_names_it() {
    let d = home();
    let path = write_rollout(d.path(), "legacy.jsonl", &rollout_lines("legacy"));
    conversation(d.path(), "legacy", 1, false, &path, "legacy");
    let source = std::fs::read(&path).unwrap();
    let reply = find(d.path(), json!({"query":"legacy"}));
    let row = &reply["data"][0];
    assert_eq!(row["hitCount"], 2);
    let hits = row["hits"].as_array().unwrap();
    assert_eq!(hits[0]["role"], "assistant");
    assert_eq!(hits[0]["turnId"], "turn-b");
    assert_eq!(hits[0]["itemId"], "msg-9");
    assert_eq!(marked(&hits[0]), "LEGACY");
    assert_eq!(hits[1]["role"], "user");
    assert_eq!(hits[1]["turnId"], "turn-a");
    assert_eq!(hits[1]["snippet"], "Find the legacy token");
    assert_eq!(hits[1]["at"], 1795392002000i64);
    // The same position the reader of this rollout gives the message.
    let turns = legacy::read(d.path(), "legacy", &path).unwrap();
    assert_eq!(turns[0]["items"][1]["id"], hits[1]["itemId"]);
    assert_eq!(std::fs::read(&path).unwrap(), source);
}

#[test]
fn a_large_rollout_is_read_from_its_end_in_bounded_stretches() {
    let d = home();
    let mut lines = rollout_lines("big");
    for n in 0..40 {
        lines.push(json!({"type":"response_item","payload":{"type":"message","id":format!("m{n}"),"role":"assistant","content":[{"type":"output_text","text":format!("filler {n} {}", "y".repeat(120))}]}}));
    }
    lines.push(json!({"type":"response_item","payload":{"type":"message","id":"last","role":"assistant","content":[{"type":"output_text","text":"the legacy end"}]}}));
    let path = write_rollout(d.path(), "big.jsonl", &lines);
    conversation(d.path(), "big", 1, false, &path, "legacy");
    let first = bounded(d.path(), json!({"query":"legacy"}), Duration::from_secs(60), 2048);
    assert_eq!(first["truncated"], true);
    assert_eq!(first["data"][0]["hits"][0]["itemId"], "last");
    let mut cursor = first["nextCursor"].clone();
    let mut found = vec!["last".to_owned()];
    for _ in 0..20 {
        if cursor.is_null() {
            break;
        }
        let reply = bounded(d.path(), json!({"query":"legacy","cursor":cursor}), Duration::from_secs(60), 2048);
        for row in reply["data"].as_array().unwrap() {
            found.extend(row["hits"].as_array().unwrap().iter().map(|hit| hit["itemId"].as_str().unwrap_or("?").to_owned()));
        }
        cursor = reply["nextCursor"].clone();
    }
    assert!(cursor.is_null());
    assert_eq!(found.len(), 3);
    assert_eq!(found[1], "msg-9");
}

#[test]
fn unreadable_storage_is_passed_over_and_the_rest_is_still_found() {
    let d = home();
    let good = write_rollout(d.path(), "good.jsonl", &rollout_lines("good"));
    let foreign = write_rollout(d.path(), "foreign.jsonl", &rollout_lines("someone-else"));
    let sessions = d.path().join("sessions");
    std::fs::write(sessions.join("broken.jsonl"), b"{not json at all\n\xff\xfe legacy\n").unwrap();
    let outside = tempfile::tempdir().unwrap();
    let stray = write_rollout(outside.path(), "stray.jsonl", &rollout_lines("stray"));
    conversation(d.path(), "broken", 6, false, sessions.join("broken.jsonl").to_str().unwrap(), "legacy");
    conversation(d.path(), "foreign", 5, false, &foreign, "legacy");
    conversation(d.path(), "stray", 4, false, &stray, "legacy");
    conversation(d.path(), "missing", 3, false, sessions.join("gone.jsonl").to_str().unwrap(), "legacy");
    conversation(d.path(), "good", 2, false, &good, "legacy");
    conversation(d.path(), "rows", 1, false, "", "paginated");
    let history = Connection::open(d.path().join("thread_history_1.sqlite")).unwrap();
    history.execute("INSERT INTO thread_items VALUES('rows','t1','bad',1,1,'{\"type\":\"agentMessage\",\"text\":\"legacy',  'agentMessage')", []).unwrap();
    drop(history);
    say(d.path(), "rows", "t1", 2, agent("a2", "legacy rows survive"));
    let reply = find(d.path(), json!({"query":"legacy"}));
    assert_eq!(ids(&reply), ["good", "rows"]);
    assert_eq!(reply["skipped"], 3);
    assert_eq!(reply["truncated"], false);
    // A history database that cannot be opened leaves the rollouts readable.
    std::fs::write(d.path().join("thread_history_1.sqlite"), b"not a database").unwrap();
    assert_eq!(ids(&find(d.path(), json!({"query":"legacy"}))), ["good"]);
    std::fs::remove_file(d.path().join("thread_history_1.sqlite")).unwrap();
    assert_eq!(ids(&find(d.path(), json!({"query":"legacy"}))), ["good"]);
    // Without its index a profile has nothing to search, and says so.
    std::fs::write(d.path().join("state_5.sqlite"), b"not a database").unwrap();
    let stop = AtomicBool::new(false);
    assert!(search(d.path(), &json!({"query":"legacy"}), &Bounds { deadline: Instant::now() + Duration::from_secs(60), thread_bytes: THREAD_BYTES, stop: &stop }).is_err());
}

#[test]
fn a_reverted_conversation_is_found_under_the_rollout_its_file_names() {
    let d = home();
    let owner = "01a1c7fb-7bda-7a71-a782-a020229c9574";
    let child = "01a1c7fb-7bda-7a71-a782-a020229c9575";
    let path = d.path().join("sessions").join(format!("rollout-2026-11-23T00-00-00-{owner}_{child}.jsonl"));
    conversation(d.path(), owner, 1, false, path.to_str().unwrap(), "paginated");
    say(d.path(), child, "t1", 7, agent("a7", "kept after the revert"));
    say(d.path(), owner, "t0", 3, agent("a3", "revert of an older rollout"));
    let reply = find(d.path(), json!({"query":"revert"}));
    assert_eq!(ids(&reply), [owner]);
    assert_eq!(reply["data"][0]["hitCount"], 1);
    assert_eq!(reply["data"][0]["hits"][0]["itemId"], "a7");
}

/// How long a real profile takes, round by round. Counts and times only; nothing of what was found is printed.
/// `POCKET_SEARCH_HOME=<CODEX_HOME> POCKET_SEARCH_QUERY=<words> cargo test -p pocket-agent --lib real_profile_search_timing -- --ignored --nocapture`
#[test]
#[ignore]
fn real_profile_search_timing() {
    let (Ok(home), Ok(query)) = (std::env::var("POCKET_SEARCH_HOME"), std::env::var("POCKET_SEARCH_QUERY")) else {
        return;
    };
    let mut cursor = Value::Null;
    for round in 1..=200 {
        let started = Instant::now();
        let reply = bounded(Path::new(&home), json!({"query":query,"limit":100,"cursor":cursor}), BUDGET, THREAD_BYTES);
        let rows = reply["data"].as_array().unwrap();
        println!(
            "round {round}: {} ms, {} conversations, {} messages, truncated {}, skipped {}",
            started.elapsed().as_millis(),
            rows.len(),
            rows.iter().map(|row| row["hitCount"].as_u64().unwrap()).sum::<u64>(),
            reply["truncated"],
            reply["skipped"]
        );
        cursor = reply["nextCursor"].clone();
        if cursor.is_null() {
            break;
        }
    }
}

/// Where the time of a real profile goes: the lineage of each conversation, the look for its rows, the read itself.
/// `POCKET_SEARCH_HOME=<CODEX_HOME> POCKET_SEARCH_QUERY=<words> cargo test -p pocket-agent --lib real_profile_search_stages -- --ignored --nocapture`
#[test]
#[ignore]
fn real_profile_search_stages() {
    let (Ok(home), Ok(query)) = (std::env::var("POCKET_SEARCH_HOME"), std::env::var("POCKET_SEARCH_QUERY")) else {
        return;
    };
    let home = Path::new(&home);
    let db = open(home, "state_5.sqlite").unwrap();
    let history = History::open(home).unwrap();
    // The same read through the rows' columns, on a connection of its own, to compare what each takes from the file.
    let columns = History { peek: false, ..History::open(home).unwrap() };
    let misses = |history: &History| {
        let (mut now, mut most) = (0, 0);
        unsafe { rusqlite::ffi::sqlite3_db_status(history.db.handle(), rusqlite::ffi::SQLITE_DBSTATUS_CACHE_MISS, &mut now, &mut most, 0) };
        now
    };
    let (mut column_time, mut column_messages) = (Duration::ZERO, 0);
    let ids = db.prepare("SELECT id FROM threads WHERE archived=0 AND source IN ('cli','vscode','appServer','unknown','desktop') ORDER BY updated_at DESC").unwrap()
        .query_map([], |r| r.get::<_, String>(0)).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap();
    let stop = AtomicBool::new(false);
    let bounds = Bounds { deadline: Instant::now() + Duration::from_secs(600), thread_bytes: THREAD_BYTES, stop: &stop };
    let (mut meta_time, mut lineage_time, mut holds_time, mut read_time, mut file_time) = (Duration::ZERO, Duration::ZERO, Duration::ZERO, Duration::ZERO, Duration::ZERO);
    let (mut projected_threads, mut file_threads, mut messages) = (0, 0, 0);
    let mut slowest = Vec::new();
    for id in &ids {
        let at = Instant::now();
        let meta = metadata(&db, id).unwrap();
        meta_time += at.elapsed();
        let path = meta["path"].as_str().unwrap_or("");
        let at = Instant::now();
        let segments = if meta["historyMode"] == "paginated" {
            lineage::resolve(home, &db, id, path).unwrap_or_else(|_| vec![lineage::own(id, path)])
        } else {
            vec![lineage::Segment { id: id.clone(), start: 0, end: i64::MAX }]
        };
        lineage_time += at.elapsed();
        let at = Instant::now();
        let holds = history.holds(&segments).unwrap();
        holds_time += at.elapsed();
        let at = Instant::now();
        if holds {
            projected_threads += 1;
            messages += projected(&history, &segments, &query.to_ascii_lowercase(), i64::MAX, &bounds).map_or(0, |found| found.count);
            read_time += at.elapsed();
            slowest.push((at.elapsed().as_millis(), id.chars().take(8).collect::<String>()));
            let at = Instant::now();
            column_messages += projected(&columns, &segments, &query.to_ascii_lowercase(), i64::MAX, &bounds).map_or(0, |found| found.count);
            column_time += at.elapsed();
        } else {
            file_threads += 1;
            messages += rollout(home, id, path, &query.to_ascii_lowercase(), None, &bounds).map_or(0, |found| found.count);
            file_time += at.elapsed();
        }
    }
    slowest.sort();
    slowest.reverse();
    println!("{} conversations: {projected_threads} projected, {file_threads} by rollout, {messages} matching messages", ids.len());
    println!("metadata {} ms, lineage {} ms, rows? {} ms, projected read {} ms, rollout read {} ms",
        meta_time.as_millis(), lineage_time.as_millis(), holds_time.as_millis(), read_time.as_millis(), file_time.as_millis());
    println!("slowest projected reads: {:?}", &slowest[..slowest.len().min(8)]);
    println!("pages taken from the file: {} by first bytes, {} by columns ({} ms, {column_messages} messages)",
        misses(&history), misses(&columns), column_time.as_millis());
}

#[test]
fn rows_written_type_first_are_told_apart_without_reading_tool_output() {
    let d = home();
    conversation(d.path(), "t", 1, false, "", "paginated");
    let history = Connection::open(d.path().join("thread_history_1.sqlite")).unwrap();
    let output = "marker ".repeat(400_000);
    assert!(output.len() as u64 > ITEM_BYTES);
    let rows = [
        format!(r#"{{"type":"commandExecution","id":"c1","aggregatedOutput":"{output}"}}"#),
        r#"{"type":"agentMessage","id":"a2","text":"The marker is set."}"#.to_owned(),
        r#"{"type":"userMessage","id":"u3","content":[{"type":"text","text":"Set the MARKER please"}]}"#.to_owned(),
        r#"{"type":"reasoning","id":"r4","summary":["marker"]}"#.to_owned(),
    ];
    for (ordinal, row) in rows.iter().enumerate() {
        // The type column is left empty: the row itself says what it is.
        history.execute("INSERT INTO thread_items VALUES('t','t1',?1,?2,?2,?3,'')", params![format!("row{ordinal}"), ordinal as i64, row]).unwrap();
    }
    history.execute("INSERT INTO thread_items VALUES('t','t1','null',9,9,NULL,'')", []).unwrap();
    let row = &find(d.path(), json!({"query":"marker"}))["data"][0];
    assert_eq!(row["hitCount"], 2);
    let hits: Vec<_> = row["hits"].as_array().unwrap().iter().map(|hit| (hit["role"].as_str().unwrap(), hit["itemId"].as_str().unwrap())).collect();
    assert_eq!(hits, [("user", "u3"), ("assistant", "a2")]);
}

#[test]
fn a_table_without_rows_to_open_is_read_through_its_columns() {
    let d = home();
    Connection::open(d.path().join("thread_history_1.sqlite")).unwrap().execute_batch(
        "DROP TABLE thread_items; CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_id TEXT,rollout_ordinal INTEGER,created_at_ms INTEGER,item_json TEXT,item_type TEXT NOT NULL DEFAULT '',PRIMARY KEY(thread_id,turn_id,item_id)) WITHOUT ROWID;",
    ).unwrap();
    conversation(d.path(), "t", 1, false, "", "paginated");
    say(d.path(), "t", "t1", 1, json!({"id":"c1","type":"commandExecution","aggregatedOutput":"column word"}));
    say(d.path(), "t", "t1", 2, user("u2", "the column word"));
    say(d.path(), "t", "t2", 3, agent("a3", "Column Word found"));
    let row = &find(d.path(), json!({"query":"column word"}))["data"][0];
    assert_eq!(row["hitCount"], 2);
    assert_eq!(row["hits"][0]["itemId"], "a3");
    assert_eq!(row["hits"][0]["at"], 1003);
    assert_eq!(row["hits"][1]["itemId"], "u2");
    let part = bounded(d.path(), json!({"query":"column word"}), Duration::from_secs(60), 1);
    assert_eq!(part["truncated"], true);
    assert_eq!(part["data"][0]["hitCount"], 1);
}
