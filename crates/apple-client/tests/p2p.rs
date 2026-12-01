//! Real native DataChannel negotiation through the client's existing TLS route.
use pocket_apple_client::PocketClient;
use pocket_p2p::{DataChannelStream, Signal};
use pocket_tunnel::{ServerIdentity, read_json, write_json};
use serde_json::{Value, json};
use std::{sync::Arc, thread, time::Duration};

#[test]
#[ignore = "requires pinned native adapter in P2P_NATIVE_DIR; no public network"]
fn pinned_peer_keeps_working_after_signaling_route_closes() {
    assert!(
        pocket_p2p::available(),
        "Build the native adapter for this explicit test"
    );
    let (ready, config) = std::sync::mpsc::channel();
    let server = thread::spawn(move || {
        tokio::runtime::Runtime::new().unwrap().block_on(async {
            let temp = tempfile::tempdir().unwrap();
            let identity = Arc::new(ServerIdentity::load_or_create(temp.path().canonicalize().unwrap().join("tls")).unwrap());
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            ready.send(json!({"relayUrl":"","room":"fixture","phoneToken":"fixture",
                "certificateSha256":identity.certificate_sha256(),"routes":[{"id":"lan","kind":"lan",
                "url":format!("tls://{}",listener.local_addr().unwrap()),"priority":0}]}).to_string()).unwrap();
            let (socket, _) = listener.accept().await.unwrap();
            let mut old = identity.accept_tls(socket).await.unwrap();
            let mut control = None;
            let (signal_tx, signal_rx) = std::sync::mpsc::channel();
            let mut direct = None;
            let mut negotiation = String::new();
            let generation = 9;
            // disconnect deliberately drops the old route; TLS permits its
            // reader to report EOF without a close_notify during this handoff.
            while let Ok(Some(request)) = tokio::time::timeout(Duration::from_secs(30), read_json::<_, Value>(&mut old)).await.unwrap() {
                let params = &request["params"];
                let result = match request["method"].as_str().unwrap() {
                    "hello" => json!({"capabilities":["p2p.v1"]}),
                    "p2p/start" => {
                        negotiation = params["negotiationId"].as_str().unwrap().to_owned();
                        assert_eq!(params["networkGeneration"], generation);
                        assert_eq!(params["useStun"], false);
                        let tx = signal_tx.clone();
                        let (stream, peer) = DataChannelStream::new(generation, None, move |s| { let _ = tx.send(s); }).unwrap();
                        peer.start(true).unwrap();
                        control = Some(peer);
                        let identity = identity.clone();
                        let id = negotiation.clone();
                        direct = Some(tokio::spawn(async move {
                            let mut tls = identity.accept_tls(stream).await.unwrap();
                            let hello: Value = read_json(&mut tls).await.unwrap().unwrap();
                            assert_eq!(hello["method"], "hello");
                            assert_eq!(hello["params"]["deviceId"], "phone");
                            assert_eq!(hello["params"]["deviceSecret"], "secret");
                            assert_eq!(hello["params"]["p2pNegotiationId"], id);
                            assert_eq!(hello["params"]["p2pNetworkGeneration"], generation);
                            write_json(&mut tls, &json!({"id":hello["id"],"result":{"computerId":"host","capabilities":["p2p.v1"]}})).await.unwrap();
                            let ping: Value = read_json(&mut tls).await.unwrap().unwrap();
                            assert_eq!(ping["method"], "ping");
                            write_json(&mut tls, &json!({"id":ping["id"],"result":{"ok":true}})).await.unwrap();
                            // Allow the client reader to consume the final reply before EOF.
                            tokio::time::sleep(Duration::from_millis(100)).await;
                        }));
                        json!({"negotiationId":negotiation,"networkGeneration":generation})
                    }
                    "p2p/signal" => {
                        assert_eq!(params["negotiationId"], negotiation);
                        assert_eq!(params["networkGeneration"], generation);
                        let peer = control.as_ref().unwrap();
                        for signal in params["signals"].as_array().unwrap() {
                            match signal["kind"].as_str().unwrap() {
                                "description" => peer.remote_description(generation, signal["sdp"].as_str().unwrap(), signal["type"].as_str().unwrap()).unwrap(),
                                "candidate" => peer.remote_candidate(generation, signal["candidate"].as_str().unwrap(), signal["mid"].as_str().unwrap()).unwrap(),
                                _ => panic!("unexpected signal"),
                            }
                        }
                        json!({"negotiationId":negotiation,"networkGeneration":generation})
                    }
                    "p2p/poll" => {
                        let signals = signal_rx.try_iter().take(32).map(|s| match s {
                            Signal::Description { sdp, kind, .. } => json!({"kind":"description","sdp":sdp,"type":kind}),
                            Signal::Candidate { candidate, mid, .. } => json!({"kind":"candidate","candidate":candidate,"mid":mid}),
                        }).collect::<Vec<_>>();
                        json!({"negotiationId":negotiation,"networkGeneration":generation,"signals":signals,"phase":"active"})
                    }
                    _ => panic!("unexpected signaling method"),
                };
                write_json(&mut old, &json!({"id":request["id"],"result":result})).await.unwrap();
            }
            direct.unwrap().await.unwrap();
            control.unwrap().close(false);
        });
    });
    let config = config.recv().unwrap();
    let old = PocketClient::new();
    old.connect(config.clone()).unwrap();
    old.request("hello".into(), "{}".into(), None, 5000)
        .unwrap();
    let peer = PocketClient::new();
    let hello = peer
        .connect_p2p(
            config,
            old.clone(),
            json!({"protocol":1,"deviceId":"phone","deviceSecret":"secret"}).to_string(),
            9,
            false,
        )
        .unwrap();
    assert_eq!(peer.active_route_kind().as_deref(), Some("p2p"));
    assert_eq!(
        serde_json::from_str::<Value>(&hello).unwrap()["computerId"],
        "host"
    );
    old.disconnect();
    let reply = peer
        .request("ping".into(), "{}".into(), None, 5000)
        .unwrap();
    assert_eq!(serde_json::from_str::<Value>(&reply).unwrap()["ok"], true);
    peer.disconnect();
    server.join().unwrap();
}
