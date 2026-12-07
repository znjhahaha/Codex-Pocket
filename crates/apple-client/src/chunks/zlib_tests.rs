use super::*;
use base64::engine::general_purpose::STANDARD;
use flate2::{Compression, write::ZlibEncoder};
use serde_json::json;
use std::io::Write;

fn expected() -> HashSet<String> { HashSet::from(["one".into()]) }
fn receiver() -> Chunks { let mut c = Chunks::default(); c.set_zlib(true); c }
fn encode(bytes: &[u8], compression: Compression) -> Vec<u8> {
    let mut encoder = ZlibEncoder::new(Vec::new(), compression);
    encoder.write_all(bytes).unwrap(); encoder.finish().unwrap()
}
fn frames(id: &str, bytes: &[u8], decoded: Option<usize>) -> Vec<Value> {
    bytes.chunks(BLOCK).enumerate().map(|(n, data)| {
        let mut value = json!({"method":METHOD,"params":{"replyId":id,"sequence":n,"totalBytes":bytes.len(),"data":STANDARD.encode(data)}});
        if let Some(decoded) = decoded { value["params"]["encoding"] = json!("zlib"); value["params"]["decodedBytes"] = json!(decoded); }
        value
    }).collect()
}
fn receive(c: &mut Chunks, frames: &[Value], expected: &HashSet<String>) -> Result<Option<Value>> {
    let mut reply = None;
    for frame in frames { let next = c.accept(frame, expected)?; assert!(reply.is_none()); reply = next; }
    Ok(reply)
}
fn raw(text: &str) -> Vec<u8> { serde_json::to_vec(&json!({"id":"one","result":{"text":text}})).unwrap() }

#[test]
fn actual_rust_sender_fixture_is_lossless() {
    let fixture: Value = serde_json::from_str(include_str!("../../../../android/wire/src/test/resources/rust-zlib-reply.json")).unwrap();
    let expected = HashSet::from([fixture["reply"]["id"].as_str().unwrap().to_owned()]);
    let mut c = receiver();
    assert_eq!(receive(&mut c, fixture["frames"].as_array().unwrap(), &expected).unwrap(), Some(fixture["reply"].clone()));
    assert_eq!(c.reserved, 0); assert!(c.items.is_empty());
}

#[test]
fn compressed_utf8_split_across_chunks_and_plain_compatibility() {
    let text = "界🚀".repeat(40_000);
    let bytes = raw(&text);
    let data = encode(&bytes, Compression::none());
    let chunks = frames("one", &data, Some(bytes.len()));
    assert!(chunks.len() > 2);
    assert_eq!(receive(&mut receiver(), &chunks, &expected()).unwrap().unwrap()["result"]["text"], text);
    for mut c in [Chunks::default(), receiver()] {
        assert_eq!(receive(&mut c, &frames("one", &bytes, None), &expected()).unwrap().unwrap()["result"]["text"], text);
    }
}

#[test]
fn encoding_requires_negotiation_and_consistent_complete_headers() {
    let bytes = raw(&"x".repeat(BLOCK * 3));
    let data = encode(&bytes, Compression::none());
    let valid = frames("one", &data, Some(bytes.len()));
    assert!(Chunks::default().accept(&valid[0], &expected()).is_err());
    for (key, value) in [("encoding", json!("gzip")), ("encoding", Value::Null),
        ("decodedBytes", json!(0)), ("decodedBytes", json!(MAX + 1)),
        ("decodedBytes", json!("100")), ("decodedBytes", json!(-1)),
        ("totalBytes", json!(MAX + 1))] {
        let mut frame = valid[0].clone(); frame["params"][key] = value;
        assert!(receiver().accept(&frame, &expected()).is_err(), "{key}");
    }
    for key in ["encoding", "decodedBytes"] {
        let mut frame = valid[0].clone(); frame["params"].as_object_mut().unwrap().remove(key);
        assert!(receiver().accept(&frame, &expected()).is_err(), "missing {key}");
    }
    for (key, value) in [("encoding", json!("gzip")), ("decodedBytes", json!(bytes.len() + 1)),
        ("totalBytes", json!(data.len() + 1)), ("sequence", json!(2))] {
        let mut c = receiver(); assert!(c.accept(&valid[0], &expected()).unwrap().is_none());
        let mut changed = valid[1].clone(); changed["params"][key] = value;
        assert!(c.accept(&changed, &expected()).is_err(), "changed {key}");
    }
    let mut c = receiver(); c.accept(&valid[0], &expected()).unwrap();
    let mut changed = valid[1].clone();
    changed["params"].as_object_mut().unwrap().remove("encoding");
    changed["params"].as_object_mut().unwrap().remove("decodedBytes");
    assert!(c.accept(&changed, &expected()).is_err(), "cannot switch to plain midstream");
    for bad in [json!("!"), json!("A".repeat(BLOCK.div_ceil(3) * 4 + 4)), json!(STANDARD.encode(&[0; 3]))] {
        let mut frame = valid[0].clone(); frame["params"]["data"] = bad;
        assert!(receiver().accept(&frame, &expected()).is_err());
    }
}

#[test]
fn rejects_truncation_checksum_trailing_stream_dictionary_and_wrong_length() {
    let bytes = raw("lossless");
    let compressed = encode(&bytes, Compression::fast());
    let mut checksum = compressed.clone(); *checksum.last_mut().unwrap() ^= 1;
    let mut trailing = compressed.clone(); trailing.push(0);
    let mut second_stream = compressed.clone(); second_stream.extend_from_slice(&compressed);
    // Valid zlib header with FDICT set, then a dictionary ID; this protocol has no dictionaries.
    let dictionary = vec![0x78, 0x20, 0, 0, 0, 1];
    for (name, data) in [("truncated", compressed[..compressed.len()-1].to_vec()),
        ("checksum", checksum), ("trailing", trailing), ("second stream", second_stream), ("dictionary", dictionary)] {
        assert!(receive(&mut receiver(), &frames("one", &data, Some(bytes.len())), &expected()).is_err(), "{name}");
    }
    for decoded in [bytes.len()-1, bytes.len()+1] {
        assert!(receive(&mut receiver(), &frames("one", &compressed, Some(decoded)), &expected()).is_err());
    }
}

#[test]
fn compressed_json_utf8_and_reply_identity_are_strict() {
    let mut invalid_utf8 = br#"{"id":"one","result":""# .to_vec();
    invalid_utf8.extend_from_slice(&[0xff, b'"', b'}']);
    for data in [invalid_utf8, b"{not json}".to_vec(), br#"{"id":"other","result":{}}"#.to_vec(),
        br#"{"id":"one","method":null,"result":{}}"#.to_vec(),
        br#"{"id":"one","result":{},"error":{}}"#.to_vec(), b"[]".to_vec(),
        br#"{"id":"one"}"#.to_vec()] {
        let zipped = encode(&data, Compression::fast());
        assert!(receive(&mut receiver(), &frames("one", &zipped, Some(data.len())), &expected()).is_err());
    }
}

#[test]
fn exact_decoded_limit_is_accepted_but_one_more_byte_is_not() {
    let overhead = raw("").len();
    let bytes = raw(&"x".repeat(MAX-overhead)); assert_eq!(bytes.len(), MAX);
    let encoded = encode(&bytes, Compression::fast());
    let mut c = receiver();
    let reply = receive(&mut c, &frames("one", &encoded, Some(MAX)), &expected()).unwrap().unwrap();
    assert_eq!(reply["result"]["text"].as_str().unwrap().len(), MAX-overhead);
    assert_eq!(c.reserved, 0);
    let excess = raw(&"x".repeat(MAX-overhead+1));
    assert!(receive(&mut receiver(), &frames("one", &encode(&excess, Compression::fast()), Some(MAX)), &expected()).is_err());
    assert!(receive(&mut receiver(), &frames("one", &encoded, Some(MAX+1)), &expected()).is_err());
}

#[test]
fn reservations_use_larger_size_and_cancelled_replies_release_it() {
    let bytes = raw(&"x".repeat(BLOCK * 2)); let data = encode(&bytes, Compression::none());
    let ids = HashSet::from(["one".into(), "two".into(), "three".into()]);
    let mut c = receiver();
    for id in ["one", "two"] {
        c.accept(&frames(id, &data, Some(MAX))[0], &ids).unwrap();
    }
    assert_eq!(c.reserved, 2 * MAX);
    assert!(c.accept(&frames("three", &data, Some(MAX))[0], &ids).is_err());
    c.retain(&HashSet::from(["two".into()])); assert_eq!(c.reserved, MAX);
    c.accept(&frames("three", &data, Some(MAX))[0], &ids).unwrap();
    c.retain(&HashSet::new()); assert_eq!(c.reserved, 0); assert!(c.items.is_empty());
    assert!(c.accept(&frames("one", &data, Some(MAX))[1], &HashSet::new()).unwrap().is_none());
    // Stored zlib can be larger than its raw JSON; charge the larger side.
    let mut c = receiver(); c.accept(&frames("one", &data, Some(bytes.len()))[0], &expected()).unwrap();
    assert_eq!(c.reserved, data.len().max(bytes.len()));
}

#[test]
fn exact_wire_limit_and_sixteen_active_assemblies_are_bounded() {
    let mut bytes = raw(&"x".repeat(MAX - 2_000));
    let trial = encode(&bytes, Compression::none());
    bytes = raw(&"x".repeat(bytes.len() - raw("").len() + MAX - trial.len()));
    let encoded = encode(&bytes, Compression::none());
    assert_eq!(encoded.len(), MAX);
    let mut c = receiver();
    assert!(receive(&mut c, &frames("one", &encoded, Some(bytes.len())), &expected()).unwrap().is_some());
    let mut excess = frames("one", &encoded, Some(bytes.len()))[0].clone();
    excess["params"]["totalBytes"] = json!(MAX + 1);
    assert!(receiver().accept(&excess, &expected()).is_err());
    let data = encode(&raw(&"x".repeat(BLOCK * 2)), Compression::none());
    let ids = (0..17).map(|n| n.to_string()).collect::<HashSet<_>>();
    let mut c = receiver();
    for n in 0..16 { c.accept(&frames(&n.to_string(), &data, Some(BLOCK * 3))[0], &ids).unwrap(); }
    assert!(c.accept(&frames("16", &data, Some(BLOCK * 3))[0], &ids).is_err());
    c.retain(&HashSet::new()); assert_eq!(c.reserved, 0);
}

#[test]
#[ignore = "Synthetic receiver allocation/timing probe; no network or captured history"]
fn synthetic_receiver_memory_and_timing() {
    use std::time::Instant;
    let fixture: Value = serde_json::from_str(include_str!("../../../../android/wire/src/test/resources/rust-zlib-reply.json")).unwrap();
    let fixture_frames = fixture["frames"].as_array().unwrap();
    let large = raw(&"界🚀".repeat(1_190_000));
    let compressed = encode(&large, Compression::fast());
    for (name, frames, expected_reply) in [
        ("sender-fixture", fixture_frames.clone(), fixture["reply"].clone()),
        ("synthetic-8mb", frames("one", &compressed, Some(large.len())), serde_json::from_slice(&large).unwrap())
    ] {
        let ids = HashSet::from([expected_reply["id"].as_str().unwrap().to_owned()]);
        for iteration in 0..3 {
            let mut c = receiver(); let mut largest = 0; let mut longest_chunk = std::time::Duration::ZERO;
            let at = Instant::now(); let mut complete = None;
            for frame in &frames {
                let chunk_at = Instant::now(); complete = c.accept(frame, &ids).unwrap();
                longest_chunk = longest_chunk.max(chunk_at.elapsed());
                largest = largest.max(c.items.values().map(|a| a.bytes.capacity()).sum::<usize>());
            }
            let elapsed = at.elapsed();
            assert_eq!(complete.unwrap(), expected_reply); assert_eq!(c.reserved, 0);
            println!("receiver_timing source={name} iteration={iteration} compressedBytes={} decodedBytes={} chunks={} assemblyCapacity={} totalMicros={} maxChunkMicros={}",
                frames[0]["params"]["totalBytes"], frames[0]["params"]["decodedBytes"], frames.len(), largest, elapsed.as_micros(), longest_chunk.as_micros());
        }
    }
}

#[tokio::test]
async fn timeout_cleanup_runs_without_waiting_for_another_inbound_frame() {
    use tokio::io::AsyncWriteExt;
    let bytes = raw(&"x".repeat(BLOCK * 2)); let data = encode(&bytes, Compression::none());
    let mut c = receiver(); c.accept(&frames("one", &data, Some(MAX))[0], &expected()).unwrap();
    let pending = std::sync::Mutex::new(HashMap::new());
    let changed = tokio::sync::Notify::new();
    let (mut writer, mut reader) = tokio::io::duplex(1024);
    writer.write_all(&[0, 0]).await.unwrap();
    let mut read = Box::pin(crate::read_message(&mut reader, &mut c, &pending, &changed));
    assert!(futures_util::poll!(&mut read).is_pending());
    changed.notify_one();
    assert!(futures_util::poll!(&mut read).is_pending());
    drop(read);
    assert_eq!(c.reserved, 0, "timed-out reply retains memory while input is silent");
    assert!(c.items.is_empty());
}

#[tokio::test]
async fn timeout_cleanup_preserves_a_partially_read_frame() {
    use tokio::io::AsyncWriteExt;
    let mut c = receiver();
    let pending = std::sync::Mutex::new(HashMap::new());
    let changed = tokio::sync::Notify::new();
    let (mut writer, mut reader) = tokio::io::duplex(1024);
    let value = json!({"method":"event","params":{"ok":true}});
    let mut frame = Vec::new(); pocket_tunnel::write_json(&mut frame, &value).await.unwrap();
    writer.write_all(&frame[..2]).await.unwrap();
    let mut read = Box::pin(crate::read_message(&mut reader, &mut c, &pending, &changed));
    assert!(futures_util::poll!(&mut read).is_pending());
    changed.notify_one();
    assert!(futures_util::poll!(&mut read).is_pending());
    writer.write_all(&frame[2..]).await.unwrap();
    assert_eq!(tokio::time::timeout(std::time::Duration::from_secs(1), read).await.unwrap().unwrap(), value);
}
