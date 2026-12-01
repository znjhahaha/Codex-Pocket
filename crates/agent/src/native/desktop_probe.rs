//! Opt-in acceptance uses the production peer verifier, framing and initialize.
//! It cannot call Client, owner discovery, following, catalog or mutations.
use super::*;

async fn handshake<T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin>(pipe:T) -> &'static str {
    let mut channel=Channel::new(pipe,String::new());
    match tokio::time::timeout(Duration::from_secs(5),channel.initialize()).await {
        Ok(Ok(()))=>"accepted",
        Ok(Err(e)) if e.downcast_ref::<DesktopRejected>().is_some()=>"rejected",
        Ok(Err(e)) if e.downcast_ref::<std::io::Error>().is_some()=>"disconnected",
        Ok(Err(_))=>"invalid_response",
        Err(_)=>"timeout",
    }
}

#[cfg(target_os="macos")]
#[tokio::test]
#[ignore="Only scripts/macos/live-probe.sh on a disposable macOS CI runner"]
async fn signed_desktop_read_only() {
    // The harness owns launch and lifetime. No ambient desktop discovery is
    // permitted: bind the explicit isolated endpoint and exact child birth.
    assert_eq!(std::env::var("POCKET_MACOS_LIVE_PROBE").as_deref(),Ok("1"));
    let root=PathBuf::from(std::env::var_os("POCKET_MACOS_PROBE_ROOT").expect("probe root"));
    assert!(root.is_absolute());
    assert_eq!(root.canonicalize().unwrap(),root);
    let home=root.join("home/codex");
    let socket=home.join("ipc/ipc.sock");
    assert_eq!(std::env::var_os("CODEX_HOME"),Some(home.into_os_string()));
    assert_eq!(std::env::var_os("POCKET_CODEX_IPC_SOCKET"),Some(socket.into_os_string()));
    let app=PathBuf::from(std::env::var_os("POCKET_CODEX_APP").expect("probe app"));
    assert_eq!(app,root.join("ChatGPT.app"));
    // The harness retains its unreaped child throughout this call, so the PID
    // cannot be recycled between launch and this kernel birth capture.
    let pid=std::env::var("POCKET_MACOS_PROBE_PID").unwrap().parse().unwrap();
    let expected=NativeProcess::capture(pid).expect("launched process identity");
    let mut result=json!({"schema":1,"peer":"unverified","initialize":"not_attempted",
        "capabilities":{"legacyInitialize":false,"followerInventory":"unverified"},
        "status":"peer_verification_failed"});
    match tokio::time::timeout(Duration::from_secs(20),macos::connect_expected(Some(&expected))).await {
        Ok(Ok((pipe,_,version,_)))=>{
            // No server values, IDs, paths, accounts or arbitrary errors escape.
            if version.len()<=64 && version.bytes().all(|b|b.is_ascii_digit()||b==b'.') {
                result["version"]=json!(version);
            }
            result["peer"]=json!("authenticated_launched_process");
            let status=handshake(pipe).await;
            result["initialize"]=json!(status);
            result["capabilities"]["legacyInitialize"]=json!(status=="accepted");
            result["status"]=json!(match status {
                "accepted"=>"inventory_contract_unverified",
                "rejected"=>"initialize_rejected",
                "invalid_response"=>"initialize_protocol_mismatch",
                _=>"initialize_unconfirmed",
            });
        },
        Err(_)=>result["status"]=json!("peer_verification_timeout"),
        Ok(Err(_))=>{},
    }
    // A completed test is evidence collection, not a compatibility pass. The
    // harness reads status and returns a nonzero acceptance gate for gaps.
    let mut output=std::fs::OpenOptions::new().write(true).create_new(true)
        .open(root.join("adapter.json")).unwrap();
    std::io::Write::write_all(&mut output,serde_json::to_string(&result).unwrap().as_bytes()).unwrap();
}

async fn request(stream:&mut tokio::io::DuplexStream)->Value {
    let size=stream.read_u32_le().await.unwrap();
    let mut data=vec![0;size as usize];stream.read_exact(&mut data).await.unwrap();
    serde_json::from_slice(&data).unwrap()
}
async fn reply(stream:&mut tokio::io::DuplexStream,value:Value) {
    let bytes=serde_json::to_vec(&value).unwrap();
    stream.write_u32_le(bytes.len() as u32).await.unwrap();
    stream.write_all(&bytes).await.unwrap();
}

#[tokio::test]
async fn probe_sends_only_production_initialize_and_declines_discovery() {
    let (pipe,mut server)=tokio::io::duplex(4096);
    let peer=tokio::spawn(async move {
        let init=request(&mut server).await;
        assert_eq!(init["type"],"request");assert_eq!(init["method"],"initialize");
        assert_eq!(init["version"],0);assert_eq!(init["params"],json!({"clientType":"codex-pocket"}));
        assert!(init.get("targetClientId").is_none());
        reply(&mut server,json!({"type":"client-discovery-request","requestId":"discover"})).await;
        assert_eq!(request(&mut server).await,json!({"type":"client-discovery-response","requestId":"discover","response":{"canHandle":false}}));
        reply(&mut server,json!({"type":"response","requestId":init["requestId"],"method":"initialize","resultType":"success","result":{"clientId":"private-id"}})).await;
        let mut byte=[0];assert_eq!(server.read(&mut byte).await.unwrap(),0,"no inventory or mutation guessed");
    });
    assert_eq!(handshake(pipe).await,"accepted");peer.await.unwrap();
}

#[tokio::test]
async fn probe_sanitizes_rejection_and_refuses_malformed_success() {
    for (result_type,result,expected) in [
        ("error",json!({}),"rejected"),("success",json!({}),"invalid_response"),
        ("success",json!({"clientId":""}),"invalid_response"),
    ] {
        let (pipe,mut server)=tokio::io::duplex(4096);
        let peer=tokio::spawn(async move {
            let init=request(&mut server).await;
            reply(&mut server,json!({"type":"response","requestId":init["requestId"],"method":"initialize","resultType":result_type,"result":result,"error":"private credential must never be logged"})).await;
        });
        assert_eq!(handshake(pipe).await,expected);peer.await.unwrap();
    }
}

#[tokio::test(start_paused=true)]
async fn probe_times_out_without_retrying_or_falling_back() {
    let (pipe,_server)=tokio::io::duplex(4096);
    assert_eq!(handshake(pipe).await,"timeout");
}
