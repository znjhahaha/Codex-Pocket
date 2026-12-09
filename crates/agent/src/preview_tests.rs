use super::*;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

/// A dev server in miniature: one request per connection, answered by `page`.
async fn serve(page: fn(&str, &str, &str, &[u8], u16) -> (u16, Vec<(String, String)>, Vec<u8>)) -> u16 {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else { break };
            tokio::spawn(async move {
                let mut data = Vec::new();
                let mut buffer = [0u8; 8192];
                let end = loop {
                    let Ok(n) = stream.read(&mut buffer).await else { return };
                    if n == 0 { return }
                    data.extend_from_slice(&buffer[..n]);
                    if let Some(at) = data.windows(4).position(|w| w == b"\r\n\r\n") { break at + 4 }
                };
                let head = String::from_utf8_lossy(&data[..end]).to_string();
                let length = head.lines().find_map(|line| line.to_ascii_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap())).unwrap_or(0);
                while data.len() < end + length {
                    let Ok(n) = stream.read(&mut buffer).await else { return };
                    if n == 0 { break }
                    data.extend_from_slice(&buffer[..n]);
                }
                let mut first = head.lines().next().unwrap_or_default().split(' ');
                let (method, path) = (first.next().unwrap_or_default(), first.next().unwrap_or_default());
                let (status, headers, body) = page(method, path, &head, &data[end..], port);
                let mut reply = format!("HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n", body.len());
                for (name, value) in headers { reply.push_str(&format!("{name}: {value}\r\n")); }
                reply.push_str("\r\n");
                let _ = stream.write_all(reply.as_bytes()).await;
                let _ = stream.write_all(&body).await;
                let _ = stream.shutdown().await;
            });
        }
    });
    port
}
fn html(kind: &str) -> Vec<(String, String)> { vec![("Content-Type".into(), kind.into())] }
fn site(method: &str, path: &str, head: &str, body: &[u8], port: u16) -> (u16, Vec<(String, String)>, Vec<u8>) {
    match (method, path) {
        (_, "/") => (200, html("text/html; charset=utf-8"), "<html><head><title>  商店\n 首页 </title></head><body>你好</body></html>".into()),
        (_, "/logo.png") => (200, html("image/png"), vec![0x89, b'P', b'N', b'G', 0xff, 0xfe, 0, 1]),
        (_, "/big.js") => (200, html("text/javascript"), vec![b'x'; BODY_PART * 2 + 17]),
        (_, "/old") => (302, vec![("Location".into(), format!("http://localhost:{port}/new?a=1#top"))], Vec::new()),
        (_, "/away") => (302, vec![("Location".into(), "https://example.com/elsewhere".into())], Vec::new()),
        (_, "/events") => (200, html("text/event-stream"), b"data: 1\n\n".to_vec()),
        ("POST", "/echo") => (201, vec![("Content-Type".into(), "text/plain".into()), ("Set-Cookie".into(), "sid=1; Path=/".into())],
            format!("{}|{}", head.lines().filter(|l| ["host:", "origin:", "referer:", "accept-encoding:", "x-forwarded-for:", "x-kept:", "cookie:"]
                .iter().any(|name| l.to_ascii_lowercase().starts_with(name))).collect::<Vec<_>>().join(";"), String::from_utf8_lossy(body)).into_bytes()),
        _ => (404, html("text/plain"), b"missing".to_vec()),
    }
}
fn api(_: &str, _: &str, _: &str, _: &[u8], _: u16) -> (u16, Vec<(String, String)>, Vec<u8>) {
    (200, html("application/json"), b"{\"models\":[]}".to_vec())
}
fn code(result: Result<Value>) -> &'static str { crate::error::code(&result.unwrap_err()).as_str() }
async fn opened(previews: &Previews, port: u16) -> String {
    previews.request("phone", "preview/open", &json!({"port": port}), &[]).await.unwrap()["previewId"].as_str().unwrap().to_owned()
}

#[test]
fn ports_of_shells_databases_debuggers_and_pocket_itself_are_never_a_preview() {
    for port in [22, 445, 3306, 3389, 5432, 6379, 9222, 9229, 27017, 2375, 0] { assert!(refused(port, &[]), "{port}"); }
    for port in [3000, 4321, 5173, 8000, 8080, 8787] { assert!(!refused(port, &[]), "{port}"); }
    assert!(refused(43821, &[43821, 17892]) && refused(51000, &[51000]));
}

#[tokio::test]
async fn a_port_is_opened_only_when_it_is_allowed_listening_and_serves_a_page() {
    let previews = Previews::default();
    let port = serve(site).await;
    let open = previews.request("phone", "preview/open", &json!({"port": port}), &[]).await.unwrap();
    assert_eq!(open["port"], port);
    assert_eq!(open["title"], "商店 首页");
    assert!(uuid::Uuid::parse_str(open["previewId"].as_str().unwrap()).is_ok());
    // Reserved for Pocket, on the refused list, not a port, or anything beside the port.
    assert_eq!(code(previews.request("phone", "preview/open", &json!({"port": port}), &[port]).await), "rejected");
    assert_eq!(code(previews.request("phone", "preview/open", &json!({"port": 5432}), &[]).await), "rejected");
    for bad in [json!({"port": 70000}), json!({"port": "5173"}), json!({}), json!({"port": port, "host": "192.168.1.1"}), json!({"port": port, "url": "http://example.com"})] {
        assert_eq!(code(previews.request("phone", "preview/open", &bad, &[]).await), "invalid_params", "{bad}");
    }
    // Nothing listening.
    let closed = { let l = std::net::TcpListener::bind("127.0.0.1:0").unwrap(); l.local_addr().unwrap().port() };
    assert_eq!(code(previews.request("phone", "preview/open", &json!({"port": closed}), &[]).await), "not_found");
    // An API answers, but not with a page: it is not a preview.
    let json = serve(api).await;
    assert_eq!(code(previews.request("phone", "preview/open", &json!({"port": json}), &[]).await), "rejected");
}

#[tokio::test]
async fn requests_reach_only_the_previews_own_server_as_localhost() {
    let previews = Previews::default();
    let port = serve(site).await;
    let id = opened(&previews, port).await;
    let page = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/"}), &[]).await.unwrap();
    assert_eq!(page["status"], 200);
    assert!(page["text"].as_str().unwrap().contains("你好"));
    assert!(page["headers"].as_array().unwrap().iter().any(|h| h[0] == "content-type" && h[1] == "text/html; charset=utf-8"));
    assert!(!page["headers"].as_array().unwrap().iter().any(|h| h[0] == "content-length" || h[0] == "connection"));
    // Bytes that are not text keep their bytes.
    let image = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/logo.png"}), &[]).await.unwrap();
    assert_eq!(STANDARD.decode(image["base64"].as_str().unwrap()).unwrap(), vec![0x89, b'P', b'N', b'G', 0xff, 0xfe, 0, 1]);
    assert!(image.get("text").is_none());
    // The server sees itself named; what the phone called it, and headers a page could aim past it with, are gone.
    let echo = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "POST", "path": "/echo",
        "headers": [["Host", "127.0.0.1:40111"], ["Origin", "http://127.0.0.1:40111"], ["Referer", "http://127.0.0.1:40111/cart?x=1"],
            ["Accept-Encoding", "gzip, br"], ["X-Forwarded-For", "10.0.0.9"], ["X-Kept", "yes"], ["Cookie", "sid=1"]],
        "body": STANDARD.encode("名字=值")}), &[]).await.unwrap();
    assert_eq!(echo["status"], 201);
    let seen = echo["text"].as_str().unwrap().to_ascii_lowercase();
    assert!(seen.contains(&format!("host: localhost:{port}")), "{seen}");
    assert!(seen.contains(&format!("origin: http://localhost:{port}")), "{seen}");
    assert!(seen.contains(&format!("referer: http://localhost:{port}/cart?x=1")), "{seen}");
    assert!(seen.contains("x-kept: yes") && seen.contains("cookie: sid=1"), "{seen}");
    assert!(!seen.contains("accept-encoding") && !seen.contains("x-forwarded-for") && !seen.contains("40111"), "{seen}");
    assert!(echo["text"].as_str().unwrap().ends_with("|名字=值"));
    assert!(echo["headers"].as_array().unwrap().iter().any(|h| h[0] == "set-cookie" && h[1] == "sid=1; Path=/"));
    // A redirect to the server's own address stays in the preview; one that leaves is handed back as it is.
    let moved = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/old"}), &[]).await.unwrap();
    assert_eq!(moved["status"], 302);
    assert!(moved["headers"].as_array().unwrap().iter().any(|h| h[0] == "location" && h[1] == "/new?a=1#top"));
    let away = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/away"}), &[]).await.unwrap();
    assert!(away["headers"].as_array().unwrap().iter().any(|h| h[0] == "location" && h[1] == "https://example.com/elsewhere"));
    // A stream that never ends is refused in words, not waited for.
    let events = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/events"}), &[]).await.unwrap();
    assert_eq!(events["status"], 502);
    // Paths that try to name another host, methods that are not a browser's, and headers with line breaks.
    for path in ["http://example.com/", "@example.com/", "", "/a b", "/a\r\nHost: x", "/\\\\example.com/"] {
        assert_eq!(code(previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": path}), &[]).await), "invalid_params", "{path:?}");
    }
    assert_eq!(code(previews.request("phone", "preview/http", &json!({"previewId": id, "method": "CONNECT", "path": "/"}), &[]).await), "invalid_params");
    assert_eq!(code(previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/", "headers": [["x", "a\r\nb"]]}), &[]).await), "invalid_params");
    // "//host" after the slash is still only a path on this server.
    for path in ["/@example.com//x", "//example.com/", "/..//..//etc/passwd"] {
        let odd = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": path}), &[]).await.unwrap();
        assert_eq!(odd["status"], 404, "{path}");
    }
}

#[tokio::test]
async fn a_large_body_arrives_in_parts_and_a_preview_belongs_to_its_device() {
    let previews = Previews::default();
    let port = serve(site).await;
    let id = opened(&previews, port).await;
    let first = previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/big.js"}), &[]).await.unwrap();
    assert_eq!(first["totalBytes"], BODY_PART * 2 + 17);
    let mut bytes = STANDARD.decode(first["base64"].as_str().unwrap()).unwrap();
    let body = first["bodyId"].as_str().unwrap();
    // Another paired device cannot read it, or use the preview at all.
    assert_eq!(code(previews.request("other", "preview/body", &json!({"bodyId": body, "offset": 0}), &[]).await), "not_found");
    assert_eq!(code(previews.request("other", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/"}), &[]).await), "not_found");
    loop {
        let part = previews.request("phone", "preview/body", &json!({"bodyId": body, "offset": bytes.len()}), &[]).await.unwrap();
        bytes.extend(STANDARD.decode(part["base64"].as_str().unwrap()).unwrap());
        if part["eof"] == true { break }
    }
    assert_eq!(bytes.len(), BODY_PART * 2 + 17);
    assert!(bytes.iter().all(|b| *b == b'x'));
    assert_eq!(code(previews.request("phone", "preview/body", &json!({"bodyId": body, "offset": 0}), &[]).await), "not_found");
    // Closing is the owner's; afterwards the preview is gone.
    previews.request("other", "preview/close", &json!({"previewId": id}), &[]).await.unwrap();
    assert_eq!(previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/"}), &[]).await.unwrap()["status"], 200);
    previews.request("phone", "preview/close", &json!({"previewId": id}), &[]).await.unwrap();
    assert_eq!(code(previews.request("phone", "preview/http", &json!({"previewId": id, "method": "GET", "path": "/"}), &[]).await), "not_found");
    // Opening the same port again replaces the old preview instead of piling up.
    let a = opened(&previews, port).await;
    let b = opened(&previews, port).await;
    assert_ne!(a, b);
    assert_eq!(code(previews.request("phone", "preview/http", &json!({"previewId": a, "method": "GET", "path": "/"}), &[]).await), "not_found");
}

/// A page on `/` and a socket on `/hmr` that greets, echoes, and names the host and protocol it was asked for.
async fn hot_server() -> u16 {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    tokio::spawn(async move {
        loop {
            let Ok((mut stream, _)) = listener.accept().await else { break };
            tokio::spawn(async move {
                let mut peek = [0u8; 1024];
                let n = stream.peek(&mut peek).await.unwrap_or(0);
                let head = String::from_utf8_lossy(&peek[..n]).to_string();
                if !head.to_ascii_lowercase().contains("upgrade: websocket") {
                    let mut sink = [0u8; 4096];
                    let _ = stream.read(&mut sink).await;
                    let body = "<html><title>热更新</title></html>";
                    let _ = stream.write_all(format!("HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len()).as_bytes()).await;
                    return;
                }
                let mut seen = String::new();
                let callback = |request: &tokio_tungstenite::tungstenite::handshake::server::Request, mut response: tokio_tungstenite::tungstenite::handshake::server::Response| {
                    seen = format!("{}|{}|{}|{}", request.uri(), request.headers()["host"].to_str().unwrap(), request.headers()["origin"].to_str().unwrap(),
                        request.headers().get("sec-websocket-protocol").and_then(|v| v.to_str().ok()).unwrap_or(""));
                    if request.headers().contains_key("sec-websocket-protocol") { response.headers_mut().insert("sec-websocket-protocol", "vite-hmr".parse().unwrap()); }
                    Ok(response)
                };
                let Ok(mut socket) = tokio_tungstenite::accept_hdr_async(stream, callback).await else { return };
                let _ = socket.send(Message::Text(seen.into())).await;
                while let Some(Ok(message)) = socket.next().await {
                    match message {
                        Message::Text(text) if text.as_str() == "bye" => { let _ = socket.close(None).await; break }
                        Message::Text(text) => { let _ = socket.send(Message::Text(format!("echo:{text}").into())).await; }
                        Message::Binary(bytes) => { let _ = socket.send(Message::Binary(bytes)).await; }
                        _ => {}
                    }
                }
            });
        }
    });
    port
}

#[tokio::test]
async fn a_socket_carries_hot_reload_both_ways_and_reading_waits_for_the_next_message() {
    let previews = Previews::default();
    let port = hot_server().await;
    let id = opened(&previews, port).await;
    let open = previews.request("phone", "preview/ws/open", &json!({"previewId": id, "path": "/hmr?token=abc", "protocols": ["vite-hmr"]}), &[]).await.unwrap();
    assert_eq!(open["protocol"], "vite-hmr");
    let socket = open["socketId"].as_str().unwrap().to_owned();
    let hello = previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 5000}), &[]).await.unwrap();
    assert_eq!(hello["messages"][0]["text"], format!("/hmr?token=abc|localhost:{port}|http://localhost:{port}|vite-hmr"));
    // Nothing waiting: the read returns empty when its time is up, and at once when something comes.
    let started = Instant::now();
    let empty = previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 150}), &[]).await.unwrap();
    assert_eq!(empty["messages"], json!([]));
    assert!(started.elapsed() >= Duration::from_millis(140));
    let waiting = { let previews = previews.clone(); let socket = socket.clone();
        tokio::spawn(async move { previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 20_000}), &[]).await }) };
    tokio::time::sleep(Duration::from_millis(50)).await;
    let started = Instant::now();
    previews.request("phone", "preview/ws/send", &json!({"socketId": socket, "text": "更新"}), &[]).await.unwrap();
    let reply = waiting.await.unwrap().unwrap();
    assert_eq!(reply["messages"][0]["text"], "echo:更新");
    assert!(started.elapsed() < Duration::from_secs(3));
    previews.request("phone", "preview/ws/send", &json!({"socketId": socket, "base64": STANDARD.encode([0u8, 255, 7])}), &[]).await.unwrap();
    let binary = previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 5000}), &[]).await.unwrap();
    assert_eq!(binary["messages"][0]["base64"], STANDARD.encode([0u8, 255, 7]));
    // Not another device's, and not both kinds of message at once.
    assert_eq!(code(previews.request("other", "preview/ws/send", &json!({"socketId": socket, "text": "x"}), &[]).await), "not_found");
    assert_eq!(code(previews.request("phone", "preview/ws/send", &json!({"socketId": socket, "text": "x", "base64": "eA=="}), &[]).await), "invalid_params");
    // The server closing is told once, and then the socket is gone.
    previews.request("phone", "preview/ws/send", &json!({"socketId": socket, "text": "bye"}), &[]).await.unwrap();
    let closed = previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 5000}), &[]).await.unwrap();
    assert!(closed["closed"].is_object(), "{closed}");
    assert_eq!(code(previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 10}), &[]).await), "not_found");
    // A socket of a closed preview is closed with it, and a read that was waiting on it returns at once.
    let again = previews.request("phone", "preview/ws/open", &json!({"previewId": id, "path": "/hmr"}), &[]).await.unwrap()["socketId"].as_str().unwrap().to_owned();
    previews.request("phone", "preview/ws/read", &json!({"socketId": again, "waitMillis": 5000}), &[]).await.unwrap();
    let waiting = { let previews = previews.clone(); let socket = again.clone();
        tokio::spawn(async move { previews.request("phone", "preview/ws/read", &json!({"socketId": socket, "waitMillis": 20_000}), &[]).await }) };
    tokio::time::sleep(Duration::from_millis(50)).await;
    let started = Instant::now();
    previews.request("phone", "preview/close", &json!({"previewId": id}), &[]).await.unwrap();
    assert!(waiting.await.unwrap().unwrap()["closed"].is_object());
    assert!(started.elapsed() < Duration::from_secs(3));
    assert_eq!(code(previews.request("phone", "preview/ws/send", &json!({"socketId": again, "text": "x"}), &[]).await), "not_found");
    assert_eq!(code(previews.request("phone", "preview/ws/open", &json!({"previewId": id, "path": "/hmr"}), &[]).await), "not_found");
}

#[tokio::test]
async fn the_broker_answers_preview_requests_for_a_paired_device_and_advertises_them() {
    let temp = tempfile::tempdir().unwrap();
    let (broker, _) = crate::broker::Broker::open(crate::config::Config::create("wss://example.org/pocket".into()).unwrap(), temp.path().into()).unwrap();
    crate::storage::atomic_write(&temp.path().join("pairing.json"),
        &serde_json::to_vec(&json!({"tokenHash": crate::auth::hash("pair"), "expiresAt": crate::storage::now() + 60})).unwrap()).unwrap();
    broker.pair(&json!({"pairingToken": "pair", "deviceId": "phone", "deviceName": "Phone"})).await.unwrap();
    assert!(broker.hello().await["capabilities"].as_array().unwrap().contains(&json!(CAPABILITY)));
    let port = serve(site).await;
    let open = broker.request("phone", "preview/open", json!({"port": port})).await.unwrap();
    let page = broker.request("phone", "preview/http", json!({"previewId": open["previewId"], "method": "GET", "path": "/"})).await.unwrap();
    assert_eq!(page["status"], 200);
    // Pocket's own LAN and gateway ports are refused whatever is listening there; an unpaired device gets nothing.
    assert_eq!(crate::error::code(&broker.request("phone", "preview/open", json!({"port": 43821})).await.unwrap_err()).as_str(), "rejected");
    assert_eq!(crate::error::code(&broker.request("stranger", "preview/open", json!({"port": port})).await.unwrap_err()).as_str(), "revoked");
}
