//! Opt-in offline timing against a frozen history, without native processes or a phone.
use super::*;
use std::{fs, time::Instant};

fn compression_timing(source: &str, stage: &str, iteration: usize, reply: &Value) {
    use std::io::Write;
    let raw = serde_json::to_vec(reply).unwrap();
    if raw.len() > crate::chunks::MAX_REPLY_BYTES {
        assert!(crate::chunks::ReplyChunks::with_zlib(reply, true).is_err());
        println!("zlib_timing source={source} stage={stage} iteration={iteration} rawBytes={} capacityExceeded=true", raw.len());
        return;
    }
    let at = Instant::now();
    let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
    encoder.write_all(&raw).unwrap();
    let compressed = encoder.finish().unwrap();
    let zlib_time = at.elapsed();
    let at = Instant::now();
    let selected = crate::chunks::ReplyChunks::with_zlib(reply, true).unwrap();
    let prepare_time = at.elapsed();
    assert_eq!(selected.accounted_bytes(), raw.len());
    println!("zlib_timing source={source} stage={stage} iteration={iteration} rawBytes={} compressedBytes={} selectedBytes={} zlibMicros={} prepareMicros={}",
        raw.len(), compressed.len(), selected.bytes(), zlib_time.as_micros(), prepare_time.as_micros());
}

#[test]
#[ignore = "Set POCKET_FROZEN_HISTORY_HOME to an isolated copied history; prints timings and sizes only"]
fn frozen_history_projection_timing() {
    let source = PathBuf::from(std::env::var_os("POCKET_FROZEN_HISTORY_HOME").expect("frozen home required"));
    let source_path = PathBuf::from(std::env::var_os("POCKET_FROZEN_ROLLOUT").expect("frozen rollout required"));
    assert!(source_path.starts_with(&source));
    let db = rusqlite::Connection::open_with_flags(source.join("thread_history_1.sqlite"),
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
    let thread: String = db.query_row("SELECT thread_id FROM thread_turns LIMIT 1", [], |r| r.get(0)).unwrap();
    let mut query = db.prepare("SELECT turn_id FROM thread_turns WHERE thread_id=? ORDER BY rollout_ordinal DESC LIMIT 8").unwrap();
    let ids = query.query_map([&thread], |r| r.get::<_, String>(0)).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap();
    let mut turns = Vec::new();
    for id in ids {
        let mut items = db.prepare("SELECT item_json FROM thread_items WHERE thread_id=? AND turn_id=? ORDER BY rollout_ordinal").unwrap();
        let items = items.query_map([&thread, &id], |r| r.get::<_, String>(0)).unwrap()
            .map(|r| serde_json::from_str::<Value>(&r.unwrap()).unwrap()).collect::<Vec<_>>();
        turns.push(json!({"id":id,"items":items}));
    }
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    fs::create_dir_all(home.join("sessions")).unwrap();
    let path = home.join("sessions/frozen.jsonl");
    fs::copy(&source_path, &path).unwrap();
    let store = storage::config_store(&home).unwrap();
    let media = crate::media::MediaStore::new(root.path().join("media")).unwrap();
    let page = json!({"data":turns,"nextCursor":null});
    println!("frozen_timing rolloutBytes={} pageBytes={} turns={}", fs::metadata(&path).unwrap().len(), serde_json::to_vec(&page).unwrap().len(), page["data"].as_array().unwrap().len());
    let mut history = MediaHistoryCache::default();
    let mut metadata_times = Vec::new();
    let mut projection_times = Vec::new();
    for iteration in 0..3 {
        let at = Instant::now();
        let evidence = crate::media::history_media::question_records(&path, &thread).unwrap();
        println!("frozen_timing iteration={iteration} questionScanMicros={} evidenceRecords={}", at.elapsed().as_micros(), evidence.len());
        let mut trimmed = page.clone();
        let at = Instant::now();
        trim_history_outputs(&mut trimmed);
        println!("frozen_timing iteration={iteration} snapshotTrimMicros={}", at.elapsed().as_micros());
        let at = Instant::now();
        let projected = media.project(&trimmed, "fixture", "connection", &thread);
        println!("frozen_timing iteration={iteration} mediaOnlyMicros={} bytes={}", at.elapsed().as_micros(), serde_json::to_vec(&projected).unwrap().len());
        let at = Instant::now();
        let metadata = history.project(&media, &json!({"thread":{"id":thread,"path":path,"turns":[]}}),
            "thread/read", "fixture", "connection", &thread, "", &home, &store, &[], None).unwrap();
        metadata_times.push(at.elapsed());
        println!("frozen_timing iteration={iteration} metadataMicros={}", metadata_times.last().unwrap().as_micros());
        assert_eq!(metadata["thread"]["id"], thread);
        let at = Instant::now();
        let projected = history.project(&media, &trimmed, "thread/turns/list", "fixture", "connection", &thread, "", &home, &store, &[], None).unwrap();
        projection_times.push(at.elapsed());
        println!("frozen_timing iteration={iteration} fullProjectionMicros={} projectedBytes={}", projection_times.last().unwrap().as_micros(), serde_json::to_vec(&projected).unwrap().len());
        let at = Instant::now();
        let reply = crate::session::reply(json!("fixture"), Ok(projected));
        let chunks = crate::chunks::ReplyChunks::new(&reply).unwrap();
        println!("frozen_timing iteration={iteration} chunkEncodeMicros={} replyBytes={}", at.elapsed().as_micros(), chunks.bytes());
    }
    // Explicit local budgets only: shared CI runners should not have wall-clock assertions.
    for (name, mut times) in [("POCKET_METADATA_BUDGET_MS", metadata_times), ("POCKET_PROJECTION_BUDGET_MS", projection_times)] {
        if let Ok(limit) = std::env::var(name) {
            times.sort();
            assert!(times[1] <= Duration::from_millis(limit.parse().unwrap()), "{name} exceeded: {:?}", times[1]);
        }
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "Offline large-snapshot latency probe; no native child, service or phone"]
async fn large_snapshot_followed_by_event_and_ping_timing() {
    let (_dir, broker) = super::tests::fixture().await;
    let _peer = super::tests::peer(&broker, "fixture", "desktop").await;
    let connection = broker.state.lock().await.runtimes["fixture"].connection_id.clone();
    let mut notifications = broker.subscribe();
    for bytes in [18_732_433, 64 * 1024 * 1024] {
        let value = json!({"thread":{"id":"history","turns":[{"id":"turn","items":[{
            "id":"command","type":"commandExecution","aggregatedOutput":"x".repeat(bytes)
        }]}]}});
        let (reply, received) = tokio::sync::oneshot::channel();
        let at = Instant::now();
        broker.native_events.send(NativeEvent::Snapshot {
            runtime_id:"fixture".into(), connection_id:connection.clone(), value, reply
        }).await.unwrap();
        broker.native_events.send(NativeEvent::Message {
            runtime_id:"fixture".into(), connection_id:connection.clone(), value:json!({
                "method":"item/agentMessage/delta","params":{"threadId":"history","turnId":"turn","itemId":"message","delta":"next"}
            })
        }).await.unwrap();
        let pings = async {
            let mut longest = Duration::ZERO;
            for _ in 0..20 {
                let started = Instant::now();
                assert_eq!(broker.request("phone", "ping", json!({})).await.unwrap()["ok"], true);
                longest = longest.max(started.elapsed());
                tokio::time::sleep(Duration::from_millis(1)).await;
            }
            longest
        };
        let work = async {
            let result = received.await.unwrap().unwrap();
            let snapshot = at.elapsed();
            assert_eq!(result["thread"]["turns"][0]["items"][0]["aggregatedOutput"].as_str().unwrap().len(), HISTORY_OUTPUT_TAIL);
            loop {
                let event = notifications.recv().await.unwrap();
                if event["method"] == "codex/event" && event["params"]["event"]["method"] == "item/agentMessage/delta" {break;}
            }
            (snapshot, at.elapsed())
        };
        let (ping, (snapshot, event)) = tokio::time::timeout(Duration::from_secs(5), async {tokio::join!(pings, work)}).await.unwrap();
        println!("snapshot_timing bytes={bytes} snapshotMicros={} followingEventMicros={} maxPingMicros={}", snapshot.as_micros(), event.as_micros(), ping.as_micros());
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
#[ignore = "Set POCKET_NATIVE_CAPTURE to an isolated native capture; uses loopback test peers only"]
async fn captured_native_reads_and_control_timing() {
    use futures_util::StreamExt;
    let capture = PathBuf::from(std::env::var_os("POCKET_NATIVE_CAPTURE").expect("isolated capture required"));
    let home = capture.join("home");
    let load = |name: &str| serde_json::from_slice::<Value>(&fs::read(capture.join(name)).unwrap()).unwrap();
    let metadata = load("loaded-metadata.json");
    let page8 = load("loaded-page8.json");
    let page30 = load("loaded-page30.json");
    let thread = metadata["thread"]["id"].as_str().unwrap().to_owned();
    let (_dir, broker) = super::tests::fixture().await;
    let mut native = super::tests::peer(&broker, "fixture", "desktop").await;
    let connection = {
        let mut state = broker.state.lock().await;
        let runtime = state.runtimes.get_mut("fixture").unwrap();
        runtime.config_home = home.clone();
        runtime.store = storage::config_store(&home).unwrap();
        for method in ["thread/queue/list", "thread/goal/get"] {
            runtime.capabilities.0.insert(method.into(), ["threadId".into()].into_iter().collect());
        }
        runtime.connection_id.clone()
    };
    for iteration in 0..3 {
        for (stage, expected, data) in [("metadata", "thread/read", metadata.clone()),
            ("page8", "thread/turns/list", page8.clone()), ("page30", "thread/turns/list", page30.clone())] {
            compression_timing("native", stage, iteration, &crate::session::reply(json!("probe"), Ok(data.clone())));
            let mut notifications = broker.subscribe();
            let mut tasks = FuturesUnordered::new();
            let mut methods = vec![expected];
            if stage == "metadata" { methods.extend(["thread/queue/list", "thread/goal/get"]); }
            for method in &methods {
                let method = *method;
                let broker = broker.clone();
                let params = if method == "thread/read" { json!({"threadId":thread,"includeTurns":false}) }
                    else if method == "thread/turns/list" {json!({"threadId":thread,"limit":if stage=="page30"{30}else{8},"itemsView":"full","sortDirection":"desc"})}
                    else {json!({"threadId":thread})};
                tasks.push(tokio::spawn(async move {
                    let at = Instant::now();
                    let result = broker.request("phone", "codex/request", json!({"runtimeId":"fixture","method":method,"params":params})).await.unwrap();
                    (method, at.elapsed(), result)
                }));
            }
            let event_at = Instant::now();
            let respond = async {
                for _ in 0..methods.len() {
                    let request = native.recv().await;
                    let result = if request["method"] == expected {data.clone()}
                        else if request["method"] == "thread/queue/list" {json!({"data":[]})}
                        else {assert_eq!(request["method"], "thread/goal/get"); json!({"goal":null})};
                    native.reply(&request, result).await;
                }
                native.send(json!({"method":"item/agentMessage/delta","params":{"threadId":thread,"turnId":"probe-turn","itemId":"probe-item","delta":"tick"}})).await;
            };
            let observe = async {
                let mut ticker = tokio::time::interval(Duration::from_millis(5));
                let mut max_ping = Duration::ZERO;
                let mut event = None;
                let mut replies = Vec::new();
                while !tasks.is_empty() || event.is_none() {
                    tokio::select! {
                        Some(result) = tasks.next(), if !tasks.is_empty() => {replies.push(result.unwrap());},
                        received = notifications.recv(), if event.is_none() => {
                            let received = received.unwrap();
                            if received["params"]["event"]["method"] == "item/agentMessage/delta" {event=Some(event_at.elapsed());}
                        },
                        _ = ticker.tick() => {
                            let at = Instant::now();
                            assert_eq!(broker.request("phone", "ping", json!({})).await.unwrap()["ok"],true);
                            max_ping=max_ping.max(at.elapsed());
                        }
                    }
                }
                for (method, elapsed, result) in replies {
                    let reply = crate::session::reply(json!("probe"),Ok(result));
                    let at = Instant::now();
                    let encoded = crate::chunks::ReplyChunks::new(&reply);
                    let encode_time = at.elapsed();
                    let (bytes, too_large) = match encoded {
                        Ok(encoded) => (encoded.bytes(), false),
                        Err(_) => {
                            let bytes=serde_json::to_vec(&reply).unwrap().len();
                            assert!(bytes>crate::chunks::MAX_REPLY_BYTES);
                            (bytes, true)
                        }
                    };
                    println!("captured_timing iteration={iteration} stage={stage} method={method} brokerMicros={} encodeMicros={} replyBytes={} mobileCapacityExceeded={too_large} followingEventMicros={} maxPingMicros={}",
                        elapsed.as_micros(),encode_time.as_micros(),bytes,event.unwrap().as_micros(),max_ping.as_micros());
                    compression_timing("broker", stage, iteration, &reply);
                }
            };
            tokio::time::timeout(Duration::from_secs(15), async {tokio::join!(respond,observe)}).await.unwrap();
            assert_eq!(broker.state.lock().await.runtimes["fixture"].connection_id, connection);
        }
    }
}

/// One real page, as `codex app-server` answered it (`.local/v2/capture.py` writes the file), projected the way
/// a phone's read is. The profile is only read; media goes to a temporary directory.
#[test]
#[ignore = "Set POCKET_CAPTURED_PAGE to a captured {thread,page} and POCKET_CAPTURED_HOME to its Codex home; prints timings only"]
fn captured_page_projection_timing() {
    let captured: Value = serde_json::from_slice(&fs::read(std::env::var_os("POCKET_CAPTURED_PAGE").expect("captured page required")).unwrap()).unwrap();
    let home = PathBuf::from(std::env::var_os("POCKET_CAPTURED_HOME").expect("captured home required"));
    let thread = captured["thread"]["id"].as_str().unwrap().to_owned();
    let store = storage::config_store(&home).unwrap();
    let root = tempfile::tempdir().unwrap();
    let media = crate::media::MediaStore::new(root.path().join("media")).unwrap();
    let page = captured["page"].clone();
    let mut roots = vec![home.join("generated_images")];
    // The helper's own state directory, when the page has pictures a phone sent through it.
    if let Some(state) = std::env::var_os("POCKET_CAPTURED_STATE") { roots.extend(image_roots(std::path::Path::new(&state))); }
    if let Some(cwd) = captured["thread"]["cwd"].as_str() { roots.push(PathBuf::from(cwd)); }
    println!("captured_timing pageBytes={} turns={}", serde_json::to_vec(&page).unwrap().len(), page["data"].as_array().unwrap().len());
    let mut history = MediaHistoryCache::default();
    for iteration in 0..4 {
        let at = Instant::now();
        history.project(&media, &json!({"thread":captured["thread"]}), "thread/read", "fixture", "connection", &thread, "", &home, &store, &roots, None).unwrap();
        let metadata = at.elapsed();
        let at = Instant::now();
        let projected = history.project(&media, &page, "thread/turns/list", "fixture", "connection", &thread, "", &home, &store, &roots, None).unwrap();
        let total = at.elapsed();
        let stages = history.stages.iter().map(|(name, taken)| format!("{name}={}", taken.as_micros())).collect::<Vec<_>>().join(" ");
        let mut states = BTreeMap::new();
        fn count(value: &Value, states: &mut BTreeMap<String, usize>) {
            match value {
                Value::Object(fields) => {
                    if fields.contains_key("mediaId") || fields.get("type").is_some_and(|kind| kind == "image") {
                        *states.entry(fields.get("status").and_then(Value::as_str).unwrap_or("none").to_owned()).or_default() += 1;
                    }
                    fields.values().for_each(|value| count(value, states));
                }
                Value::Array(values) => values.iter().for_each(|value| count(value, states)),
                _ => {}
            }
        }
        count(&projected, &mut states);
        println!("captured_timing iteration={iteration} metadataMicros={} projectionMicros={} {stages} projectedBytes={} images={states:?}",
            metadata.as_micros(), total.as_micros(), serde_json::to_vec(&projected).unwrap().len());
    }
}
