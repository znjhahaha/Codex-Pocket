//! The `ClientRequest.json` the helper reads to learn what this "native" can be asked.
use serde_json::{Value, json};
use std::path::Path;

/// Every request answered, with every parameter accepted. The helper refuses a request whose
/// parameters include a name that is not listed here, and takes a listed name as a promise:
/// nothing Codex-specific (sandbox, history mode, raw events) is claimed.
pub const METHODS: &[(&str, &[&str])] = &[
    ("initialize", &["clientInfo", "capabilities"]),
    ("thread/start", &["cwd", "model"]),
    ("thread/read", &["threadId", "includeTurns"]),
    (
        "thread/list",
        &[
            "cursor",
            "limit",
            "sortKey",
            "sortDirection",
            "archived",
            "searchTerm",
            "cwd",
            "sourceKinds",
            "modelProviders",
        ],
    ),
    ("thread/loaded/list", &["cursor", "limit"]),
    ("thread/resume", &["threadId", "excludeTurns"]),
    ("thread/unsubscribe", &["threadId"]),
    ("thread/name/set", &["threadId", "name"]),
    // Codex's request for a thread's settings carries the one setting an agent has: its mode.
    ("thread/settings/update", &["threadId", "agentMode"]),
    ("thread/archive", &["threadId"]),
    ("thread/unarchive", &["threadId"]),
    (
        "turn/start",
        &["threadId", "input", "model", "effort", "clientUserMessageId", "collaborationMode"],
    ),
    ("turn/interrupt", &["threadId", "turnId"]),
    // An agent cannot be spoken to in the middle of a turn: what steers stops the turn and goes next.
    ("turn/steer", &["threadId", "input", "expectedTurnId", "clientUserMessageId"]),
    ("thread/queue/list", &["threadId", "cursor", "limit"]),
    ("thread/queue/add", &["threadId", "clientUserMessageId", "input"]),
    ("thread/queue/update", &["threadId", "queuedSubmissionId", "input"]),
    ("thread/queue/delete", &["threadId", "queuedSubmissionId"]),
    ("thread/queue/reorder", &["threadId", "queuedSubmissionIds"]),
    ("thread/queue/start", &["threadId", "queuedSubmissionId"]),
    ("thread/fork", &["threadId", "attachToSource", "beforeTurnId", "excludeTurns"]),
    ("thread/compact/start", &["threadId"]),
    ("model/list", &["cursor", "limit", "includeHidden"]),
    // The agent's own sessions, begun anywhere, and one of them brought in as a thread.
    ("thread/import/list", &["cwd", "cursor"]),
    ("thread/import", &["sessionId", "cwd", "title", "updatedAt"]),
];

fn field(name: &str) -> Value {
    match name {
        "threadId" | "turnId" | "name" | "clientUserMessageId" | "sortKey" | "sortDirection" | "agentMode" => {
            json!({"type":"string"})
        }
        "cursor" | "searchTerm" | "model" | "effort" | "queuedSubmissionId" | "expectedTurnId" | "beforeTurnId" => {
            json!({"type":["string","null"]})
        }
        "limit" => json!({"type":["integer","null"],"minimum":0}),
        "includeTurns" | "excludeTurns" | "includeHidden" | "attachToSource" => json!({"type":"boolean"}),
        "archived" => json!({"type":["boolean","null"]}),
        "input" => json!({"type":"array","items":{"type":"object"}}),
        "queuedSubmissionIds" => json!({"type":"array","items":{"type":"string"}}),
        "sourceKinds" | "modelProviders" => json!({"type":["array","null"],"items":{"type":"string"}}),
        "cwd" => json!({"anyOf":[{"type":"string"},{"type":"array","items":{"type":"string"}},{"type":"null"}]}),
        _ => json!({"type":["object","null"]}),
    }
}

pub fn client_request() -> Value {
    let variants: Vec<Value> = METHODS
        .iter()
        .map(|(method, fields)| {
            let properties: serde_json::Map<String, Value> =
                fields.iter().map(|name| ((*name).to_owned(), field(name))).collect();
            json!({
                "type":"object",
                "required":["id","method"],
                "properties":{
                    "id":{"$ref":"#/definitions/RequestId"},
                    "method":{"type":"string","enum":[method]},
                    "params":{"type":"object","properties":properties}
                }
            })
        })
        .collect();
    json!({
        "$schema":"http://json-schema.org/draft-07/schema#",
        "title":"ClientRequest",
        "oneOf":variants,
        "definitions":{"RequestId":{"anyOf":[{"type":"string"},{"type":"integer"}]}}
    })
}

pub fn write(dir: &Path) -> anyhow::Result<()> {
    std::fs::create_dir_all(dir)?;
    std::fs::write(dir.join("ClientRequest.json"), serde_json::to_vec_pretty(&client_request())?)?;
    Ok(())
}
