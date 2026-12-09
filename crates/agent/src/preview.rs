//! A page served on this computer, looked at from the paired phone.
//!
//! The phone names a port; everything else is fixed here. Requests go to the loopback
//! address only (`127.0.0.1` or `::1`, never a name that is resolved), never to Pocket's own
//! ports or to the ports administration and databases listen on, and only once the port has
//! answered `GET /` with a page. Redirects are handed back, not followed. Nothing is written to
//! disk and nothing is kept once a preview has been idle. See docs/WIRE.md, "Page preview".
use crate::error::{Code, classify};
use anyhow::{Result, anyhow};
use base64::{Engine, engine::general_purpose::STANDARD};
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use std::{
    collections::{HashMap, VecDeque},
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use tokio::sync::{Notify, mpsc};
use tokio_tungstenite::tungstenite::{Message, client::IntoClientRequest, http::HeaderValue};

pub const CAPABILITY: &str = "preview.v1";
const MAX_PREVIEWS: usize = 4;
const MAX_SOCKETS: usize = 8;
const IDLE: Duration = Duration::from_secs(30 * 60);
/// A reply carries at most this much of a body; the rest is fetched with `preview/body`.
const BODY_PART: usize = 3 * 1024 * 1024;
const MAX_BODY: usize = 64 * 1024 * 1024;
const MAX_REQUEST_BODY: usize = 8 * 1024 * 1024;
const BODY_KEPT: Duration = Duration::from_secs(90);
const MAX_PATH: usize = 8192;
const INBOX_BYTES: usize = 4 * 1024 * 1024;
const READ_WAIT: Duration = Duration::from_secs(25);

/// Ports that are never a page to look at: remote shells and desktops, mail, file sharing,
/// databases, caches, container and cluster control, and debuggers that execute what they are
/// sent. A dev server on one of these can be moved; opening them to a phone cannot be undone.
const REFUSED: &[u16] = &[
    20, 21, 22, 23, 25, 53, 69, 88, 110, 111, 135, 137, 138, 139, 143, 161, 389, 445, 465, 514, 587,
    636, 873, 993, 995, 1433, 1434, 1521, 2049, 2375, 2376, 2379, 2380, 3306, 3389, 4369, 5432,
    5672, 5900, 5901, 5902, 5903, 5984, 5985, 5986, 6379, 6443, 7001, 7687, 9042, 9092, 9200, 9222,
    9229, 9230, 9300, 10250, 11211, 15672, 26379, 27017, 27018, 27019, 50070,
];

pub fn refused(port: u16, reserved: &[u16]) -> bool {
    port == 0 || REFUSED.contains(&port) || reserved.contains(&port)
}

struct Preview {
    device: String,
    port: u16,
    host: IpAddr,
    used: Instant,
}
struct Body {
    device: String,
    bytes: Arc<Vec<u8>>,
    created: Instant,
}
#[derive(Default)]
struct Inbox {
    messages: VecDeque<Value>,
    bytes: usize,
    closed: Option<Value>,
}
struct Socket {
    device: String,
    preview: String,
    out: mpsc::Sender<Message>,
    inbox: Mutex<Inbox>,
    arrived: Notify,
    task: Mutex<Option<tokio::task::AbortHandle>>,
}
impl Drop for Socket {
    fn drop(&mut self) {
        if let Some(task) = self.task.lock().unwrap_or_else(|e| e.into_inner()).take() {
            task.abort();
        }
    }
}
#[derive(Default)]
struct Inner {
    previews: HashMap<String, Preview>,
    bodies: HashMap<String, Body>,
    sockets: HashMap<String, Arc<Socket>>,
}
impl Inner {
    /// Let go of the sockets `gone` names. A read that is waiting on one is told at once that it
    /// has closed, instead of sitting out its wait.
    fn close_sockets(&mut self, gone: impl Fn(&str, &Socket) -> bool) {
        self.sockets.retain(|id, socket| {
            if !gone(id, socket) { return true }
            socket.inbox.lock().unwrap_or_else(|e| e.into_inner()).closed.get_or_insert_with(|| json!({"code": 1000}));
            socket.arrived.notify_waiters();
            false
        });
    }
}

#[derive(Clone)]
pub struct Previews {
    inner: Arc<Mutex<Inner>>,
    client: reqwest::Client,
}
impl Default for Previews {
    fn default() -> Self {
        Self {
            inner: Default::default(),
            // No proxy from the environment, no redirects followed, no cookies kept here.
            client: reqwest::Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .connect_timeout(Duration::from_secs(3))
                .timeout(Duration::from_secs(30))
                .build()
                .expect("loopback HTTP client"),
        }
    }
}

fn invalid(message: &'static str) -> anyhow::Error {
    classify(anyhow!(message), Code::InvalidParams)
}
fn gone() -> anyhow::Error {
    classify(anyhow!("Preview is closed"), Code::NotFound)
}
fn text<'a>(p: &'a Value, key: &str) -> Result<&'a str> {
    p[key].as_str().filter(|v| !v.is_empty()).ok_or_else(|| invalid("Missing preview field"))
}
fn origin(host: IpAddr, port: u16) -> String {
    format!("{}", SocketAddr::new(host, port))
}
/// What the server is told it is called: dev servers refuse hosts they do not know.
fn named(port: u16) -> String {
    format!("localhost:{port}")
}
/// A path and query as the browser sent them. It can only ever name something on the preview's
/// own port: the URL built from it is parsed again and its host and port compared.
fn target(scheme: &str, host: IpAddr, port: u16, path: &str) -> Result<url::Url> {
    if !path.starts_with('/') || path.len() > MAX_PATH || path.bytes().any(|b| b < 0x21 || b == 0x7f || b == b'\\') {
        return Err(invalid("Invalid preview path"));
    }
    let url = url::Url::parse(&format!("{scheme}://{}{path}", origin(host, port))).map_err(|_| invalid("Invalid preview path"))?;
    let same = url.port_or_known_default() == Some(port)
        && url.username().is_empty()
        && url.password().is_none()
        && match url.host() {
            Some(url::Host::Ipv4(ip)) => IpAddr::V4(ip) == host,
            Some(url::Host::Ipv6(ip)) => IpAddr::V6(ip) == host,
            _ => false,
        };
    if !same {
        return Err(invalid("Invalid preview path"));
    }
    Ok(url)
}
/// Headers the two ends set for themselves, and the ones that would let a page reach past it.
fn forwarded(name: &str) -> bool {
    !matches!(
        name,
        "host" | "connection" | "upgrade" | "keep-alive" | "te" | "trailer" | "transfer-encoding" | "content-length"
            | "accept-encoding" | "proxy-authorization" | "proxy-connection" | "forwarded" | "via" | "expect"
    ) && !name.starts_with("x-forwarded-")
        && !name.starts_with("sec-websocket-")
        && !name.starts_with(':')
}
fn pairs(p: &Value) -> Result<Vec<(String, String)>> {
    let Some(rows) = p.get("headers") else { return Ok(Vec::new()) };
    let rows = rows.as_array().filter(|rows| rows.len() <= 96).ok_or_else(|| invalid("Invalid preview headers"))?;
    let mut total = 0;
    let mut result = Vec::with_capacity(rows.len());
    for row in rows {
        let (Some(name), Some(value)) = (row[0].as_str(), row[1].as_str()) else { return Err(invalid("Invalid preview headers")) };
        total += name.len() + value.len();
        if total > 32 * 1024 || name.is_empty() || value.bytes().any(|b| b == b'\r' || b == b'\n' || b == 0) {
            return Err(invalid("Invalid preview headers"));
        }
        result.push((name.to_ascii_lowercase(), value.to_owned()));
    }
    Ok(result)
}
/// `Origin` and `Referer` name the phone's own loopback address; the server is shown its own.
fn rewritten(name: &str, value: &str, port: u16) -> String {
    if name != "origin" && name != "referer" {
        return value.to_owned();
    }
    match url::Url::parse(value) {
        Ok(url) if name == "origin" => format!("{}://{}", url.scheme(), named(port)),
        Ok(url) => format!("{}://{}{}{}", url.scheme(), named(port), url.path(), url.query().map(|q| format!("?{q}")).unwrap_or_default()),
        Err(_) => value.to_owned(),
    }
}
/// A redirect to the server's own address stays inside the preview; anything else is the browser's to refuse.
fn location(value: &str, port: u16) -> String {
    let Ok(url) = url::Url::parse(value) else { return value.to_owned() };
    let own = matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]" | "0.0.0.0")) && url.port_or_known_default() == Some(port);
    if !own {
        return value.to_owned();
    }
    format!("{}{}{}", url.path(), url.query().map(|q| format!("?{q}")).unwrap_or_default(), url.fragment().map(|f| format!("#{f}")).unwrap_or_default())
}
fn title(html: &[u8]) -> Option<String> {
    let head = String::from_utf8_lossy(&html[..html.len().min(64 * 1024)]);
    let lower = head.to_ascii_lowercase();
    let start = lower.find("<title")?;
    let open = start + lower[start..].find('>')? + 1;
    let end = open + lower[open..].find("</title")?;
    let name: String = head.get(open..end)?.split_whitespace().collect::<Vec<_>>().join(" ");
    (!name.is_empty()).then(|| name.chars().take(80).collect())
}

impl Previews {
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
    fn expire(inner: &mut Inner) {
        let now = Instant::now();
        inner.previews.retain(|_, p| now.duration_since(p.used) < IDLE);
        inner.bodies.retain(|_, b| now.duration_since(b.created) < BODY_KEPT);
        let alive: Vec<String> = inner.previews.keys().cloned().collect();
        inner.close_sockets(|_, socket| !alive.contains(&socket.preview));
    }
    /// The preview a request names, if it is this device's and still open; using it keeps it open.
    fn preview(&self, device: &str, p: &Value) -> Result<(String, u16, IpAddr)> {
        let id = text(p, "previewId")?;
        let mut inner = self.lock();
        Self::expire(&mut inner);
        let preview = inner.previews.get_mut(id).filter(|preview| preview.device == device).ok_or_else(gone)?;
        preview.used = Instant::now();
        Ok((id.to_owned(), preview.port, preview.host))
    }
    fn socket(&self, device: &str, p: &Value) -> Result<Arc<Socket>> {
        let id = text(p, "socketId")?;
        let mut inner = self.lock();
        let socket = inner.sockets.get(id).filter(|socket| socket.device == device).cloned().ok_or_else(gone)?;
        if let Some(preview) = inner.previews.get_mut(&socket.preview) {
            preview.used = Instant::now();
        }
        Ok(socket)
    }

    pub async fn request(&self, device: &str, method: &str, p: &Value, reserved: &[u16]) -> Result<Value> {
        match method {
            "preview/open" => self.open(device, p, reserved).await,
            "preview/http" => self.http(device, p).await,
            "preview/body" => self.body(device, p),
            "preview/ws/open" => self.ws_open(device, p).await,
            "preview/ws/send" => self.ws_send(device, p).await,
            "preview/ws/read" => self.ws_read(device, p).await,
            "preview/ws/close" => {
                let id = text(p, "socketId")?;
                let mut inner = self.lock();
                inner.close_sockets(|key, socket| key == id && socket.device == device);
                Ok(json!({}))
            }
            "preview/close" => {
                let id = text(p, "previewId")?;
                let mut inner = self.lock();
                if inner.previews.get(id).is_some_and(|preview| preview.device == device) {
                    inner.previews.remove(id);
                    inner.close_sockets(|_, socket| socket.preview == id);
                }
                Ok(json!({}))
            }
            _ => Err(classify(anyhow!("Unsupported preview operation"), Code::Unsupported)),
        }
    }

    async fn open(&self, device: &str, p: &Value, reserved: &[u16]) -> Result<Value> {
        if p.as_object().is_none_or(|o| o.keys().any(|k| k != "port")) {
            return Err(invalid("A preview is opened by its port alone"));
        }
        let port = p["port"].as_u64().filter(|port| (1..=65535).contains(port)).ok_or_else(|| invalid("Invalid preview port"))? as u16;
        if refused(port, reserved) {
            return Err(classify(anyhow!("This port is not offered for preview"), Code::Rejected));
        }
        // Node listens on `::1` alone as often as on `127.0.0.1`: whichever answers is the server.
        let mut host = None;
        for candidate in [IpAddr::V4(Ipv4Addr::LOCALHOST), IpAddr::V6(Ipv6Addr::LOCALHOST)] {
            let connect = tokio::net::TcpStream::connect(SocketAddr::new(candidate, port));
            if matches!(tokio::time::timeout(Duration::from_millis(1500), connect).await, Ok(Ok(_))) {
                host = Some(candidate);
                break;
            }
        }
        let host = host.ok_or_else(|| classify(anyhow!("Nothing is listening on this port"), Code::NotFound))?;
        // Only a port that serves a page is a preview. An API, a proxy or a database's HTTP face
        // answers `/` with something else and is left alone.
        let mut path = "/".to_owned();
        let mut page = None;
        for _ in 0..4 {
            let response = self.client.get(target("http", host, port, &path)?)
                .header(reqwest::header::HOST, named(port)).header(reqwest::header::ACCEPT, "text/html")
                .send().await.map_err(|_| classify(anyhow!("The port did not answer as a web server"), Code::Rejected))?;
            if response.status().is_redirection()
                && let Some(next) = response.headers().get(reqwest::header::LOCATION).and_then(|v| v.to_str().ok())
            {
                let next = location(next, port);
                if next.starts_with('/') { path = next; continue; }
                break;
            }
            let html = response.headers().get(reqwest::header::CONTENT_TYPE).and_then(|v| v.to_str().ok())
                .is_some_and(|kind| kind.to_ascii_lowercase().contains("html"));
            if html {
                let mut head = Vec::new();
                let mut response = response;
                while head.len() < 64 * 1024 && let Ok(Some(chunk)) = response.chunk().await { head.extend_from_slice(&chunk); }
                page = Some(title(&head));
            }
            break;
        }
        let Some(name) = page else {
            return Err(classify(anyhow!("The port does not serve a page"), Code::Rejected));
        };
        let id = uuid::Uuid::new_v4().to_string();
        let mut inner = self.lock();
        Self::expire(&mut inner);
        // A reopened port replaces its old preview; beyond that the least recently used one goes.
        let stale: Vec<String> = inner.previews.iter().filter(|(_, v)| v.device == device && v.port == port).map(|(k, _)| k.clone()).collect();
        for key in stale { inner.previews.remove(&key); inner.close_sockets(|_, socket| socket.preview == key); }
        while inner.previews.values().filter(|v| v.device == device).count() >= MAX_PREVIEWS {
            let Some(oldest) = inner.previews.iter().filter(|(_, v)| v.device == device).min_by_key(|(_, v)| v.used).map(|(k, _)| k.clone()) else { break };
            inner.previews.remove(&oldest);
            inner.close_sockets(|_, socket| socket.preview == oldest);
        }
        inner.previews.insert(id.clone(), Preview { device: device.into(), port, host, used: Instant::now() });
        Ok(json!({"previewId": id, "port": port, "title": name, "path": path}))
    }

    async fn http(&self, device: &str, p: &Value) -> Result<Value> {
        let (_, port, host) = self.preview(device, p)?;
        let method = text(p, "method")?;
        let method = match method {
            "GET" | "HEAD" | "POST" | "PUT" | "PATCH" | "DELETE" | "OPTIONS" => reqwest::Method::from_bytes(method.as_bytes())?,
            _ => return Err(invalid("Unsupported preview method")),
        };
        let url = target("http", host, port, text(p, "path")?)?;
        let mut request = self.client.request(method, url).header(reqwest::header::HOST, named(port));
        for (name, value) in pairs(p)? {
            if forwarded(&name) {
                request = request.header(name.as_str(), rewritten(&name, &value, port));
            }
        }
        if let Some(body) = p.get("body") {
            let body = body.as_str().filter(|b| b.len() <= MAX_REQUEST_BODY / 3 * 4 + 4).and_then(|b| STANDARD.decode(b).ok())
                .filter(|b| b.len() <= MAX_REQUEST_BODY).ok_or_else(|| invalid("Invalid preview body"))?;
            request = request.body(body);
        }
        let mut response = match request.send().await {
            Ok(response) => response,
            // The server went away or took too long: the page is told so, the tunnel stays up.
            Err(error) => return Ok(json!({"status": if error.is_timeout() { 504 } else { 502 }, "headers": [["content-type", "text/plain; charset=utf-8"]],
                "text": if error.is_timeout() { "The server on the computer did not answer in time." } else { "The server on the computer is not answering." }})),
        };
        let status = response.status().as_u16();
        let mut headers = Vec::new();
        let mut stream = false;
        for (name, value) in response.headers() {
            let name = name.as_str();
            let Ok(value) = value.to_str() else { continue };
            if matches!(name, "connection" | "keep-alive" | "transfer-encoding" | "content-length" | "upgrade" | "proxy-authenticate" | "trailer") { continue; }
            if name == "content-type" && value.to_ascii_lowercase().starts_with("text/event-stream") { stream = true; }
            headers.push(json!([name, if name == "location" { location(value, port) } else { value.to_owned() }]));
        }
        if stream {
            // A stream that never ends cannot be a reply. Hot reload uses the WebSocket instead.
            return Ok(json!({"status": 502, "headers": [["content-type", "text/plain; charset=utf-8"], ["x-pocket-preview", "stream-unsupported"]],
                "text": "Event streams are not carried by the preview."}));
        }
        let mut bytes = Vec::new();
        loop {
            match response.chunk().await {
                Ok(Some(chunk)) => {
                    if bytes.len() + chunk.len() > MAX_BODY {
                        return Ok(json!({"status": 502, "headers": [["content-type", "text/plain; charset=utf-8"]], "text": "The response is too large for the preview."}));
                    }
                    bytes.extend_from_slice(&chunk);
                }
                Ok(None) => break,
                Err(_) => return Ok(json!({"status": 502, "headers": [["content-type", "text/plain; charset=utf-8"]], "text": "The server on the computer stopped answering."})),
            }
        }
        let mut reply = json!({"status": status, "headers": headers, "totalBytes": bytes.len()});
        if bytes.len() <= BODY_PART {
            // Text travels as text: the tunnel compresses it far better than its base64.
            match String::from_utf8(bytes) {
                Ok(text) => reply["text"] = json!(text),
                Err(error) => reply["base64"] = json!(STANDARD.encode(error.as_bytes())),
            }
            return Ok(reply);
        }
        reply["base64"] = json!(STANDARD.encode(&bytes[..BODY_PART]));
        let id = uuid::Uuid::new_v4().to_string();
        reply["bodyId"] = json!(id);
        let mut inner = self.lock();
        Self::expire(&mut inner);
        inner.bodies.insert(id, Body { device: device.into(), bytes: Arc::new(bytes), created: Instant::now() });
        Ok(reply)
    }

    fn body(&self, device: &str, p: &Value) -> Result<Value> {
        let id = text(p, "bodyId")?;
        let offset = p["offset"].as_u64().ok_or_else(|| invalid("Invalid preview offset"))? as usize;
        let mut inner = self.lock();
        let body = inner.bodies.get(id).filter(|body| body.device == device).ok_or_else(gone)?;
        if offset > body.bytes.len() {
            return Err(invalid("Invalid preview offset"));
        }
        let end = (offset + BODY_PART).min(body.bytes.len());
        let reply = json!({"base64": STANDARD.encode(&body.bytes[offset..end]), "offset": offset, "eof": end == body.bytes.len()});
        if end == body.bytes.len() {
            inner.bodies.remove(id);
        }
        Ok(reply)
    }

    async fn ws_open(&self, device: &str, p: &Value) -> Result<Value> {
        let (preview, port, host) = self.preview(device, p)?;
        let url = target("ws", host, port, text(p, "path")?)?;
        let mut request = url.as_str().into_client_request().map_err(|_| invalid("Invalid preview path"))?;
        let name = named(port);
        request.headers_mut().insert("host", HeaderValue::from_str(&name)?);
        request.headers_mut().insert("origin", HeaderValue::from_str(&format!("http://{name}"))?);
        if let Some(protocols) = p.get("protocols") {
            let list = protocols.as_array().filter(|list| list.len() <= 8).ok_or_else(|| invalid("Invalid preview protocols"))?;
            let names: Vec<&str> = list.iter().filter_map(Value::as_str).filter(|v| !v.is_empty() && v.len() <= 128 && v.bytes().all(|b| b.is_ascii_graphic() && b != b',')).collect();
            if names.len() != list.len() { return Err(invalid("Invalid preview protocols")); }
            if !names.is_empty() { request.headers_mut().insert("sec-websocket-protocol", HeaderValue::from_str(&names.join(", "))?); }
        }
        for (key, value) in pairs(p)? {
            if matches!(key.as_str(), "cookie" | "user-agent" | "authorization" | "accept-language") {
                request.headers_mut().insert(reqwest::header::HeaderName::from_bytes(key.as_bytes())?, HeaderValue::from_str(&value)?);
            }
        }
        if self.lock().sockets.values().filter(|socket| socket.preview == preview).count() >= MAX_SOCKETS {
            return Err(classify(anyhow!("Too many preview sockets"), Code::Rejected));
        }
        let connect = tokio_tungstenite::connect_async_with_config(request, None, true);
        let (stream, response) = tokio::time::timeout(Duration::from_secs(5), connect).await
            .map_err(|_| classify(anyhow!("The server did not accept the socket"), Code::Rejected))?
            .map_err(|_| classify(anyhow!("The server did not accept the socket"), Code::Rejected))?;
        let protocol = response.headers().get("sec-websocket-protocol").and_then(|v| v.to_str().ok()).map(str::to_owned);
        let (mut sink, mut source) = stream.split();
        let (out, mut outgoing) = mpsc::channel::<Message>(64);
        let socket = Arc::new(Socket { device: device.into(), preview, out, inbox: Default::default(), arrived: Notify::new(), task: Mutex::new(None) });
        let weak = Arc::downgrade(&socket);
        let task = tokio::spawn(async move {
            let closed = loop {
                tokio::select! {
                    next = outgoing.recv() => match next {
                        Some(message) => if sink.send(message).await.is_err() { break json!({"code": 1006}) },
                        None => { let _ = sink.close().await; break json!({"code": 1000}) }
                    },
                    incoming = source.next() => {
                        let Some(socket) = weak.upgrade() else { break json!({"code": 1000}) };
                        let (entry, size) = match incoming {
                            Some(Ok(Message::Text(text))) => { let size = text.len(); (json!({"text": text.as_str()}), size) }
                            Some(Ok(Message::Binary(bytes))) => (json!({"base64": STANDARD.encode(&bytes)}), bytes.len()),
                            Some(Ok(Message::Close(frame))) => break json!({"code": frame.as_ref().map(|f| u16::from(f.code)).unwrap_or(1000),
                                "reason": frame.as_ref().map(|f| f.reason.to_string()).unwrap_or_default()}),
                            Some(Ok(_)) => continue,
                            Some(Err(_)) | None => break json!({"code": 1006}),
                        };
                        let mut inbox = socket.inbox.lock().unwrap_or_else(|e| e.into_inner());
                        // A phone that has stopped reading is not buffered for without end.
                        if inbox.bytes + size > INBOX_BYTES { drop(inbox); break json!({"code": 1009, "reason": "preview reader stalled"}) }
                        inbox.bytes += size;
                        inbox.messages.push_back(entry);
                        drop(inbox);
                        socket.arrived.notify_waiters();
                    }
                }
            };
            if let Some(socket) = weak.upgrade() {
                socket.inbox.lock().unwrap_or_else(|e| e.into_inner()).closed = Some(closed);
                socket.arrived.notify_waiters();
            }
        });
        *socket.task.lock().unwrap_or_else(|e| e.into_inner()) = Some(task.abort_handle());
        let id = uuid::Uuid::new_v4().to_string();
        self.lock().sockets.insert(id.clone(), socket);
        Ok(json!({"socketId": id, "protocol": protocol}))
    }

    async fn ws_send(&self, device: &str, p: &Value) -> Result<Value> {
        let socket = self.socket(device, p)?;
        let message = match (p["text"].as_str(), p["base64"].as_str()) {
            (Some(text), None) if text.len() <= MAX_REQUEST_BODY => Message::Text(text.to_owned().into()),
            (None, Some(data)) => Message::Binary(STANDARD.decode(data).ok().filter(|b| b.len() <= MAX_REQUEST_BODY).ok_or_else(|| invalid("Invalid socket message"))?.into()),
            _ => return Err(invalid("Invalid socket message")),
        };
        match tokio::time::timeout(Duration::from_secs(5), socket.out.send(message)).await {
            Ok(Ok(())) => Ok(json!({})),
            _ => Err(gone()),
        }
    }

    /// Whatever has arrived, at once; otherwise wait for the next message, the close, or the time asked for.
    async fn ws_read(&self, device: &str, p: &Value) -> Result<Value> {
        let socket = self.socket(device, p)?;
        let wait = Duration::from_millis(p["waitMillis"].as_u64().unwrap_or(0)).min(READ_WAIT);
        let deadline = tokio::time::Instant::now() + wait;
        loop {
            let arrived = socket.arrived.notified();
            tokio::pin!(arrived);
            arrived.as_mut().enable();
            {
                let mut inbox = socket.inbox.lock().unwrap_or_else(|e| e.into_inner());
                if !inbox.messages.is_empty() || inbox.closed.is_some() {
                    let mut messages = Vec::new();
                    let mut size = 0;
                    while messages.len() < 256 && size < 2 * 1024 * 1024 && let Some(message) = inbox.messages.pop_front() {
                        size += message["text"].as_str().map(str::len).or_else(|| message["base64"].as_str().map(|b| b.len() / 4 * 3)).unwrap_or(0);
                        messages.push(message);
                    }
                    inbox.bytes = inbox.bytes.saturating_sub(size);
                    let closed = if inbox.messages.is_empty() { inbox.closed.clone() } else { None };
                    drop(inbox);
                    if closed.is_some() {
                        let id = text(p, "socketId")?;
                        self.lock().sockets.remove(id);
                    }
                    return Ok(json!({"messages": messages, "closed": closed}));
                }
            }
            if tokio::time::timeout_at(deadline, arrived).await.is_err() {
                return Ok(json!({"messages": [], "closed": null}));
            }
        }
    }
}

#[cfg(test)]
#[path = "preview_tests.rs"]
mod tests;
