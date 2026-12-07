use super::*;
use base64::{Engine, engine::general_purpose::STANDARD};
use flate2::{Compression, write::ZlibEncoder};
use std::{io::Write, time::Duration};

const CHUNKED: &str = "transport.chunkedReplies.v1";
const ZLIB: &str = "transport.zlibReplies.v1";
fn chunks(id: &Value) -> Vec<Value> {
    let raw = serde_json::to_vec(&json!({"id":id,"result":{"text":"界🚀".repeat(20_000)}})).unwrap();
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::none());
    encoder.write_all(&raw).unwrap(); let compressed = encoder.finish().unwrap();
    compressed.chunks(16384).enumerate().map(|(sequence, bytes)| json!({"method":"pocket/replyChunk","params":{
        "replyId":id,"sequence":sequence,"encoding":"zlib","decodedBytes":raw.len(),
        "totalBytes":compressed.len(),"data":STANDARD.encode(bytes)
    }})).collect()
}

#[test]
fn negotiated_zlib_allows_control_and_events_between_chunks() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(async {
            let hello: Value = read_json(&mut stream).await.unwrap().unwrap();
            let caps = hello["params"]["capabilities"].as_array().unwrap();
            assert!(caps.contains(&json!(CHUNKED))); assert!(caps.contains(&json!(ZLIB)));
            write_json(&mut stream, &json!({"id":hello["id"],"result":{"capabilities":[CHUNKED,ZLIB]}})).await.unwrap();
            let request: Value = read_json(&mut stream).await.unwrap().unwrap();
            let frames = chunks(&request["id"]); assert!(frames.len() > 2);
            write_json(&mut stream, &frames[0]).await.unwrap();
            write_json(&mut stream, &json!({"method":"events/changed","params":{"sequence":1}})).await.unwrap();
            let ping: Value = read_json(&mut stream).await.unwrap().unwrap();
            assert_eq!(ping["method"], "ping");
            write_json(&mut stream, &json!({"id":ping["id"],"result":{"ok":true}})).await.unwrap();
            for frame in &frames[1..] { write_json(&mut stream, frame).await.unwrap(); }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }));
    });
    let client = PocketClient::new(); client.connect(config).unwrap();
    client.request("hello".into(), "{}".into(), None, 5000).unwrap();
    let read_client = client.clone();
    let read = thread::spawn(move || read_client.request("threads/list".into(), "{}".into(), None, 5000));
    let event: Value = serde_json::from_str(&client.next_event(5000).unwrap().unwrap()).unwrap();
    assert_eq!(event["params"]["sequence"], 1);
    assert_eq!(serde_json::from_str::<Value>(&client.request("ping".into(), "{}".into(), None, 5000).unwrap()).unwrap()["ok"], true);
    assert_eq!(serde_json::from_str::<Value>(&read.join().unwrap().unwrap()).unwrap()["text"], "界🚀".repeat(20_000));
    client.disconnect(); peer.join().unwrap();
}

#[test]
fn new_client_keeps_complete_replies_from_old_helper() {
    for caps in [json!([]), json!([CHUNKED])] {
        let (config, peer) = peer(move |mut stream| {
            tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(async {
                let hello: Value = read_json(&mut stream).await.unwrap().unwrap();
                assert!(hello["params"]["capabilities"].as_array().unwrap().contains(&json!(ZLIB)));
                write_json(&mut stream, &json!({"id":hello["id"],"result":{"capabilities":caps}})).await.unwrap();
                let read: Value = read_json(&mut stream).await.unwrap().unwrap();
                write_json(&mut stream, &json!({"id":read["id"],"result":{"text":"old helper"}})).await.unwrap();
                tokio::time::sleep(Duration::from_millis(100)).await;
            }));
        });
        let client = PocketClient::new(); client.connect(config).unwrap();
        client.request("hello".into(), "{}".into(), None, 5000).unwrap();
        assert_eq!(serde_json::from_str::<Value>(&client.request("threads/list".into(), "{}".into(), None, 5000).unwrap()).unwrap()["text"], "old helper");
        client.disconnect(); peer.join().unwrap();
    }
}

#[test]
fn unnegotiated_compression_fails_connection() {
    for caps in [json!([]), json!([CHUNKED]), json!([ZLIB])] {
        let (config, peer) = peer(move |mut stream| {
            tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(async {
                let hello: Value = read_json(&mut stream).await.unwrap().unwrap();
                write_json(&mut stream, &json!({"id":hello["id"],"result":{"capabilities":caps}})).await.unwrap();
                let read: Value = read_json(&mut stream).await.unwrap().unwrap();
                let _ = write_json(&mut stream, &chunks(&read["id"])[0]).await;
                tokio::time::sleep(Duration::from_millis(100)).await;
            }));
        });
        let client = PocketClient::new(); client.connect(config).unwrap();
        client.request("hello".into(), "{}".into(), None, 5000).unwrap();
        assert!(matches!(client.request("threads/list".into(), "{}".into(), None, 5000), Err(PocketWireError::Protocol { .. })));
        assert_eq!(client.active_route_kind(), None); peer.join().unwrap();
    }
}

#[test]
fn timed_out_compressed_reply_is_discarded_and_next_request_succeeds() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(async {
            let hello: Value = read_json(&mut stream).await.unwrap().unwrap();
            write_json(&mut stream, &json!({"id":hello["id"],"result":{"capabilities":[CHUNKED,ZLIB]}})).await.unwrap();
            let request: Value = read_json(&mut stream).await.unwrap().unwrap();
            let frames = chunks(&request["id"]);
            write_json(&mut stream, &frames[0]).await.unwrap();
            // The next request arrives only after the first caller has timed out.
            let ping: Value = read_json(&mut stream).await.unwrap().unwrap();
            assert_eq!(ping["method"], "ping");
            for frame in &frames[1..] { write_json(&mut stream, frame).await.unwrap(); }
            write_json(&mut stream, &json!({"id":ping["id"],"result":{"ok":true}})).await.unwrap();
            tokio::time::sleep(Duration::from_millis(100)).await;
        }));
    });
    let client = PocketClient::new(); client.connect(config).unwrap();
    client.request("hello".into(), "{}".into(), None, 5000).unwrap();
    assert!(matches!(client.request("threads/list".into(), "{}".into(), None, 30),
        Err(PocketWireError::Transport{code}) if code == "timeout"));
    assert_eq!(serde_json::from_str::<Value>(&client.request("ping".into(), "{}".into(), None, 5000).unwrap()).unwrap()["ok"], true);
    client.disconnect(); peer.join().unwrap();
}
