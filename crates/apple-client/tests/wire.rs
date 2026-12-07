use pocket_apple_client::{PocketClient, PocketWireError};
use pocket_tunnel::{ServerIdentity, read_json, write_json};
use serde_json::{Value, json};
use std::{sync::Arc, thread};

#[path = "wire/zlib_tests.rs"]
mod zlib_tests;

fn peer(
    action: impl FnOnce(tokio_rustls::server::TlsStream<tokio::net::TcpStream>) + Send + 'static,
) -> (String, thread::JoinHandle<()>) {
    let (tx, rx) = std::sync::mpsc::channel();
    let handle = thread::spawn(move || {
        let runtime = tokio::runtime::Runtime::new().unwrap();
        runtime.block_on(async {
            let temp = tempfile::tempdir().unwrap();
            let identity = Arc::new(ServerIdentity::load_or_create(temp.path().canonicalize().unwrap().join("identity")).unwrap());
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            tx.send(json!({"relayUrl":"","room":"fixture","phoneToken":"fixture-token","certificateSha256":identity.certificate_sha256(),"routes":[{"id":"lan","kind":"lan","url":format!("tls://{}",listener.local_addr().unwrap()),"priority":0}]}).to_string()).unwrap();
            let (socket,_) = listener.accept().await.unwrap();
            if let Ok(stream) = identity.accept_tls(socket).await { action(stream); }
        });
    });
    (rx.recv().unwrap(), handle)
}

#[test]
fn invalid_routes_are_rejected_without_connecting() {
    let client = PocketClient::new();
    assert_eq!(client.active_route_kind(), None);
    let config = json!({"relayUrl":"ws://public.invalid","room":"a","phoneToken":"secret","certificateSha256":"0".repeat(64)});
    assert!(matches!(
        client.connect(config.to_string()),
        Err(PocketWireError::InvalidInput { .. })
    ));
}

#[test]
fn real_tls_request_and_notification() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| {
            tokio::runtime::Handle::current().block_on(async {
            let request: Value = read_json(&mut stream).await.unwrap().unwrap();
            assert_eq!(request["method"], "hello");
            assert!(request["params"]["capabilities"].as_array().unwrap().contains(&json!("transport.chunkedReplies.v1")));
            write_json(&mut stream,&json!({"id":request["id"],"result":{"capabilities":["transport.chunkedReplies.v1"]}})).await.unwrap();
            write_json(&mut stream,&json!({"method":"events/changed","params":{"sequence":1}})).await.unwrap();
            tokio::time::sleep(std::time::Duration::from_millis(150)).await;
        })
        });
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    assert_eq!(client.active_route_kind().as_deref(), Some("lan"));
    let reply: Value = serde_json::from_str(
        &client
            .request("hello".into(), "{}".into(), None, 5000)
            .unwrap(),
    )
    .unwrap();
    assert_eq!(reply["capabilities"][0], "transport.chunkedReplies.v1");
    let event: Value = serde_json::from_str(&client.next_event(5000).unwrap().unwrap()).unwrap();
    assert_eq!(event["params"]["sequence"], 1);
    client.disconnect();
    assert_eq!(client.active_route_kind(), None);
    peer.join().unwrap();
}

#[test]
fn lost_mutation_reply_is_uncertain_and_not_replayed() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| {
            tokio::runtime::Handle::current().block_on(async {
                let request: Value = read_json(&mut stream).await.unwrap().unwrap();
                assert_eq!(request["params"]["commandId"], "fixture-command");
            })
        });
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    assert!(
        matches!(client.request("approvals/respond".into(),"{}".into(),Some("fixture-command".into()),5000),Err(PocketWireError::Uncertain{command_id}) if command_id=="fixture-command")
    );
    peer.join().unwrap();
    assert!(
        client
            .request(
                "approvals/respond".into(),
                "{}".into(),
                Some("fixture-command".into()),
                1000
            )
            .is_err()
    );
}

#[test]
fn write_without_command_id_never_enters_network() {
    let client = PocketClient::new();
    assert!(matches!(
        client.request(
            "codex/request".into(),
            r#"{"method":"turn/start"}"#.into(),
            None,
            1000
        ),
        Err(PocketWireError::InvalidInput { .. })
    ));
}

#[test]
fn a_wrong_certificate_pin_is_rejected() {
    let (config, peer) = peer(|_| panic!("Untrusted connection reached application"));
    let mut config: Value = serde_json::from_str(&config).unwrap();
    config["certificateSha256"] = json!("0".repeat(64));
    let client = PocketClient::new();
    let error = client.connect(config.to_string()).unwrap_err();
    assert!(matches!(error,PocketWireError::Transport{ref code} if code=="tls_handshake"));
    assert!(!error.to_string().contains("fixture-token"));
    peer.join().unwrap();
}

#[test]
fn timeout_keeps_mutation_uncertain_even_with_late_reply() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| {
            tokio::runtime::Handle::current().block_on(async {
                let request: Value = read_json(&mut stream).await.unwrap().unwrap();
                tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                let _ = write_json(
                    &mut stream,
                    &json!({"id":request["id"],"result":{"accepted":true}}),
                )
                .await;
            })
        });
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    assert!(
        matches!(client.request("approvals/respond".into(),"{}".into(),Some("once".into()),20),Err(PocketWireError::Uncertain{command_id})if command_id=="once")
    );
    peer.join().unwrap();
    client.disconnect();
}

#[test]
fn definite_rejection_and_complete_chunks_are_preserved() {
    use base64::Engine;
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| {
            tokio::runtime::Handle::current().block_on(async{
            let hello:Value=read_json(&mut stream).await.unwrap().unwrap();
            write_json(&mut stream,&json!({"id":hello["id"],"result":{"capabilities":["transport.chunkedReplies.v1"]}})).await.unwrap();
            let request:Value=read_json(&mut stream).await.unwrap().unwrap();
            let bytes=serde_json::to_vec(&json!({"id":request["id"],"result":{"text":"界".repeat(20000)}})).unwrap();
            for(n,block)in bytes.chunks(16384).enumerate(){write_json(&mut stream,&json!({"method":"pocket/replyChunk","params":{"replyId":request["id"],"sequence":n,"totalBytes":bytes.len(),"data":base64::engine::general_purpose::STANDARD.encode(block)}})).await.unwrap();}
            let rejected:Value=read_json(&mut stream).await.unwrap().unwrap();
            write_json(&mut stream,&json!({"id":rejected["id"],"error":{"code":"invalid_params","message":"private path or token"}})).await.unwrap();
        })
        });
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    client
        .request("hello".into(), "{}".into(), None, 5000)
        .unwrap();
    let value: Value = serde_json::from_str(
        &client
            .request("threads/list".into(), "{}".into(), None, 5000)
            .unwrap(),
    )
    .unwrap();
    assert_eq!(value["text"].as_str().unwrap().chars().count(), 20000);
    let error = client
        .request(
            "approvals/respond".into(),
            "{}".into(),
            Some("reject".into()),
            5000,
        )
        .unwrap_err();
    assert!(matches!(error,PocketWireError::Rejected{ref code}if code=="invalid_params"));
    assert!(!error.to_string().contains("private"));
    peer.join().unwrap();
}

#[test]
fn read_failure_keeps_known_codes_and_redacts_arbitrary_codes() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| {
            tokio::runtime::Handle::current().block_on(async {
                for code in ["native_history_unavailable", "private-path-or-token"] {
                    let request: Value = read_json(&mut stream).await.unwrap().unwrap();
                    write_json(
                        &mut stream,
                        &json!({"id":request["id"],"error":{"code":code,"message":"secret"}}),
                    )
                    .await
                    .unwrap();
                }
            })
        });
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    assert!(
        matches!(client.request("assistant/v2/read".into(), "{}".into(), None, 5000), Err(PocketWireError::Rejected{code}) if code == "native_history_unavailable")
    );
    assert!(
        matches!(client.request("threads/list".into(), "{}".into(), None, 5000), Err(PocketWireError::Rejected{code}) if code == "remote_error")
    );
    client.disconnect();
    peer.join().unwrap();
}

#[test]
fn command_status_selector_is_readable_without_resubmitting_mutation() {
    let (config, peer) = peer(|mut stream| {
        tokio::task::block_in_place(|| tokio::runtime::Handle::current().block_on(async {
            let request: Value = read_json(&mut stream).await.unwrap().unwrap();
            assert_eq!(request["method"], "commands/status");
            assert_eq!(request["params"]["commandId"], "original-command");
            write_json(&mut stream, &json!({"id":request["id"],"result":{"status":"accepted"}})).await.unwrap();
        }));
    });
    let client = PocketClient::new();
    client.connect(config).unwrap();
    let reply = client.request("commands/status".into(), r#"{"commandId":"original-command"}"#.into(), None, 5000).unwrap();
    assert_eq!(serde_json::from_str::<Value>(&reply).unwrap()["status"], "accepted");
    assert!(matches!(client.request("approvals/respond".into(), r#"{"commandId":"injected"}"#.into(), Some("actual-command".into()), 5000), Err(PocketWireError::InvalidInput{..})));
    client.disconnect(); peer.join().unwrap();
}
