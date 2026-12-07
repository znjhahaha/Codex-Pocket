//! Pocket wire v1 for Apple clients. Native calls are blocking and must be made
//! off the UI thread. A client belongs to one connection generation only.
mod chunks;
mod config;
mod p2p;
mod ssh;
mod transport;
pub use ssh::{inspect_ssh_host, prepare_ssh_host, probe_ssh_host};

use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    sync::{
        Arc, Mutex, OnceLock,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::sync::{mpsc, oneshot, watch};
uniffi::setup_scaffolding!();

#[derive(Debug, Clone, thiserror::Error, uniffi::Error)]
pub enum PocketWireError {
    #[error("{code}")]
    InvalidInput { code: String },
    #[error("{code}")]
    Transport { code: String },
    #[error("{code}")]
    Protocol { code: String },
    #[error("{code}")]
    Rejected { code: String },
    #[error("Command outcome is unknown")]
    Uncertain { command_id: String },
}
pub type Result<T> = std::result::Result<T, PocketWireError>;
fn invalid(code: &str) -> PocketWireError {
    PocketWireError::InvalidInput { code: code.into() }
}
fn transport_error(code: &str) -> PocketWireError {
    PocketWireError::Transport { code: code.into() }
}
fn protocol(code: &str) -> PocketWireError {
    PocketWireError::Protocol { code: code.into() }
}
fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("pocket-wire")
            .build()
            .expect("Pocket transport runtime")
    })
}
struct Pending {
    command_id: Option<String>,
    sent: Arc<AtomicBool>,
    hello: bool,
    reply: oneshot::Sender<Result<String>>,
}
impl Pending {
    fn failure(&self, error: PocketWireError) -> PocketWireError {
        uncertain(&self.command_id, &self.sent, error)
    }
}
fn uncertain(
    command_id: &Option<String>,
    sent: &AtomicBool,
    error: PocketWireError,
) -> PocketWireError {
    if sent.load(Ordering::SeqCst) {
        if let Some(id) = command_id {
            return PocketWireError::Uncertain {
                command_id: id.clone(),
            };
        }
    }
    error
}
struct Write {
    id: String,
    value: Value,
    bytes: usize,
}
struct Session {
    route_kind: String,
    pending: Mutex<HashMap<String, Pending>>,
    pending_changed: tokio::sync::Notify,
    writes: mpsc::Sender<Write>,
    events: tokio::sync::Mutex<mpsc::Receiver<String>>,
    closed: AtomicBool,
    chunking: AtomicBool,
    stop: watch::Sender<bool>,
    last_inbound: Mutex<Instant>,
    queued_bytes: AtomicUsize,
}
impl Session {
    fn fail(&self, error: PocketWireError) {
        if self.closed.swap(true, Ordering::SeqCst) {
            return;
        }
        let _ = self.stop.send(true);
        for (_, p) in self.pending.lock().unwrap().drain() {
            let failure = p.failure(error.clone());
            let _ = p.reply.send(Err(failure));
        }
    }
}

#[derive(uniffi::Object)]
pub struct PocketClient {
    session: Mutex<Option<Arc<Session>>>,
    started: AtomicBool,
    cancelled: AtomicBool,
}
#[uniffi::export]
impl PocketClient {
    #[uniffi::constructor]
    pub fn new() -> Arc<Self> {
        Arc::new(Self {
            session: Mutex::new(None),
            started: AtomicBool::new(false),
            cancelled: AtomicBool::new(false),
        })
    }

    pub fn connect(&self, config_json: String) -> Result<()> {
        let config = config::Config::parse(&config_json)?;
        if self.cancelled.load(Ordering::SeqCst) || self.started.swap(true, Ordering::SeqCst) {
            return Err(transport_error("closed"));
        }
        let opened = runtime().block_on(async {
            tokio::time::timeout(Duration::from_secs(30), transport::open(&config))
                .await
                .map_err(|_| transport_error("timeout"))?
        })?;
        self.install(opened)
    }

    pub fn connect_p2p(
        &self,
        config_json: String,
        signaling: Arc<PocketClient>,
        credentials_json: String,
        generation: u64,
        use_stun: bool,
    ) -> Result<String> {
        let config = config::Config::parse(&config_json)?;
        let credentials: Value =
            serde_json::from_str(&credentials_json).map_err(|_| invalid("invalid_credentials"))?;
        if !credentials.is_object()
            || credentials_json.len() > 65536
            || generation == 0
            || !pocket_p2p::available()
        {
            return Err(invalid("p2p_unavailable"));
        }
        if self.cancelled.load(Ordering::SeqCst) || self.started.swap(true, Ordering::SeqCst) {
            return Err(transport_error("closed"));
        }
        let (mut opened, hello) = p2p::open(&config, signaling, credentials, generation, use_stun)?;
        opened.route_kind = "p2p".into();
        self.install(opened)?;
        match self.request("hello".into(), hello.to_string(), None, 10_000) {
            Ok(result) => Ok(result),
            Err(error) => {
                self.disconnect();
                Err(error)
            }
        }
    }

    pub fn p2p_available(&self) -> bool {
        pocket_p2p::available()
    }

    pub fn active_route_kind(&self) -> Option<String> {
        self.session.lock().unwrap().as_ref()
            .filter(|session| !session.closed.load(Ordering::SeqCst))
            .map(|session| session.route_kind.clone())
    }

    pub fn request(
        &self,
        method: String,
        params_json: String,
        command_id: Option<String>,
        timeout_ms: u32,
    ) -> Result<String> {
        self.request_inner(method, params_json, command_id, timeout_ms)
    }

    pub fn next_event(&self, timeout_ms: u32) -> Result<Option<String>> {
        self.next_event_inner(timeout_ms)
    }
    pub fn disconnect(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        if let Some(session) = self.session.lock().unwrap().as_ref() {
            session.fail(transport_error("closed"));
        }
    }
}
impl PocketClient {
    fn install(&self, opened: transport::Opened) -> Result<()> {
        let (writes, writer) = mpsc::channel(32);
        let (event_tx, event_rx) = mpsc::channel(64);
        let (stop, _) = watch::channel(false);
        let session = Arc::new(Session {
            route_kind: opened.route_kind.clone(),
            pending: Mutex::new(HashMap::new()),
            pending_changed: tokio::sync::Notify::new(),
            writes,
            events: tokio::sync::Mutex::new(event_rx),
            closed: AtomicBool::new(false),
            chunking: AtomicBool::new(false),
            stop,
            last_inbound: Mutex::new(Instant::now()),
            queued_bytes: AtomicUsize::new(0),
        });
        {
            let mut current = self.session.lock().unwrap();
            if self.cancelled.load(Ordering::SeqCst) {
                return Err(transport_error("closed"));
            }
            *current = Some(session.clone());
        }
        runtime().spawn(run(session, opened, writer, event_tx));
        Ok(())
    }

    fn request_inner(
        &self,
        method: String,
        params_json: String,
        command_id: Option<String>,
        timeout_ms: u32,
    ) -> Result<String> {
        if method.trim().is_empty()
            || method.len() > 256
            || timeout_ms == 0
            || timeout_ms > 300_000
            || params_json.len() > pocket_tunnel::MAX_JSON_FRAME
        {
            return Err(invalid("invalid_request"));
        }
        if command_id
            .as_ref()
            .is_some_and(|id| id.trim().is_empty() || id.len() > 256)
        {
            return Err(invalid("invalid_request"));
        }
        let mut params: Value =
            serde_json::from_str(&params_json).map_err(|_| invalid("invalid_request"))?;
        if !params.is_object() {
            return Err(invalid("invalid_request"));
        }
        if let Some(selector) = params.get("commandId") {
            if method != "commands/status" || command_id.is_some() || selector.as_str().is_none_or(|id| id.trim().is_empty() || id.len() > 256) {
                return Err(invalid("invalid_request"));
            }
        }
        if command_id.is_none() && requires_id(&method, &params) {
            return Err(invalid("command_id_required"));
        }
        if method == "hello" {
            let mut caps = vec![chunks::CAPABILITY, chunks::ZLIB_CAPABILITY];
            if pocket_p2p::available() {
                caps.push("p2p.v1");
            }
            params["capabilities"] = json!(caps);
        }
        if let Some(id) = &command_id {
            params["commandId"] = json!(id);
        }
        let session = self
            .session
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| transport_error("offline"))?;
        let id = uuid::Uuid::new_v4().to_string();
        let value = json!({"id":id,"method":method,"params":params});
        let bytes = serde_json::to_vec(&value)
            .map_err(|_| invalid("invalid_request"))?
            .len();
        if bytes > pocket_tunnel::MAX_JSON_FRAME {
            return Err(invalid("payload_too_large"));
        }
        let (tx, mut rx) = oneshot::channel();
        let sent = Arc::new(AtomicBool::new(false));
        {
            let mut pending = session.pending.lock().unwrap();
            if session.closed.load(Ordering::SeqCst) {
                return Err(transport_error("offline"));
            }
            if pending.len() >= 32 {
                return Err(transport_error("backpressure"));
            }
            if session
                .queued_bytes
                .fetch_update(Ordering::SeqCst, Ordering::SeqCst, |queued| {
                    (queued + bytes <= 32 * 1024 * 1024).then_some(queued + bytes)
                })
                .is_err()
            {
                return Err(transport_error("backpressure"));
            }
            pending.insert(
                id.clone(),
                Pending {
                    command_id: command_id.clone(),
                    sent: sent.clone(),
                    hello: method == "hello",
                    reply: tx,
                },
            );
        }
        if session
            .writes
            .try_send(Write {
                id: id.clone(),
                value,
                bytes,
            })
            .is_err()
        {
            session.queued_bytes.fetch_sub(bytes, Ordering::SeqCst);
            session.pending.lock().unwrap().remove(&id);
            session.pending_changed.notify_one();
            return Err(transport_error("backpressure"));
        }
        runtime().block_on(async {
            let started = Instant::now();
            let quiet = Duration::from_millis(timeout_ms.into());
            loop {
                match tokio::time::timeout(quiet, &mut rx).await {
                    Ok(Ok(result)) => return result,
                    Ok(Err(_)) => {
                        return Err(uncertain(
                            &command_id,
                            &sent,
                            transport_error("disconnected"),
                        ));
                    }
                    Err(_) => {
                        if started.elapsed() < quiet * 6
                            && session.last_inbound.lock().unwrap().elapsed() < quiet
                        {
                            continue;
                        }
                        let pending = session.pending.lock().unwrap().remove(&id);
                        session.pending_changed.notify_one();
                        if pending.is_none() {
                            if let Ok(result) = rx.try_recv() {
                                return result;
                            }
                        }
                        return Err(pending
                            .map(|p| p.failure(transport_error("timeout")))
                            .unwrap_or_else(|| {
                                uncertain(&command_id, &sent, transport_error("timeout"))
                            }));
                    }
                }
            }
        })
    }

    fn next_event_inner(&self, timeout_ms: u32) -> Result<Option<String>> {
        if timeout_ms == 0 || timeout_ms > 60_000 {
            return Err(invalid("invalid_timeout"));
        }
        let session = self
            .session
            .lock()
            .unwrap()
            .clone()
            .ok_or_else(|| transport_error("offline"))?;
        runtime().block_on(async {
            let mut events = session.events.lock().await;
            match tokio::time::timeout(Duration::from_millis(timeout_ms.into()), events.recv())
                .await
            {
                Ok(Some(event)) => Ok(Some(event)),
                Ok(None) => Err(transport_error("disconnected")),
                Err(_) => {
                    if session.closed.load(Ordering::SeqCst) {
                        Err(transport_error("disconnected"))
                    } else {
                        Ok(None)
                    }
                }
            }
        })
    }
}
impl Drop for PocketClient {
    fn drop(&mut self) {
        self.disconnect();
    }
}

async fn read_message<R: tokio::io::AsyncRead + Unpin>(
    reader: &mut R,
    chunks: &mut chunks::Chunks,
    pending: &Mutex<HashMap<String, Pending>>,
    changed: &tokio::sync::Notify,
) -> Result<Value> {
    // Keep the exact same frame future across timeout notifications. Restarting
    // read_json here would discard an already consumed prefix or partial body.
    let frame = pocket_tunnel::read_json(reader);
    tokio::pin!(frame);
    loop {
        tokio::select! {
            value = &mut frame => return value.map_err(|_| protocol("invalid_frame"))?
                .ok_or_else(|| transport_error("disconnected")),
            _ = changed.notified() => {
                let ids = pending.lock().unwrap().keys().cloned().collect();
                chunks.retain(&ids);
            }
        }
    }
}

async fn run(
    session: Arc<Session>,
    opened: transport::Opened,
    mut writes: mpsc::Receiver<Write>,
    events: mpsc::Sender<String>,
) {
    let mut stop = session.stop.subscribe();
    if session.closed.load(Ordering::SeqCst) {
        return;
    }
    let (mut reader, mut writer) = tokio::io::split(opened.stream);
    let read = async {
        let mut chunks = chunks::Chunks::default();
        loop {
            let mut message = read_message(&mut reader, &mut chunks, &session.pending,
                &session.pending_changed).await?;
            *session.last_inbound.lock().unwrap() = Instant::now();
            if message["method"] == chunks::METHOD {
                if !session.chunking.load(Ordering::SeqCst) {
                    return Err(protocol("unexpected_reply_chunk"));
                }
                let ids = session
                    .pending
                    .lock()
                    .unwrap()
                    .keys()
                    .cloned()
                    .collect::<HashSet<_>>();
                match chunks.accept(&message, &ids)? {
                    Some(value) => message = value,
                    None => continue,
                }
            }
            if message.get("id").is_some() {
                let id = message["id"]
                    .as_str()
                    .ok_or_else(|| protocol("invalid_reply"))?;
                if message.get("method").is_some()
                    || message.get("result").is_some() == message.get("error").is_some()
                {
                    return Err(protocol("invalid_reply"));
                }
                let pending = session.pending.lock().unwrap().remove(id);
                if let Some(p) = pending {
                    let result = if let Some(error) = message.get("error") {
                        let code = error["code"]
                            .as_str()
                            .map(str::to_owned)
                            .or_else(|| error["code"].as_i64().map(|v| v.to_string()))
                            .unwrap_or_default();
                        if definite_rejection(&code) {
                            Err(PocketWireError::Rejected { code })
                        } else {
                            Err(p.failure(PocketWireError::Rejected {
                                code: if safe_error(&code) {
                                    code
                                } else {
                                    "remote_error".into()
                                },
                            }))
                        }
                    } else {
                        if p.hello {
                            let supports = |cap: &str| message["result"]["capabilities"].as_array()
                                .is_some_and(|values| values.iter().any(|v| v == cap));
                            let chunking = supports(chunks::CAPABILITY);
                            session.chunking.store(chunking, Ordering::SeqCst);
                            chunks.set_zlib(chunking && supports(chunks::ZLIB_CAPABILITY));
                        }
                        Ok(message["result"].to_string())
                    };
                    let _ = p.reply.send(result);
                }
            } else {
                if !message["method"].is_string() || !message["params"].is_object() {
                    return Err(protocol("invalid_notification"));
                }
                tokio::time::timeout(Duration::from_secs(5), events.send(message.to_string()))
                    .await
                    .map_err(|_| transport_error("backpressure"))?
                    .map_err(|_| transport_error("closed"))?;
            }
        }
    };
    let write = async {
        while let Some(write) = writes.recv().await {
            session
                .queued_bytes
                .fetch_sub(write.bytes, Ordering::SeqCst);
            {
                let mut pending = session.pending.lock().unwrap();
                let Some(p) = pending.get_mut(&write.id) else {
                    continue;
                };
                if session.closed.load(Ordering::SeqCst) {
                    return Err(transport_error("closed"));
                }
                p.sent.store(true, Ordering::SeqCst);
            }
            pocket_tunnel::write_json(&mut writer, &write.value)
                .await
                .map_err(|_| transport_error("disconnected"))?;
        }
        Err::<(), _>(transport_error("closed"))
    };
    // The read future is pinned once; incoming writes never cancel a partially
    // consumed length prefix or frame. Stop cancels the whole connection.
    let result: Result<()> =
        tokio::select! {r=read=>r,r=write=>r,_=stop.changed()=>Err(transport_error("closed"))};
    session.fail(result.err().unwrap_or_else(|| transport_error("closed")));
    drop(opened.pump);
}

fn requires_id(method: &str, params: &Value) -> bool {
    matches!(
        method,
        "approvals/respond"
            | "attachment/upload"
            | "devices/revoke"
            | "push/register"
            | "push/unregister"
            | "extensions/update"
            | "thread/edit/revert"
            | "session/preferences/update"
            | "runtime/ensure"
            | "thread/access/update"
            | "thread/access/cancel"
            | "thread/permissions/update"
            | "threads/takeover"
    ) || (method.starts_with("assistant/")
        && !matches!(
            method,
            "assistant/read"
                | "assistant/v2/read"
                | "assistant/project/read"
                | "assistant/artifact/read"
                | "assistant/v2/conversation/list"
        ))
        || (method == "codex/request"
            && !matches!(
                params["method"].as_str(),
                Some(
                    "thread/read"
                        | "thread/list"
                        | "thread/loaded/list"
                        | "thread/turns/list"
                        | "thread/queue/list"
                        | "thread/items/list"
                        | "thread/goal/get"
                        | "project/list"
                        | "project/read"
                        | "model/list"
                        | "collaborationMode/list"
                        | "skills/list"
                        | "plugin/list"
                )
            ))
}
fn definite_rejection(code: &str) -> bool {
    matches!(
        code,
        "rejected"
            | "unauthorized"
            | "forbidden"
            | "invalid_request"
            | "invalid_params"
            | "unsupported"
            | "revoked"
            | "expired"
            | "conflict"
            | "busy"
            | "offline"
            | "protocol_mismatch"
            | "already_paired"
            | "device_revoked"
            | "authentication_failed"
            | "unsupported_method"
            | "method_not_found"
            | "-32601"
            | "runtime_offline"
            | "runtime_unavailable"
            | "thread_owned_elsewhere"
            | "version_conflict"
            | "operation_in_progress"
    )
}

fn safe_error(code: &str) -> bool {
    definite_rejection(code)
        || matches!(
            code,
            "native_history_unavailable"
                | "request_timeout"
                | "payload_too_large"
                | "unknown"
                | "not_found"
                | "internal_error"
        )
}
