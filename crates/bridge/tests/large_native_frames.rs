//! Large local transcripts must not tear down the desktop's app-server.
use serde_json::{Value, json};
use std::{path::PathBuf, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    net::TcpStream,
    process::Command,
};

const LARGE: usize = 17 * 1024 * 1024;

#[tokio::test]
async fn large_native_history_and_desktop_input_keep_the_same_process_alive() {
    let root = tempfile::tempdir().unwrap();
    let native = root.path().join(if cfg!(windows) {
        "fake-native.exe"
    } else {
        "fake-native"
    });
    let source =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake_lifecycle_native.rs");
    assert!(
        Command::new("rustc")
            .arg(source)
            .arg("-o")
            .arg(&native)
            .status()
            .await
            .unwrap()
            .success()
    );
    let gate = root.path().join("schema-ready");
    std::fs::write(&gate, b"ready").unwrap();
    let mut bridge = Command::new(env!("CARGO_BIN_EXE_pocket-bridge"))
        .arg("--original")
        .arg(&native)
        .args(["--", "app-server"])
        .env("POCKET_RUNTIME_DIR", root.path().join("runtimes"))
        .env("POCKET_TEST_SCHEMA_GATE", gate)
        .env("POCKET_TEST_LARGE_HISTORY", LARGE.to_string())
        .env_remove("POCKET_INSTALL_ROOT")
        .env_remove("POCKET_UPDATE_OPERATION")
        .env_remove("POCKET_UPDATE_RELEASE_FILE")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap();
    let mut input = bridge.stdin.take().unwrap();
    let mut output = BufReader::new(bridge.stdout.take().unwrap()).lines();
    for (id, method, params) in [
        (1, "initialize", json!({})),
        (
            2,
            "thread/read",
            json!({"threadId":"long","includeTurns":true}),
        ),
        (
            3,
            "thread/read",
            json!({"threadId":"small","includeTurns":false}),
        ),
        (4, "test/large-input", json!({"text":"x".repeat(LARGE)})),
        (
            5,
            "thread/read",
            json!({"threadId":"small","includeTurns":false}),
        ),
    ] {
        let request = format!("{}\n", json!({"id":id,"method":method,"params":params}));
        tokio::time::timeout(Duration::from_secs(10), input.write_all(request.as_bytes()))
            .await
            .unwrap()
            .unwrap();
        let line = tokio::time::timeout(Duration::from_secs(10), output.next_line())
            .await
            .expect("native response must remain readable")
            .unwrap()
            .expect("a large local frame must not close the native pipe");
        let reply: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(reply["id"], id);
        if id == 2 {
            assert_eq!(
                reply["result"]["thread"]["turns"][0]["items"][0]["text"]
                    .as_str()
                    .unwrap()
                    .len(),
                LARGE
            );
        }
        assert!(
            bridge.try_wait().unwrap().is_none(),
            "desktop proxy must stay alive"
        );
    }
    // A phone's read can return a large local transcript as well. Its own
    // oversized input must still close only that peer, never the desktop.
    let descriptor_path = std::fs::read_dir(root.path().join("runtimes"))
        .unwrap()
        .filter_map(Result::ok)
        .map(|entry| entry.path())
        .find(|path| path.extension().is_some_and(|ext| ext == "json"))
        .unwrap();
    let descriptor: Value =
        serde_json::from_slice(&std::fs::read(descriptor_path).unwrap()).unwrap();
    let stream = TcpStream::connect(("127.0.0.1", descriptor["port"].as_u64().unwrap() as u16))
        .await
        .unwrap();
    let (reader, mut writer) = stream.into_split();
    let mut replies = BufReader::new(reader).lines();
    writer
        .write_all(format!("{}\n", json!({"token":descriptor["token"]})).as_bytes())
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            writer
                .write_all(b"{\"id\":10,\"method\":\"pocket/status\"}\n")
                .await
                .unwrap();
            loop {
                let reply: Value =
                    serde_json::from_str(&replies.next_line().await.unwrap().unwrap()).unwrap();
                if reply["id"] == 10 {
                    if reply["result"]["schemaState"] == "ready" {
                        return;
                    }
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    writer.write_all(b"{\"id\":11,\"method\":\"thread/read\",\"params\":{\"threadId\":\"long\",\"includeTurns\":true}}\n").await.unwrap();
    let reply = tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            let reply: Value =
                serde_json::from_str(&replies.next_line().await.unwrap().unwrap()).unwrap();
            if reply["id"] == 11 {
                return reply;
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(
        reply["result"]["thread"]["turns"][0]["items"][0]["text"]
            .as_str()
            .unwrap()
            .len(),
        LARGE
    );
    let oversized = format!(
        "{}\n",
        json!({"id":12,"method":"pocket/status","params":{"text":"x".repeat(LARGE)}})
    );
    let _ = tokio::time::timeout(
        Duration::from_secs(5),
        writer.write_all(oversized.as_bytes()),
    )
    .await
    .unwrap();
    let closed = tokio::time::timeout(Duration::from_secs(5), replies.next_line())
        .await
        .unwrap();
    assert!(
        matches!(closed, Ok(None) | Err(_)),
        "remote request size limit must remain enforced"
    );
    input.write_all(b"{\"id\":13,\"method\":\"thread/read\",\"params\":{\"threadId\":\"small\",\"includeTurns\":false}}\n").await.unwrap();
    let line = tokio::time::timeout(Duration::from_secs(5), output.next_line())
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(serde_json::from_str::<Value>(&line).unwrap()["id"], 13);
    assert!(bridge.try_wait().unwrap().is_none());
    drop(input);
    assert!(
        tokio::time::timeout(Duration::from_secs(5), bridge.wait())
            .await
            .unwrap()
            .unwrap()
            .success()
    );
}
