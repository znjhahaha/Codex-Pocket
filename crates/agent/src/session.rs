use crate::broker::Broker;
use crate::error::{self, Code, classify};
use anyhow::{Result, bail};
use pocket_tunnel::{read_json, write_json};
use serde_json::{Value, json};
use std::{sync::Arc, time::Duration};
use tokio::{
    io::{AsyncRead, AsyncWrite, AsyncWriteExt},
    sync::{OwnedSemaphorePermit, Semaphore, mpsc},
};
#[cfg(test)]
#[path = "session/zlib_tests.rs"]
mod zlib_tests;

#[derive(Clone, Copy, Default)]
struct ReplyOptions { chunking: bool, zlib: bool, binary: bool }
impl ReplyOptions {
    fn negotiate(client: &Value, server: &Value) -> Self {
        let supports = |hello: &Value, capability: &str| hello["capabilities"].as_array()
            .is_some_and(|caps| caps.iter().any(|cap| cap == capability));
        let both = |cap| supports(client, cap) && supports(server, cap);
        let chunking = both(crate::chunks::CAPABILITY);
        let zlib = chunking && both(crate::chunks::ZLIB_CAPABILITY);
        Self { chunking, zlib, binary: zlib && both(crate::chunks::BINARY_CAPABILITY) }
    }
}

#[derive(Debug)]
enum PreparedReply {
    Complete(Vec<u8>),
    Chunked(crate::chunks::ReplyChunks),
    /// The same queue, leaving as raw frames.
    Binary(crate::chunks::ReplyChunks),
}
impl PreparedReply {
    fn new(value: Value, options: ReplyOptions) -> Self {
        let prepared = if options.binary { crate::chunks::ReplyChunks::compressed(&value, true, crate::chunks::BINARY_ZLIB_FROM) }
            else { crate::chunks::ReplyChunks::with_zlib(&value, options.chunking && options.zlib) };
        match prepared {
            // A compressed reply is no longer JSON, however small: it can only leave as raw frames.
            Ok(item) if options.binary && (item.zlib() || item.accounted_bytes() > crate::chunks::CHUNK_BYTES) => Self::Binary(item),
            Ok(item) if options.chunking && item.accounted_bytes() > crate::chunks::CHUNK_BYTES => Self::Chunked(item),
            Ok(item) => Self::Complete(item.into_plain_frame()),
            Err(_) => {
                let message = if options.chunking { "Reply capacity exceeded" }
                    else { "Response exceeds bounded preview size" };
                let error = json!({"id":value["id"],"error":{"code":"payload_too_large","message":message}});
                Self::Complete(crate::chunks::ReplyChunks::new(&error).expect("bounded error reply").into_plain_frame())
            }
        }
    }
}

/// Keep the request permit through preparation and handoff, bounding concurrent large replies.
async fn prepare_and_send<F>(id: Value, permit: OwnedSemaphorePermit, tx: mpsc::Sender<PreparedReply>, prepare: F)
where F: FnOnce() -> PreparedReply + Send + 'static {
    let _permit = permit;
    let prepared = match tokio::task::spawn_blocking(prepare).await {
        Ok(prepared) => prepared,
        Err(_) => PreparedReply::new(reply(id, Err(anyhow::anyhow!("Reply preparation failed"))), ReplyOptions::default()),
    };
    let _ = tx.send(prepared).await;
}

#[derive(Default)]
struct ReplyQueue { pending: std::collections::VecDeque<(crate::chunks::ReplyChunks, bool)>, bytes: usize }
impl ReplyQueue {
    fn push(&mut self, item: crate::chunks::ReplyChunks, binary: bool) -> std::result::Result<(), Value> {
        let charge = item.accounted_bytes();
        if charge > crate::chunks::QUEUE_BYTES - self.bytes { return Err(item.id().clone()); }
        self.bytes += charge;
        self.pending.push_back((item, binary));
        Ok(())
    }
    fn is_empty(&self) -> bool { self.pending.is_empty() }
    /// One block of the reply at the head, as the bytes of a complete frame; replies take turns.
    fn next_frame(&mut self) -> Option<Result<Vec<u8>>> {
        let (mut item, binary) = self.pending.pop_front()?;
        let frame = if binary { item.next_binary_frame().map(Ok) } else {
            item.next_frame().map(|value| { let mut bytes = Vec::new(); pocket_tunnel::encode_json(&mut bytes, &value)?; Ok(bytes) })
        };
        if item.finished() { self.bytes -= item.accounted_bytes(); }
        else { self.pending.push_back((item, binary)); }
        frame
    }
}

/// Events that are already waiting leave in one write: each write is its own TLS record, and on
/// the relay path its own WebSocket message. Nothing is held back for this; a single event still
/// leaves at once.
const EVENT_BATCH_BYTES: usize = 48 * 1024;
const EVENT_BATCH_FRAMES: usize = 64;

async fn write_complete<W: AsyncWrite + Unpin>(writer: &mut W, frame: &[u8]) -> Result<()> {
    writer.write_all(frame).await?;
    writer.flush().await?;
    Ok(())
}

/// One framed reader task prevents select cancellation from losing partial TLS frames.
pub async fn serve<S>(stream: S, broker: Arc<Broker>) -> Result<()>
where
    S: AsyncRead + AsyncWrite + Unpin + Send + 'static,
{
    serve_options(stream, broker, None, None).await
}
pub async fn serve_with_identity<S>(stream:S, broker:Arc<Broker>, identity:Arc<pocket_tunnel::ServerIdentity>)->Result<()>
where S:AsyncRead+AsyncWrite+Unpin+Send+'static {
    serve_options(stream,broker,Some(identity),None).await
}
pub fn serve_bound<S>(stream:S,broker:Arc<Broker>,binding:crate::p2p::Binding)
    -> std::pin::Pin<Box<dyn std::future::Future<Output=Result<()>>+Send>>
where S:AsyncRead+AsyncWrite+Unpin+Send+'static {
    Box::pin(serve_options(stream,broker,None,Some(binding)))
}
async fn serve_options<S>(stream:S,broker:Arc<Broker>,identity:Option<Arc<pocket_tunnel::ServerIdentity>>,binding:Option<crate::p2p::Binding>)->Result<()>
where S:AsyncRead+AsyncWrite+Unpin+Send+'static {
    let p2p=Arc::new(tokio::sync::Mutex::new(crate::p2p::SessionP2p::default()));
    let mut p2p_enabled=false;
    if !broker.connection.remote_enabled() { bail!("Remote access paused"); }
    let (mut reader, mut writer) = tokio::io::split(stream);
    let (incoming, mut requests) = mpsc::channel::<Value>(16);
    let reader_task = tokio::spawn(async move {
        while let Ok(Some(v)) = read_json::<_, Value>(&mut reader).await {
            if incoming.send(v).await.is_err() {
                break;
            }
        }
    });
    struct ReaderCleanup(tokio::task::AbortHandle);
    impl Drop for ReaderCleanup {
        fn drop(&mut self) {
            self.0.abort();
        }
    }
    let _reader_cleanup = ReaderCleanup(reader_task.abort_handle());
    let result=async{
  let mut events=broker.subscribe();let (finished,mut replies)=mpsc::channel(32);let permits=Arc::new(Semaphore::new(16));
  let mut device:Option<String>=None;
  // Whether this connection said it understands other agents; until it does it is told of none.
  let mut agents=false;
  let mut reply_options=ReplyOptions::default();
  let mut chunks=ReplyQueue::default();
  let mut _authenticated_phone=None;
  let deadline=tokio::time::Instant::now()+Duration::from_secs(30);let mut attempts=0;
  let mut tick=tokio::time::interval(Duration::from_secs(1));
  let started=tokio::time::Instant::now();
  let mut device_checked=started.checked_sub(Duration::from_secs(1)).unwrap_or(started);
  loop{tokio::select!{
   request=requests.recv()=>{
    if !broker.connection.remote_enabled(){bail!("Remote access paused")}
    let Some(v)=request else{break};let id=v["id"].clone();let method=v["method"].as_str().unwrap_or_default().to_owned();let p=v.get("params").cloned().unwrap_or_else(||json!({}));
    if id.as_str().is_none_or(|s|s.is_empty()||s.len()>128)||!p.is_object(){bail!("Malformed request")}
    if device.is_none(){attempts+=1;if attempts>3{bail!("Authentication retry limit")}
     let result=match method.as_str(){"pair"=>broker.pair(&p).await,"hello"=>match broker.authenticate(&p).await{Ok(d)=>{if binding.as_ref().is_some_and(|binding|!binding.matches(&d,&p)){Err(classify(anyhow::anyhow!("P2P identity differs"),Code::Unauthorized))}else{
      p2p_enabled=identity.is_some() && pocket_p2p::available() && p["capabilities"].as_array().is_some_and(|caps|caps.iter().any(|v|v==crate::p2p::CAPABILITY));
      if let Some(binding)=&binding{binding.authenticated();}
      agents=p["capabilities"].as_array().is_some_and(|caps|caps.iter().any(|v|v==crate::agents::CAPABILITY));
      let mut hello=broker.hello_as(&d,agents).await;
      device=Some(d);_authenticated_phone=Some(broker.connection.authenticated_phone());
      if p2p_enabled{if let Some(caps)=hello["capabilities"].as_array_mut(){caps.push(json!(crate::p2p::CAPABILITY));}}
      Ok(hello)}},Err(e)=>Err(e)},_=>Err(classify(anyhow::anyhow!("Pair or authenticate this device first"),Code::Unauthorized))};
     if method=="hello"{if let Ok(hello)=&result{reply_options=ReplyOptions::negotiate(&p,hello);}}
     write_json(&mut writer,&reply(id,result)).await?;continue
    }
    let permit=permits.clone().try_acquire_owned();let Ok(permit)=permit else{write_json(&mut writer,&json!({"id":id,"error":{"code":"busy","message":"Too many pending requests"}})).await?;continue};
    let d=device.clone().unwrap();let b=broker.clone();let tx=finished.clone();
    // Tasks finish the durable command ledger even when the phone disconnects.
    let signal=p2p.clone();let identity=identity.clone();let supports_p2p=p2p_enabled;let options=reply_options;
    tokio::spawn(async move{let result=if method.starts_with("p2p/") {
      if supports_p2p {signal.lock().await.request(&method,p,&d,b,identity.unwrap()).await}
      else {Err(classify(anyhow::anyhow!("P2P not negotiated"),Code::Unsupported))}
    } else {b.request_as(&d,&method,p,agents).await};
     prepare_and_send(id.clone(),permit,tx,move||PreparedReply::new(reply(id,result),options)).await;
    });
   }
   // A history page can be several MB; over a home uplink it legitimately takes longer than
   // 10s. A stalled relay is still detected per chunk by the transport's 5s write timeout.
   Some(prepared)=replies.recv()=>{
    match prepared {
     PreparedReply::Complete(frame)=>{tokio::time::timeout(Duration::from_secs(if reply_options.chunking{10}else{120}),write_complete(&mut writer,&frame)).await??;}
     PreparedReply::Chunked(item)=>{if let Err(id)=chunks.push(item,false){tokio::time::timeout(Duration::from_secs(10),write_json(&mut writer,&json!({"id":id,"error":{"code":"payload_too_large","message":"Reply capacity exceeded"}}))).await??;}}
     PreparedReply::Binary(item)=>{if let Err(id)=chunks.push(item,true){tokio::time::timeout(Duration::from_secs(10),write_json(&mut writer,&json!({"id":id,"error":{"code":"payload_too_large","message":"Reply capacity exceeded"}}))).await??;}}
    }
   }
   _=tokio::task::yield_now(),if !chunks.is_empty()=>{
    if let Some(frame)=chunks.next_frame(){tokio::time::timeout(Duration::from_secs(10),write_complete(&mut writer,&frame?)).await??;}
   }
   event=events.recv()=>{match event{
    // Revocation is rechecked at most every 250ms here (and each second on the tick):
    // a per-event check takes the broker state lock for every streamed delta.
    Ok(value)=>{if let Some(d)=&device{if device_checked.elapsed()>=Duration::from_millis(250){if !broker.device_exists(d).await{bail!("Device revoked")};device_checked=tokio::time::Instant::now();}
      let mut batch=Vec::new();let mut frames=0;let mut lagged=false;
      if let Some(value)=broker.notification_for(value,agents){pocket_tunnel::encode_json(&mut batch,&value)?;frames+=1;}
      while frames<EVENT_BATCH_FRAMES&&batch.len()<EVENT_BATCH_BYTES {
       match events.try_recv() {
        Ok(next)=>{if let Some(next)=broker.notification_for(next,agents){pocket_tunnel::encode_json(&mut batch,&next)?;frames+=1;}}
        Err(tokio::sync::broadcast::error::TryRecvError::Lagged(_))=>{lagged=true;break}
        Err(_)=>break,
       }
      }
      if lagged {pocket_tunnel::encode_json(&mut batch,&json!({"method":"pocket/resync","params":{"reason":"event_backlog"}}))?;}
      if !batch.is_empty(){tokio::time::timeout(Duration::from_secs(10),write_complete(&mut writer,&batch)).await??;}}},
    // Busy desktop threads can outrun a phone that is receiving a large reply. Skipped
    // journal events are recoverable with `sync`; closing here made every heavy
    // stream look like "connected, then disconnected when entering a chat".
    Err(tokio::sync::broadcast::error::RecvError::Lagged(_))=>{if device.is_some(){tokio::time::timeout(Duration::from_secs(10),write_json(&mut writer,&json!({"method":"pocket/resync","params":{"reason":"event_backlog"}}))).await??;}},
    Err(_)=>break,
   }}
   _=tick.tick()=>{if !broker.connection.remote_enabled(){bail!("Remote access paused")};if let Some(d)=&device{if !broker.device_exists(d).await{bail!("Device revoked")}}else if tokio::time::Instant::now()>deadline{bail!("Authentication timed out")}}
  }}Ok(())
 }.await;
    reader_task.abort();
    result
}
pub(crate) fn reply(id: Value, result: Result<Value>) -> Value {
    match result {
        Ok(v) => json!({"id":id,"result":v}),
        Err(e) => {
            let code = error::code(&e);
            json!({"id":id,"error":{"code":code.as_str(),"message":code.message()}})
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{auth, config::Config, storage};
    use tokio::io::AsyncWriteExt;
    #[tokio::test]
    async fn quota_failure_keeps_authenticated_transport_usable() {
        let temp = tempfile::tempdir().unwrap();
        let (b, _) = Broker::open(
            Config::create("wss://example.org/pocket".into()).unwrap(),
            temp.path().into(),
        )
        .unwrap();
        storage::atomic_write(
            &temp.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("pair"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        let pair = b
            .pair(&json!({"pairingToken":"pair","deviceId":"phone","deviceName":"Test"}))
            .await
            .unwrap();
        let (client, server) = tokio::io::duplex(8192);
        let task = tokio::spawn(serve(server, b));
        let (mut r, mut w) = tokio::io::split(client);
        for (id, method, params, success) in [
            ("unauth", "quota/sources", json!({"runtimeId":"r"}), false),
            (
                "hello",
                "hello",
                json!({"protocol":1,"deviceId":"phone","deviceSecret":pair["deviceSecret"]}),
                true,
            ),
            (
                "invalid",
                "quota/read",
                json!({"runtimeId":"r","sourceId":uuid::Uuid::new_v4(),"url":"https://bad"}),
                false,
            ),
            (
                "missing",
                "quota/sources",
                json!({"runtimeId":"absent"}),
                false,
            ),
            ("ping", "ping", json!({}), true),
        ] {
            write_json(&mut w, &json!({"id":id,"method":method,"params":params}))
                .await
                .unwrap();
            let reply: Value = tokio::time::timeout(Duration::from_secs(2), read_json(&mut r))
                .await
                .unwrap()
                .unwrap()
                .expect("transport must stay open");
            assert_eq!(reply["id"], id);
            assert_eq!(reply.get("result").is_some(), success);
        }
        task.abort();
    }

    #[tokio::test]
    async fn oversized_history_returns_scoped_error_and_next_request_still_works() {
        let (mut writer, mut reader) = tokio::io::duplex(4096);
        let task = tokio::spawn(async move {
            let large =
                json!({"id":"history","result":{"text":"x".repeat(pocket_tunnel::MAX_JSON_FRAME)}});
            for value in [large, json!({"id":"ping","result":{"ok":true}})] {
                let PreparedReply::Complete(frame) = PreparedReply::new(value, ReplyOptions::default()) else { panic!("legacy reply must be complete"); };
                write_complete(&mut writer, &frame).await.unwrap();
            }
        });
        let first: Value = pocket_tunnel::read_json(&mut reader)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(first["id"], "history");
        assert_eq!(first["error"]["code"], "payload_too_large");
        let next: Value = pocket_tunnel::read_json(&mut reader)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(next["id"], "ping");
        task.await.unwrap();
    }
    #[test]
    fn unclassified_errors_are_unknown_and_never_expose_diagnostics() {
        for error in [
            anyhow::anyhow!("private-path-and-token"),
            crate::native::RpcFailure::Timeout.into(),
            crate::native::RpcFailure::Disconnected.into(),
        ] {
            let value = reply(json!("id"), Err(error));
            assert_eq!(value["error"]["code"], "unknown");
            assert!(!value.to_string().contains("private-path-and-token"));
        }
    }
    #[tokio::test]
    async fn authentication_capability_and_status_errors_have_stable_codes() {
        let temp = tempfile::tempdir().unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        let (broker, _) = Broker::open(config, temp.path().into()).unwrap();
        let bad_hello = broker
            .authenticate(&json!({"protocol":1,"deviceId":"phone","deviceSecret":"bad"}))
            .await;
        assert_eq!(
            reply(json!(1), bad_hello.map(|_| Value::Null))["error"]["code"],
            "unauthorized"
        );
        assert_eq!(
            reply(
                json!(2),
                broker.request("phone", "runtimes/list", json!({})).await
            )["error"]["code"],
            "revoked"
        );
        storage::atomic_write(
            &temp.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("pair"),"expiresAt":storage::now()-1}),
            )
            .unwrap(),
        )
        .unwrap();
        let pairing = json!({"pairingToken":"pair","deviceId":"phone","deviceName":"Phone"});
        assert_eq!(
            reply(json!(3), broker.pair(&pairing).await)["error"]["code"],
            "expired"
        );
        storage::atomic_write(
            &temp.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("pair"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        broker.pair(&pairing).await.unwrap();
        for (method, params, code) in [
            (
                "commands/status",
                json!({"commandId":"missing"}),
                "not_found",
            ),
            ("not/exposed", json!({}), "unsupported"),
            (
                "codex/request",
                json!({"method":"account/logout","params":{}}),
                "unsupported",
            ),
            (
                "codex/request",
                json!({"commandId":"invalid","method":"thread/start","params":{"config":{}}}),
                "invalid_params",
            ),
            (
                "codex/request",
                json!({"commandId":"offline","runtimeId":"absent","method":"thread/start","params":{}}),
                "runtime_offline",
            ),
        ] {
            assert_eq!(
                reply(json!(4), broker.request("phone", method, params).await)["error"]["code"],
                code
            );
        }
    }
    #[tokio::test]
    async fn lagging_event_subscriber_resyncs_in_band_instead_of_closing() {
        let temp = tempfile::tempdir().unwrap();
        let c = Config::create("wss://example.org/pocket".into()).unwrap();
        let (b, _) = Broker::open(c, temp.path().into()).unwrap();
        storage::atomic_write(
            &temp.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("pair"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        // A small pipe models a slow relay: the session blocks writing while events pile up.
        let (client, server) = tokio::io::duplex(4096);
        let task = tokio::spawn(serve(server, b.clone()));
        let (mut r, mut w) = tokio::io::split(client);
        write_json(&mut w,&json!({"id":"p","method":"pair","params":{"pairingToken":"pair","deviceId":"phone","deviceName":"Mate"}})).await.unwrap();
        let pair: Value = read_json(&mut r).await.unwrap().unwrap();
        write_json(&mut w,&json!({"id":"h","method":"hello","params":{"protocol":1,"deviceId":"phone","deviceSecret":pair["result"]["deviceSecret"]}})).await.unwrap();
        let hello: Value = read_json(&mut r).await.unwrap().unwrap();
        assert_eq!(hello["result"]["protocol"], 1);
        let delta = "x".repeat(200);
        for sequence in 0..(crate::broker::NOTIFICATION_CAPACITY * 2) {
            b.notify_for_test(
                json!({"method":"codex/event","params":{"sequence":sequence,"delta":delta}}),
            );
            if sequence % 256 == 0 {
                tokio::task::yield_now().await;
            }
        }
        let resync = loop {
            let value: Value = tokio::time::timeout(Duration::from_secs(10), read_json(&mut r))
                .await
                .expect("session stalled")
                .unwrap()
                .expect("session closed after event backlog");
            if value["method"] == "pocket/resync" {
                break value;
            }
        };
        assert_eq!(resync["params"]["reason"], "event_backlog");
        // The authenticated session remains usable after the backlog.
        write_json(
            &mut w,
            &json!({"id":"l","method":"runtimes/list","params":{}}),
        )
        .await
        .unwrap();
        loop {
            let value: Value = tokio::time::timeout(Duration::from_secs(10), read_json(&mut r))
                .await
                .unwrap()
                .unwrap()
                .expect("session closed");
            if value["id"] == "l" {
                assert!(value.get("result").is_some(), "{value}");
                break;
            }
        }
        // Queued events may still be in flight when the pipe closes; either outcome is fine.
        drop(r);
        drop(w);
        let _ = task.await.unwrap();
    }
    #[tokio::test]
    async fn fragmented_auth_frame_survives_timer_and_pairing_then_hello() {
        let temp = tempfile::tempdir().unwrap();
        let c = Config::create("wss://example.org/pocket".into()).unwrap();
        let (b, _) = Broker::open(c, temp.path().into()).unwrap();
        storage::atomic_write(
            &temp.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("pair"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        let (client, server) = tokio::io::duplex(65536);
        let task = tokio::spawn(serve(server, b));
        let (mut r, mut w) = tokio::io::split(client);
        let v = json!({"id":"p","method":"pair","params":{"pairingToken":"pair","deviceId":"phone","deviceName":"Mate"}});
        let bytes = serde_json::to_vec(&v).unwrap();
        let mut frame = (bytes.len() as u32).to_be_bytes().to_vec();
        frame.extend(bytes);
        w.write_all(&frame[..2]).await.unwrap();
        tokio::time::sleep(Duration::from_millis(1100)).await;
        w.write_all(&frame[2..]).await.unwrap();
        let pair: Value = read_json(&mut r).await.unwrap().unwrap();
        assert!(pair.get("result").is_some(), "{pair}");
        write_json(&mut w,&json!({"id":"h","method":"hello","params":{"protocol":1,"deviceId":"phone","deviceSecret":pair["result"]["deviceSecret"]}})).await.unwrap();
        let hello: Value = read_json(&mut r).await.unwrap().unwrap();
        assert_eq!(hello["result"]["protocol"], 1);
        write_json(
            &mut w,
            &json!({"id":"l","method":"runtimes/list","params":{}}),
        )
        .await
        .unwrap();
        let list: Value = read_json(&mut r).await.unwrap().unwrap();
        assert_eq!(list["result"]["data"], json!([]));
        w.shutdown().await.unwrap();
        drop(r);
        drop(w);
        task.await.unwrap().unwrap();
    }
}
