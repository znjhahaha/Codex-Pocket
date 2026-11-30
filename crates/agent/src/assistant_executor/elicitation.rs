//! Native MCP consent uses its original request ID and the ordinary phone reply path.
//! Only a confirmation with no requested input fields fits a two-button approval.
use super::*;

pub(super) fn is_simple_approval(params: &Value) -> bool {
    params["mode"] == "form"
        && params["serverName"].as_str().is_some_and(|s| !s.is_empty() && s.len() <= 256)
        && params["message"].as_str().is_some_and(|s| !s.trim().is_empty() && s.len() <= 16384)
        && params["requestedSchema"]["type"] == "object"
        && params["requestedSchema"]["properties"].as_object().is_some_and(|v| v.is_empty())
        && (params["requestedSchema"]["required"].is_null()
            || params["requestedSchema"]["required"].as_array().is_some_and(|v| v.is_empty()))
        && !matches!(params["_meta"]["codex_approval_kind"].as_str(), Some("browser_auth" | "browser_email_otp"))
        && params["_meta"].get("openai/elicitation").is_none()
}

pub(super) fn response(params: &Value, approved: bool) -> Result<Value> {
    ensure!(is_simple_approval(params), "MCP request requires a different input form");
    Ok(if approved {
        json!({"action":"accept","content":{}})
    } else {
        json!({"action":"decline"})
    })
}
