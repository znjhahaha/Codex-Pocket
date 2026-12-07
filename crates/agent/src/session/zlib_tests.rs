use super::*;
use crate::{auth::{self, Device, DeviceStore}, config::Config, storage};
use base64::{Engine, engine::general_purpose::STANDARD};
use std::io::Read;

const ZLIB: &str = "transport.zlibReplies.v1";
const CHUNKED: &str = "transport.chunkedReplies.v1";

struct Client {
    _temp: tempfile::TempDir,
    broker: Arc<Broker>,
    read: tokio::io::ReadHalf<tokio::io::DuplexStream>,
    write: tokio::io::WriteHalf<tokio::io::DuplexStream>,
    task: tokio::task::JoinHandle<Result<()>>,
    hello: Value,
}
impl Drop for Client { fn drop(&mut self) {self.task.abort();} }
impl Client {
    async fn open(capabilities: &[&str], text: String) -> Self {
        let temp=tempfile::tempdir().unwrap();
        // A synthetic stored reply exercises the real session without native processes.
        let mut devices=DeviceStore::default();
        devices.devices.insert("phone".into(),Device{id:"phone".into(),name:text,secret_hash:auth::hash("fixture"),created_at:1});
        storage::atomic_write(&temp.path().join("devices.json"),&serde_json::to_vec(&devices).unwrap()).unwrap();
        let mut config=Config::create("wss://example.invalid/pocket".into()).unwrap();
        config.codex_homes=vec![temp.path().into()];config.runtime_directories=vec![temp.path().join("runtimes")];
        let (broker,_)=Broker::open(config,temp.path().into()).unwrap();
        let (client,server)=tokio::io::duplex(4096);
        let task=tokio::spawn(serve(server,broker.clone()));
        let (read,write)=tokio::io::split(client);
        let mut client=Self{_temp:temp,broker,read,write,task,hello:Value::Null};
        client.send("hello","hello",json!({"protocol":1,"deviceId":"phone","deviceSecret":"fixture","capabilities":capabilities})).await;
        client.hello=client.next().await;
        assert_eq!(client.hello["result"]["protocol"],1);
        client
    }
    async fn send(&mut self,id:&str,method:&str,params:Value){write_json(&mut self.write,&json!({"id":id,"method":method,"params":params})).await.unwrap();}
    async fn next(&mut self)->Value{tokio::time::timeout(Duration::from_secs(5),read_json(&mut self.read)).await.unwrap().unwrap().unwrap()}
}
fn synthetic_text() -> String {
    let mut seed=0x1234_5678u32;let alphabet=b"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
    let noise=(0..200_000).map(|_|{seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;alphabet[seed as usize%alphabet.len()] as char}).collect::<String>();
    format!("合成数据🚀{}",noise.repeat(4))
}
fn reassemble(frames:&[Value], compressed:bool)->Value {
    let first=&frames[0]["params"];let mut bytes=Vec::new();
    for (sequence,frame) in frames.iter().enumerate(){let p=&frame["params"];
        for name in ["replyId","totalBytes","encoding","decodedBytes"]{assert_eq!(p[name],first[name]);}
        assert_eq!(p["sequence"],sequence);
        if compressed {assert_eq!(p["encoding"],"zlib");} else {assert!(p.get("encoding").is_none());assert!(p.get("decodedBytes").is_none());}
        let data=STANDARD.decode(p["data"].as_str().unwrap()).unwrap();assert!(data.len()<=crate::chunks::CHUNK_BYTES);bytes.extend(data);
    }
    assert_eq!(bytes.len(),first["totalBytes"].as_u64().unwrap()as usize);
    if compressed {let mut decoded=Vec::new();flate2::read::ZlibDecoder::new(bytes.as_slice()).read_to_end(&mut decoded).unwrap();assert_eq!(decoded.len(),first["decodedBytes"].as_u64().unwrap()as usize);bytes=decoded;}
    serde_json::from_slice(&bytes).unwrap()
}
#[tokio::test] async fn zlib_negotiation_preserves_old_clients_small_replies_and_events(){
    for caps in [vec![],vec![ZLIB],vec![CHUNKED],vec![CHUNKED,ZLIB]] {
        let text="合成内容🚀".repeat(30_000);
        let mut client=Client::open(&caps,text.clone()).await;
        assert!(client.hello["result"]["capabilities"].as_array().unwrap().contains(&json!(ZLIB)));
        client.send("small","ping",json!({})).await;
        assert_eq!(client.next().await["id"],"small");
        let event=json!({"method":"codex/event","params":{"delta":"合成事件".repeat(20_000)}});
        client.broker.notify_for_test(event.clone());
        assert_eq!(client.next().await,event);
        client.send("large","devices/list",json!({})).await;
        let first=client.next().await;
        if !caps.contains(&CHUNKED){assert_eq!(first["id"],"large");assert_eq!(first["result"]["data"][0]["name"],text);continue;}
        let mut frames=vec![first];let mut bytes=STANDARD.decode(frames[0]["params"]["data"].as_str().unwrap()).unwrap().len();
        let total=frames[0]["params"]["totalBytes"].as_u64().unwrap()as usize;
        while bytes<total {let frame=client.next().await;bytes+=STANDARD.decode(frame["params"]["data"].as_str().unwrap()).unwrap().len();frames.push(frame);}
        let reply=reassemble(&frames,caps.contains(&ZLIB));
        assert_eq!(reply["id"],"large");assert_eq!(reply["result"]["data"][0]["name"],text);
    }
}
#[tokio::test] async fn zlib_chunks_allow_ping_and_events_before_large_reply_finishes(){
    let text=synthetic_text();let mut client=Client::open(&[CHUNKED,ZLIB],text.clone()).await;
    client.send("large","devices/list",json!({})).await;
    let first=client.next().await;assert_eq!(first["params"]["encoding"],"zlib");
    let total=first["params"]["totalBytes"].as_u64().unwrap()as usize;
    let mut bytes=STANDARD.decode(first["params"]["data"].as_str().unwrap()).unwrap().len();
    assert!(total>crate::chunks::CHUNK_BYTES*4);
    let mut frames=vec![first];let mut ping=false;let mut event=false;
    client.send("ping","ping",json!({})).await;
    client.broker.notify_for_test(json!({"method":"fixture/event","params":{"ok":true}}));
    while bytes<total||!ping||!event {let value=client.next().await;
        if value["id"]=="ping"{assert!(bytes<total,"ping waited behind full reply");ping=true;}
        else if value["method"]=="fixture/event"{assert!(bytes<total,"event waited behind full reply");event=true;}
        else {bytes+=STANDARD.decode(value["params"]["data"].as_str().unwrap()).unwrap().len();frames.push(value);}
    }
    assert_eq!(reassemble(&frames,true)["result"]["data"][0]["name"],text);
}
#[tokio::test] async fn zlib_over_capacity_is_scoped_and_next_ping_succeeds(){
    let mut client=Client::open(&[CHUNKED,ZLIB],"x".repeat(crate::chunks::MAX_REPLY_BYTES)).await;
    client.send("huge","devices/list",json!({})).await;
    assert_eq!(client.next().await["error"]["code"],"payload_too_large");
    client.send("ping","ping",json!({})).await;assert_eq!(client.next().await["id"],"ping");
}

#[test]
fn both_hellos_must_negotiate_chunking_and_zlib() {
    for client_bits in 0..4 {
        for server_bits in 0..4 {
            let hello = |bits| json!({"capabilities": ([CHUNKED, ZLIB].into_iter().enumerate()
                .filter(|(i, _)| bits & (1 << i) != 0).map(|(_, cap)| cap).collect::<Vec<_>>())});
            let options = ReplyOptions::negotiate(&hello(client_bits), &hello(server_bits));
            assert_eq!(options.chunking, client_bits & server_bits & 1 != 0);
            assert_eq!(options.zlib, client_bits & server_bits == 3);
        }
    }
}

#[test]
fn compressed_queue_charges_original_bytes_and_releases_finished_replies() {
    let make = |id| crate::chunks::ReplyChunks::with_zlib(
        &json!({"id":id,"result":"x".repeat(12 * 1024 * 1024)}), true).unwrap();
    let first = make("a");
    let charge = first.accounted_bytes();
    assert!(first.bytes() < charge / 8);
    let mut queue = ReplyQueue::default();
    queue.push(first).unwrap();
    queue.push(make("b")).unwrap();
    assert_eq!(queue.bytes, charge * 2);
    assert_eq!(queue.push(make("c")).unwrap_err(), json!("c"));
    assert_eq!(queue.next_frame().unwrap()["params"]["replyId"], "a");
    assert_eq!(queue.next_frame().unwrap()["params"]["replyId"], "b");
    assert_eq!(queue.bytes, charge * 2);
    while queue.next_frame().is_some() {}
    assert_eq!(queue.bytes, 0);
    queue.push(make("c")).unwrap();
    assert_eq!(queue.bytes, charge);
}

#[tokio::test]
async fn preparation_yields_to_control_and_holds_request_permit_until_send() {
    let permits = Arc::new(Semaphore::new(1));
    let permit = permits.clone().acquire_owned().await.unwrap();
    let (tx, mut rx) = mpsc::channel(1);
    // Fill the finished channel to verify the permit also covers reply handoff.
    tx.send(PreparedReply::new(json!({"id":"queued","result":null}), ReplyOptions::default())).await.unwrap();
    let (started, entered) = tokio::sync::oneshot::channel();
    let (release, wait) = std::sync::mpsc::channel();
    let task = tokio::spawn(prepare_and_send(json!("prepared"), permit, tx, move || {
        started.send(()).unwrap();
        wait.recv_timeout(Duration::from_secs(5)).expect("reply preparation blocked the async executor");
        PreparedReply::new(json!({"id":"prepared","result":null}), ReplyOptions::default())
    }));
    entered.await.unwrap();
    assert_eq!(permits.available_permits(), 0);
    let mut client = Client::open(&[CHUNKED, ZLIB], "fixture".into()).await;
    client.send("control", "ping", json!({})).await;
    assert_eq!(client.next().await["id"], "control");
    client.broker.notify_for_test(json!({"method":"fixture/event","params":{}}));
    assert_eq!(client.next().await["method"], "fixture/event");
    release.send(()).unwrap();
    assert_eq!(permits.available_permits(), 0);
    rx.recv().await.unwrap();
    rx.recv().await.unwrap();
    task.await.unwrap();
    assert_eq!(permits.available_permits(), 1);
}

#[tokio::test]
async fn prepared_complete_replies_match_existing_wire_codec() {
    for bytes in [3, 8_000, 200_000] {
        let value = json!({"id":"legacy","result":{"text":"测试🚀".repeat(bytes)}});
        let mut expected = Vec::new();
        write_json(&mut expected, &value).await.unwrap();
        let PreparedReply::Complete(frame) = PreparedReply::new(value, ReplyOptions::default()) else { panic!("legacy reply must be complete"); };
        assert_eq!(frame, expected);
    }
}

#[tokio::test]
async fn failed_preparation_returns_scoped_error_and_releases_permit() {
    let permits = Arc::new(Semaphore::new(1));
    let permit = permits.clone().acquire_owned().await.unwrap();
    let (tx, mut rx) = mpsc::channel(1);
    prepare_and_send(json!("failure"), permit, tx, || panic!("synthetic preparation failure")).await;
    let PreparedReply::Complete(frame) = rx.recv().await.unwrap() else { panic!("error must be complete"); };
    let value: Value = serde_json::from_slice(&frame[4..]).unwrap();
    assert_eq!(value["id"], "failure");
    assert_eq!(value["error"]["code"], "unknown");
    assert!(!value.to_string().contains("synthetic"));
    assert_eq!(permits.available_permits(), 1);
}
