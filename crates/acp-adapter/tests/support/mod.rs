//! A helper on one side of the adapter and a scripted ACP agent on the other, both in process.
#![allow(dead_code)]
use pocket_acp_adapter::{AgentConfig, AgentIo, Launch, Options, serve};
use serde_json::{Value, json};
use std::{path::Path, sync::Arc, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, DuplexStream, Lines, ReadHalf, WriteHalf},
    sync::mpsc,
    task::JoinHandle,
};

const WAIT: Duration = Duration::from_secs(10);

pub fn config() -> AgentConfig {
    AgentConfig { id: "claude".into(), name: "Claude Code".into(), command: "claude-agent-acp".into(), ..AgentConfig::default() }
}

/// One end of a pipe that carries one JSON object per line.
pub struct Wire {
    lines: Lines<BufReader<ReadHalf<DuplexStream>>>,
    writer: WriteHalf<DuplexStream>,
}

impl Wire {
    fn new(stream: DuplexStream) -> Self {
        let (reader, writer) = tokio::io::split(stream);
        Self { lines: BufReader::new(reader).lines(), writer }
    }
    pub async fn send(&mut self, value: Value) {
        self.raw(&value.to_string()).await;
    }
    pub async fn raw(&mut self, line: &str) {
        self.writer.write_all(format!("{line}\n").as_bytes()).await.unwrap();
        self.writer.flush().await.unwrap();
    }
    /// The next line, or none when the other end has closed.
    async fn line(&mut self) -> Option<Value> {
        let line = tokio::time::timeout(WAIT, self.lines.next_line()).await.expect("nothing arrived in time").unwrap()?;
        Some(serde_json::from_str(&line).unwrap_or_else(|_| panic!("not one JSON object on a line: {line}")))
    }
    pub async fn next(&mut self) -> Value {
        self.line().await.expect("the other end closed")
    }
}

/// The agent, as a test scripts it.
pub struct Agent {
    wire: Wire,
    pub session: String,
}

impl Agent {
    /// What the adapter sends next: a request, a notification, or the answer to something asked of it.
    pub async fn next(&mut self) -> Value {
        let message = self.wire.next().await;
        assert_eq!(message["jsonrpc"], "2.0", "{message}");
        message
    }
    pub async fn expect(&mut self, method: &str) -> Value {
        let message = self.next().await;
        assert_eq!(message["method"], method, "{message}");
        message
    }
    pub async fn reply(&mut self, request: &Value, result: Value) {
        self.wire.send(json!({"jsonrpc":"2.0","id":request["id"],"result":result})).await;
    }
    pub async fn fail(&mut self, request: &Value, code: i64, message: &str) {
        self.wire.send(json!({"jsonrpc":"2.0","id":request["id"],"error":{"code":code,"message":message}})).await;
    }
    pub async fn update(&mut self, update: Value) {
        let params = json!({"sessionId":self.session,"update":update});
        self.wire.send(json!({"jsonrpc":"2.0","method":"session/update","params":params})).await;
    }
    pub async fn says(&mut self, tag: &str, text: &str) {
        self.update(json!({"sessionUpdate":tag,"content":{"type":"text","text":text}})).await;
    }
    /// A request of the agent's own, such as for a permission.
    pub async fn ask(&mut self, id: u64, method: &str, params: Value) {
        self.wire.send(json!({"jsonrpc":"2.0","id":id,"method":method,"params":params})).await;
    }
    pub async fn raw(&mut self, line: &str) {
        self.wire.raw(line).await;
    }
    /// Answers `initialize` as an agent with these capabilities.
    pub async fn greet(&mut self, capabilities: Value) {
        let hello = self.expect("initialize").await;
        assert_eq!(hello["params"]["protocolVersion"], 1);
        assert_eq!(
            hello["params"]["clientCapabilities"],
            json!({"fs":{"readTextFile":false,"writeTextFile":false},"terminal":false})
        );
        assert_eq!(hello["params"]["clientInfo"]["name"], "codex-pocket");
        let greeting = json!({"protocolVersion":1,"agentCapabilities":capabilities,"authMethods":[],
            "agentInfo":{"name":"fake-agent","version":"9.9.9"}});
        self.reply(&hello, greeting).await;
    }
    /// Has the adapter handle everything sent so far: it answers this only after all before it.
    pub async fn settle(&mut self) {
        self.ask(424242, "pocket/ping", json!({})).await;
        loop {
            let message = self.next().await;
            if message["id"] == 424242 && message.get("method").is_none() {
                assert_eq!(message["error"]["code"], -32601, "{message}");
                return;
            }
        }
    }
}

/// The helper: what the Runtime Host relays to and from a native.
pub struct Helper {
    wire: Wire,
    /// Every frame received, in order.
    pub log: Vec<Value>,
    seen: usize,
    next: u64,
}

impl Helper {
    async fn pull(&mut self) {
        let frame = self.wire.next().await;
        assert!(frame.get("jsonrpc").is_none(), "Codex frames carry no jsonrpc member: {frame}");
        self.log.push(frame);
    }
    pub async fn send(&mut self, method: &str, params: Value) -> u64 {
        self.next += 1;
        self.wire.send(json!({"id":self.next,"method":method,"params":params})).await;
        self.next
    }
    /// The reply to the request `id`, whatever arrives before it.
    pub async fn reply(&mut self, id: u64) -> Value {
        let mut from = 0;
        loop {
            if let Some(reply) = self.log[from..].iter().find(|frame| frame.get("method").is_none() && frame["id"] == id) {
                return reply.clone();
            }
            from = self.log.len();
            self.pull().await;
        }
    }
    pub async fn call(&mut self, method: &str, params: Value) -> Value {
        let id = self.send(method, params).await;
        let reply = self.reply(id).await;
        assert!(reply.get("error").is_none(), "{method} failed: {reply}");
        reply["result"].clone()
    }
    pub async fn refused(&mut self, method: &str, params: Value) -> Value {
        let id = self.send(method, params).await;
        let reply = self.reply(id).await;
        assert!(reply.get("result").is_none(), "{method} was answered: {reply}");
        reply["error"].clone()
    }
    /// The next frame named `method` after the last one this returned.
    pub async fn event(&mut self, method: &str) -> Value {
        loop {
            while self.seen < self.log.len() {
                self.seen += 1;
                if self.log[self.seen - 1]["method"] == method {
                    return self.log[self.seen - 1].clone();
                }
            }
            self.pull().await;
        }
    }
    /// Answers a request the adapter made, such as an approval.
    pub async fn answer(&mut self, request: &Value, result: Value) {
        self.wire.send(json!({"id":request["id"],"result":result})).await;
    }
    pub async fn notify(&mut self, method: &str) {
        self.wire.send(json!({"method":method})).await;
    }
    /// Everything received so far, after a request that the adapter answers in order.
    pub async fn settle(&mut self) {
        self.call("thread/loaded/list", json!({})).await;
    }
    /// The names of the events from `mark` on, in order.
    pub fn events(&self, mark: usize) -> Vec<&str> {
        self.log[mark..].iter().filter_map(|frame| frame["method"].as_str()).collect()
    }
    /// The items completed from `mark` on.
    pub fn completed(&self, mark: usize) -> Vec<Value> {
        let completed = self.log[mark..].iter().filter(|frame| frame["method"] == "item/completed");
        completed.map(|frame| frame["params"]["item"].clone()).collect()
    }
    /// The parameters of the events named `method` from `mark` on.
    pub fn said(&self, mark: usize, method: &str) -> Vec<Value> {
        self.log[mark..].iter().filter(|frame| frame["method"] == method).map(|frame| frame["params"].clone()).collect()
    }
}

struct Pipes(mpsc::UnboundedSender<DuplexStream>);

impl Launch for Pipes {
    fn launch(&self) -> anyhow::Result<AgentIo> {
        let (ours, theirs) = tokio::io::duplex(1 << 20);
        self.0.send(theirs)?;
        let (reader, writer) = tokio::io::split(ours);
        Ok(AgentIo::new(reader, writer))
    }
}

/// A launcher whose agents are the far ends of pipes, handed to the test through `launched`.
pub fn pipes(launched: mpsc::UnboundedSender<DuplexStream>) -> Arc<dyn Launch> {
    Arc::new(Pipes(launched))
}

pub struct Rig {
    pub helper: Helper,
    launched: mpsc::UnboundedReceiver<DuplexStream>,
    pub serving: JoinHandle<anyhow::Result<()>>,
    pub cwd: String,
}

impl Rig {
    /// An adapter on `home`, whose agent is whatever the test then does with [`Rig::agent`].
    pub fn open(home: &Path) -> Self {
        let (launcher, launched) = mpsc::unbounded_channel();
        let options = Options { home: home.to_path_buf(), config: config(), launcher: Arc::new(Pipes(launcher)) };
        Self::with(options, launched)
    }
    pub fn with(options: Options, launched: mpsc::UnboundedReceiver<DuplexStream>) -> Self {
        let cwd = options.home.join("project");
        std::fs::create_dir_all(&cwd).unwrap();
        let (ours, theirs) = tokio::io::duplex(1 << 22);
        let (reader, writer) = tokio::io::split(theirs);
        let serving = tokio::spawn(serve(options, reader, writer));
        let helper = Helper { wire: Wire::new(ours), log: Vec::new(), seen: 0, next: 0 };
        Self { helper, launched, serving, cwd: cwd.to_string_lossy().into_owned() }
    }
    /// The agent the adapter has just started.
    pub async fn agent(&mut self) -> Agent {
        let stream = tokio::time::timeout(WAIT, self.launched.recv()).await.expect("no agent was started").unwrap();
        Agent { wire: Wire::new(stream), session: "s1".into() }
    }
    /// True when no agent has been started that the test has not taken.
    pub fn no_agent(&mut self) -> bool {
        self.launched.try_recv().is_err()
    }
    /// Starts a thread on an agent that answers `session/new` with `opened`.
    pub async fn start(&mut self, capabilities: Value, opened: Value) -> (String, Agent) {
        let id = self.helper.send("thread/start", json!({"cwd":self.cwd})).await;
        let mut agent = self.agent().await;
        agent.greet(capabilities).await;
        let new = agent.expect("session/new").await;
        assert_eq!(new["params"], json!({"cwd":self.cwd,"mcpServers":[]}));
        agent.session = opened["sessionId"].as_str().unwrap().to_owned();
        agent.reply(&new, opened).await;
        let reply = self.helper.reply(id).await;
        assert!(reply.get("error").is_none(), "thread/start failed: {reply}");
        (reply["result"]["thread"]["id"].as_str().unwrap().to_owned(), agent)
    }
    /// Sends a message and returns the turn's id and the prompt the agent now has to answer.
    /// The log then ends with the turn's opening: its start and the message as an item.
    pub async fn turn(&mut self, agent: &mut Agent, thread: &str, text: &str) -> (String, Value) {
        let input = json!([{"type":"text","text":text}]);
        let params = json!({"threadId":thread,"input":input,"clientUserMessageId":"client-1"});
        let id = self.helper.send("turn/start", params).await;
        let prompt = agent.expect("session/prompt").await;
        assert_eq!(prompt["params"], json!({"sessionId":agent.session,"prompt":[{"type":"text","text":text}]}));
        let reply = self.helper.reply(id).await;
        assert!(reply.get("error").is_none(), "turn/start failed: {reply}");
        assert_eq!(reply["result"]["turn"], json!({"id":reply["result"]["turn"]["id"],"items":[],"status":"inProgress","error":null}));
        // Read up to the reader's own message, so that what follows in the log is the agent's doing.
        self.helper.event("turn/started").await;
        let sent = self.helper.event("item/completed").await;
        assert_eq!(sent["params"]["item"]["type"], "userMessage");
        (reply["result"]["turn"]["id"].as_str().unwrap().to_owned(), prompt)
    }
}
