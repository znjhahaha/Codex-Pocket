//! The client side of the Agent Client Protocol: JSON-RPC 2.0, one message per line.
use crate::launch::AgentIo;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    sync::{mpsc, oneshot},
};

const MAX_LINE: u64 = 64 * 1024 * 1024;

#[derive(Clone, Debug)]
pub enum AcpError {
    Rpc { code: i64, message: String, data: Value },
    Closed,
    Timeout,
}

impl AcpError {
    /// ACP's "Authentication required" (-32000): the agent is installed but nobody is signed in.
    pub fn auth_required(&self) -> bool {
        matches!(self, Self::Rpc { code, message, .. }
            if *code == -32000 || message.to_ascii_lowercase().contains("authentication required"))
    }
}

pub enum Incoming {
    Notification { method: String, params: Value },
    Request { id: Value, method: String, params: Value },
    Closed,
}

/// The way back to the agent: answers to what it asks, and notifications.
#[derive(Clone)]
pub struct Peer(mpsc::UnboundedSender<Value>);

impl Peer {
    pub fn respond(&self, id: &Value, result: Value) {
        let _ = self.0.send(json!({"jsonrpc":"2.0","id":id,"result":result}));
    }
    pub fn refuse(&self, id: &Value, code: i64, message: &str) {
        let _ = self.0.send(json!({"jsonrpc":"2.0","id":id,"error":{"code":code,"message":message}}));
    }
    pub fn notify(&self, method: &str, params: Value) {
        let _ = self.0.send(json!({"jsonrpc":"2.0","method":method,"params":params}));
    }
}

type Waiting = Arc<Mutex<HashMap<u64, oneshot::Sender<Result<Value, AcpError>>>>>;

fn fail(waiting: &Waiting) {
    for (_, reply) in waiting.lock().unwrap_or_else(|e| e.into_inner()).drain() {
        let _ = reply.send(Err(AcpError::Closed));
    }
}

pub struct Acp {
    /// Which start of the agent this is; what an earlier one still says is not about this one.
    pub generation: u64,
    pub peer: Peer,
    waiting: Waiting,
    next: AtomicU64,
    closed: Arc<AtomicBool>,
    stderr: Arc<Mutex<String>>,
    child: Mutex<Option<tokio::process::Child>>,
    tasks: Mutex<Vec<tokio::task::JoinHandle<()>>>,
}

impl Acp {
    /// `handler` sees everything the agent sends, in the order sent, and a reply reaches its
    /// caller only after everything sent before it has been handled: a prompt's result never
    /// overtakes the last update of its turn.
    pub fn start(
        io: AgentIo,
        generation: u64,
        mut handler: impl FnMut(&Peer, Incoming) + Send + 'static,
    ) -> Arc<Self> {
        let AgentIo { reader, mut writer, child, stderr } = io;
        let (sender, mut outgoing) = mpsc::unbounded_channel::<Value>();
        let peer = Peer(sender);
        let waiting = Waiting::default();
        let closed = Arc::new(AtomicBool::new(false));
        let write = tokio::spawn(async move {
            while let Some(value) = outgoing.recv().await {
                let Ok(mut bytes) = serde_json::to_vec(&value) else { continue };
                bytes.push(b'\n');
                if writer.write_all(&bytes).await.is_err() || writer.flush().await.is_err() {
                    break;
                }
            }
        });
        let read = tokio::spawn({
            let (peer, waiting, closed) = (peer.clone(), waiting.clone(), closed.clone());
            async move {
                let mut reader = BufReader::new(reader);
                let mut line = Vec::new();
                loop {
                    line.clear();
                    let read = (&mut reader).take(MAX_LINE).read_until(b'\n', &mut line).await;
                    if !matches!(read, Ok(n) if n > 0) || line.last() != Some(&b'\n') {
                        break;
                    }
                    // Anything that is not a message (a banner, a stray log line) is passed over.
                    let Ok(mut value) = serde_json::from_slice::<Value>(&line) else { continue };
                    let id = value.get("id").filter(|id| !id.is_null()).cloned();
                    let method = value["method"].as_str().map(str::to_owned);
                    match (method, id) {
                        (Some(method), Some(id)) => {
                            handler(&peer, Incoming::Request { id, method, params: value["params"].take() })
                        }
                        (Some(method), None) => {
                            handler(&peer, Incoming::Notification { method, params: value["params"].take() })
                        }
                        (None, Some(id)) => {
                            let reply = id.as_u64().and_then(|id| {
                                waiting.lock().unwrap_or_else(|e| e.into_inner()).remove(&id)
                            });
                            let Some(reply) = reply else { continue };
                            let _ = reply.send(match value.get("error").filter(|e| !e.is_null()) {
                                Some(error) => Err(AcpError::Rpc {
                                    code: error["code"].as_i64().unwrap_or(-32603),
                                    message: error["message"].as_str().unwrap_or("").to_owned(),
                                    data: error["data"].clone(),
                                }),
                                None => Ok(value["result"].take()),
                            });
                        }
                        (None, None) => {}
                    }
                }
                closed.store(true, Ordering::SeqCst);
                fail(&waiting);
                handler(&peer, Incoming::Closed);
            }
        });
        Arc::new(Self {
            generation,
            peer,
            waiting,
            next: AtomicU64::new(1),
            closed,
            stderr,
            child: Mutex::new(child),
            tasks: Mutex::new(vec![read, write]),
        })
    }

    pub async fn request(
        &self,
        method: &str,
        params: Value,
        timeout: Option<Duration>,
    ) -> Result<Value, AcpError> {
        let id = self.next.fetch_add(1, Ordering::SeqCst);
        let (reply, answer) = oneshot::channel();
        self.waiting.lock().unwrap_or_else(|e| e.into_inner()).insert(id, reply);
        let forget = || self.waiting.lock().unwrap_or_else(|e| e.into_inner()).remove(&id);
        let sent = self.peer.0.send(json!({"jsonrpc":"2.0","id":id,"method":method,"params":params}));
        if sent.is_err() || self.is_closed() {
            forget();
            return Err(AcpError::Closed);
        }
        let answer = async { answer.await.unwrap_or(Err(AcpError::Closed)) };
        match timeout {
            None => answer.await,
            Some(limit) => tokio::time::timeout(limit, answer).await.unwrap_or_else(|_| {
                forget();
                Err(AcpError::Timeout)
            }),
        }
    }

    pub fn is_closed(&self) -> bool {
        self.closed.load(Ordering::SeqCst)
    }

    /// The last thing the agent said on its standard error, if it said anything.
    pub fn last_words(&self) -> Option<String> {
        let tail = self.stderr.lock().unwrap_or_else(|e| e.into_inner());
        let line = tail.lines().rev().map(str::trim).find(|line| !line.is_empty())?;
        Some(line.chars().take(300).collect())
    }

    pub fn close(&self) {
        self.closed.store(true, Ordering::SeqCst);
        for task in self.tasks.lock().unwrap_or_else(|e| e.into_inner()).drain(..) {
            task.abort();
        }
        if let Some(mut child) = self.child.lock().unwrap_or_else(|e| e.into_inner()).take() {
            let _ = child.start_kill();
        }
        fail(&self.waiting);
    }
}

impl Drop for Acp {
    fn drop(&mut self) {
        self.close();
    }
}
