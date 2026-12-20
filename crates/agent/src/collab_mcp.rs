//! `pocket-agent collab-mcp --state <dir> --agent <id> --thread <id>`: the tools an agent uses to
//! give a task to another agent, spoken as the Model Context Protocol on the standard streams
//! (one JSON-RPC message per line). The adapter gives this program to every session it opens,
//! told which conversation the session is of; everything is asked of the running helper over its
//! local control channel, and the tasks are ordinary conversations the reader sees on the phone.
use crate::local;
use anyhow::Result;
use serde_json::{Value, json};
use std::{path::PathBuf, time::Duration};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

const PROTOCOLS: &[&str] = &["2025-06-18", "2025-03-26", "2024-11-05"];
const WAIT_DEFAULT: u64 = 300;
const WAIT_MOST: u64 = 1200;
const POLL: Duration = Duration::from_millis(1500);

const INSTRUCTIONS: &str = "Pocket lets you give a task to another coding agent on this computer (Codex, Claude Code, Gemini CLI and so on). \
Each task runs as a conversation of its own in this project's folder, which the user can open on their phone. \
Use it when the user asks for another agent's help or a second opinion, or to run clearly independent pieces of work side by side; \
do not use it for work you would simply do yourself. delegate_task returns at once: go on with your own work and call wait_tasks when you need the results.";

fn tools() -> Value {
    let text = |description: &str| json!({"type":"string","description":description});
    json!([
        {"name":"list_agents","description":"The coding agents on this computer a task can be given to.",
            "inputSchema":{"type":"object","properties":{},"additionalProperties":false}},
        {"name":"delegate_task","description":"Gives a task to another agent. It starts in a new conversation of that agent, in this project's folder, and this returns at once with the task's id. \
The other agent sees nothing of this conversation: say everything it needs (the goal, the files, what to report back).",
            "inputSchema":{"type":"object","required":["agent","task"],"additionalProperties":false,"properties":{
                "agent":text("The agent's id, from list_agents."),
                "task":text("What to do, complete in itself.")}}},
        {"name":"wait_tasks","description":"Waits until one of the tasks this conversation gave has finished, failed or been stopped (or the time is up), then says how every task stands. \
A finished task carries the other agent's final answer as its result. A task that is waiting needs the user's approval on their phone.",
            "inputSchema":{"type":"object","additionalProperties":false,"properties":{
                "task_ids":{"type":"array","items":{"type":"string"},"description":"The tasks to wait for; all of them when left out."},
                "timeout_seconds":{"type":"integer","minimum":1,"maximum":WAIT_MOST,"description":"How long to wait at most (300 by default)."}}}},
        {"name":"read_task","description":"How one task stands now, and its result once it has ended.",
            "inputSchema":{"type":"object","required":["task_id"],"additionalProperties":false,"properties":{"task_id":text("The task's id.")}}},
        {"name":"send_to_task","description":"Says something more to a task's conversation once its turn has ended: a follow-up or a correction. The task is then under way again.",
            "inputSchema":{"type":"object","required":["task_id","message"],"additionalProperties":false,"properties":{
                "task_id":text("The task's id."),"message":text("What to say.")}}},
        {"name":"stop_task","description":"Stops a task that is under way.",
            "inputSchema":{"type":"object","required":["task_id"],"additionalProperties":false,"properties":{"task_id":text("The task's id.")}}}
    ])
}

struct Server {
    state: PathBuf,
    agent: String,
    thread: String,
}

impl Server {
    async fn ask(&self, method: &str, mut params: Value) -> Result<Value> {
        params["agent"] = json!(self.agent);
        params["thread"] = json!(self.thread);
        local::live(&self.state, method, None, params).await
    }

    fn under_way(task: &Value) -> bool {
        matches!(task["status"].as_str(), Some("starting" | "running" | "waiting"))
    }

    /// Until one of the tasks named (any, where none is) that was under way no longer is.
    async fn wait(&self, arguments: &Value) -> Result<Value> {
        let named: Vec<&str> = arguments["task_ids"].as_array().into_iter().flatten().filter_map(Value::as_str).collect();
        let limit = Duration::from_secs(arguments["timeout_seconds"].as_u64().unwrap_or(WAIT_DEFAULT).clamp(1, WAIT_MOST));
        let watched = |tasks: &Value| -> Vec<Value> {
            let all = tasks["data"].as_array().cloned().unwrap_or_default();
            all.into_iter().filter(|task| named.is_empty() || task["task_id"].as_str().is_some_and(|id| named.contains(&id))).collect()
        };
        let started = tokio::time::Instant::now();
        let first = watched(&self.ask("collab/tasks", json!({})).await?);
        let pending = first.iter().filter(|task| Self::under_way(task)).count();
        let mut tasks = first;
        while pending > 0 && tasks.iter().filter(|task| Self::under_way(task)).count() == pending && started.elapsed() < limit {
            tokio::time::sleep(POLL).await;
            tasks = watched(&self.ask("collab/tasks", json!({})).await?);
        }
        let waiting = tasks.iter().filter(|task| Self::under_way(task)).count();
        Ok(json!({"tasks":tasks,"still_under_way":waiting}))
    }

    async fn call(&self, name: &str, arguments: &Value) -> Result<Value> {
        let task = |key: &str| json!({"taskId":arguments[key]});
        match name {
            "list_agents" => Ok(json!({"agents":self.ask("collab/agents", json!({})).await?["data"]})),
            "delegate_task" => self.ask("collab/delegate", json!({"to":arguments["agent"],"task":arguments["task"]})).await,
            "wait_tasks" => self.wait(arguments).await,
            "read_task" => self.ask("collab/read", task("task_id")).await,
            "send_to_task" => {
                let mut params = task("task_id");
                params["message"] = arguments["message"].clone();
                self.ask("collab/send", params).await
            }
            "stop_task" => self.ask("collab/stop", task("task_id")).await,
            _ => anyhow::bail!("Unknown tool"),
        }
    }

    /// The answer to one message, where it wants one.
    async fn answer(&self, message: &Value) -> Option<Value> {
        let id = message.get("id").filter(|id| !id.is_null())?.clone();
        let reply = |result: Value| json!({"jsonrpc":"2.0","id":id,"result":result});
        Some(match message["method"].as_str()? {
            "initialize" => {
                let asked = message["params"]["protocolVersion"].as_str().unwrap_or("");
                let version = PROTOCOLS.iter().find(|known| **known == asked).unwrap_or(&PROTOCOLS[0]);
                reply(json!({"protocolVersion":version,"capabilities":{"tools":{}},
                    "serverInfo":{"name":"pocket","title":"Codex Pocket","version":env!("CARGO_PKG_VERSION")},"instructions":INSTRUCTIONS}))
            }
            "ping" => reply(json!({})),
            "tools/list" => reply(json!({"tools":tools()})),
            "tools/call" => {
                let params = &message["params"];
                let (text, failed) = match self.call(params["name"].as_str().unwrap_or(""), &params["arguments"]).await {
                    Ok(result) => (serde_json::to_string_pretty(&result).unwrap_or_default(), false),
                    Err(error) => (refusal(&error), true),
                };
                reply(json!({"content":[{"type":"text","text":text}],"isError":failed}))
            }
            _ => json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":"Method not found"}}),
        })
    }
}

/// Why a tool could not do what was asked, in words an agent can act on.
fn refusal(error: &anyhow::Error) -> String {
    use crate::error::Code;
    match crate::error::classification(error) {
        Some(Code::InvalidParams) => "The request was not understood: check the agent's id (list_agents), the task's id and that the text is not empty.",
        Some(Code::NotFound) => "This conversation gave no task with that id.",
        Some(Code::OperationInProgress) => "That task is still under way: wait for it (wait_tasks) or stop it first.",
        Some(Code::Rejected) => "Pocket could not do this now: no phone is driving this conversation, it is itself doing a task for another, or it already has several tasks under way.",
        _ => "Pocket's helper could not be reached, or refused. Do the work yourself, or tell the user.",
    }
    .to_owned()
}

/// Serves one client until it closes its end.
pub async fn serve(state: PathBuf, agent: String, thread: String) -> Result<()> {
    let server = Server { state, agent, thread };
    let mut lines = BufReader::new(tokio::io::stdin()).lines();
    let mut out = tokio::io::stdout();
    while let Some(line) = lines.next_line().await? {
        let Ok(message) = serde_json::from_str::<Value>(&line) else { continue };
        if let Some(reply) = server.answer(&message).await {
            let mut bytes = serde_json::to_vec(&reply)?;
            bytes.push(b'\n');
            out.write_all(&bytes).await?;
            out.flush().await?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn server() -> Server {
        Server { state: std::env::temp_dir().join("pocket-collab-mcp-nowhere"), agent: "claude".into(), thread: "t".into() }
    }

    #[tokio::test]
    async fn it_greets_lists_its_tools_and_says_why_a_call_could_not_be_done() {
        let server = server();
        let hello = server.answer(&json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}})).await.unwrap();
        assert_eq!(hello["result"]["protocolVersion"], "2025-03-26");
        assert_eq!(hello["result"]["capabilities"], json!({"tools":{}}));
        assert_eq!(hello["result"]["serverInfo"]["name"], "pocket");
        let newer = server.answer(&json!({"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2099-01-01"}})).await.unwrap();
        assert_eq!(newer["result"]["protocolVersion"], PROTOCOLS[0], "a version it does not know is answered with the newest it does");
        assert!(server.answer(&json!({"jsonrpc":"2.0","method":"notifications/initialized"})).await.is_none(), "a notification is not answered");
        assert_eq!(server.answer(&json!({"jsonrpc":"2.0","id":3,"method":"ping"})).await.unwrap()["result"], json!({}));
        assert_eq!(server.answer(&json!({"jsonrpc":"2.0","id":4,"method":"resources/list"})).await.unwrap()["error"]["code"], -32601);

        let listed = server.answer(&json!({"jsonrpc":"2.0","id":5,"method":"tools/list"})).await.unwrap();
        let names: Vec<&str> = listed["result"]["tools"].as_array().unwrap().iter().map(|tool| tool["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["list_agents", "delegate_task", "wait_tasks", "read_task", "send_to_task", "stop_task"]);
        for tool in listed["result"]["tools"].as_array().unwrap() {
            assert_eq!(tool["inputSchema"]["type"], "object", "{tool}");
            assert!(tool["description"].as_str().is_some_and(|said| said.len() > 20));
        }
        // No helper is running where this one looks: the call fails as a tool's result, not as a protocol error.
        let call = json!({"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"list_agents","arguments":{}}});
        let failed = server.answer(&call).await.unwrap();
        assert_eq!(failed["result"]["isError"], true);
        assert!(failed["result"]["content"][0]["text"].as_str().unwrap().contains("could not be reached"));
        let unknown = json!({"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"format_disk","arguments":{}}});
        assert_eq!(server.answer(&unknown).await.unwrap()["result"]["isError"], true);
    }
}
