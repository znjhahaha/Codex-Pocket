//! What a phone may answer when an MCP server asks through Codex (`mcpServer/elicitation/request`).
//!
//! Codex asks this way before it runs an MCP tool: a message, the tool and its arguments in `_meta`, and
//! an empty form. That is a yes or no, and a phone can give it. A request with fields to fill in, a page
//! to open or a sign-in is not: the phone may turn it down, so a runtime with no window is not left
//! waiting for ever, but only the computer may accept it.
//!
//! Shapes read from Codex 0.175 on 2026-12-09: the request carries `_meta.codex_approval_kind =
//! "mcp_tool_call"` and `_meta.persist = ["session", "always"]`; the answer is
//! `{"action":"accept","content":{}}`, with `"_meta":{"persist":"session"}` to stop being asked for the
//! same tool in this conversation, or `{"action":"decline"}` / `{"action":"cancel"}`.
use anyhow::{Context, Result, bail, ensure};
use serde_json::Value;

pub(crate) const METHOD: &str = "mcpServer/elicitation/request";
/// Advertised to phones: this helper hands the request over with a token and takes the answer.
pub(crate) const CAPABILITY: &str = "approvals.mcpConsent.v1";

/// A confirmation with nothing to fill in.
pub(crate) fn simple(params: &Value) -> bool {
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

/// Whether the request itself offers to remember the answer for `scope`.
fn offers(params: &Value, scope: &str) -> bool {
    match &params["_meta"]["persist"] {
        Value::String(offered) => offered == scope,
        Value::Array(offered) => offered.iter().any(|value| value == scope),
        _ => false,
    }
}

/// A phone's answer: yes (once, or for this conversation where the request offers it) to a simple
/// confirmation, or no to anything. "Always" changes the computer's configuration and is left to it.
pub(crate) fn validate(params: &Value, response: &Value) -> Result<()> {
    let object = response.as_object().context("MCP response must be an object")?;
    match response["action"].as_str() {
        Some("decline" | "cancel") => ensure!(object.len() == 1, "Unsupported MCP response"),
        Some("accept") => {
            ensure!(simple(params), "Complete this interaction on desktop");
            ensure!(response["content"].as_object().is_some_and(|content| content.is_empty()), "Unsupported MCP response");
            match object.get("_meta") {
                None => ensure!(object.len() == 2, "Unsupported MCP response"),
                Some(meta) => ensure!(
                    object.len() == 3
                        && meta.as_object().is_some_and(|meta| meta.len() == 1)
                        && meta["persist"] == "session"
                        && offers(params, "session"),
                    "Decision is not offered by native runtime"
                ),
            }
        }
        _ => bail!("Unsupported MCP response"),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// As Codex 0.175 sent it for the Playwright server.
    fn tool_call() -> Value {
        json!({"threadId":"t","turnId":"u","serverName":"playwright","environmentId":null,"mode":"form",
            "_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"],"tool_name":"browser_navigate",
                "tool_annotations":{"readOnlyHint":false,"destructiveHint":true,"openWorldHint":true},
                "tool_description":"Navigate to a URL","tool_params":{"url":"about:blank"},
                "tool_params_display":[{"name":"url","value":"about:blank","display_name":"url"}]},
            "message":"Allow the playwright MCP server to run tool \"browser_navigate\"?",
            "requestedSchema":{"type":"object","properties":{}}})
    }

    #[test]
    fn a_tool_call_is_allowed_once_or_for_the_conversation_or_refused() {
        let request = tool_call();
        for response in [json!({"action":"accept","content":{}}), json!({"action":"accept","content":{},"_meta":{"persist":"session"}}),
            json!({"action":"decline"}), json!({"action":"cancel"})] {
            validate(&request, &response).unwrap_or_else(|error| panic!("{response}: {error}"));
        }
    }

    #[test]
    fn nothing_is_remembered_that_was_not_offered_and_never_for_good() {
        let request = tool_call();
        for response in [json!({"action":"accept","content":{},"_meta":{"persist":"always"}}),
            json!({"action":"accept","content":{},"_meta":{"persist":"session","other":1}}),
            json!({"action":"accept","content":{"url":"https://example.org"}}), json!({"action":"accept"}),
            json!({"action":"accept","content":{},"extra":true}), json!({"action":"decline","content":{}}),
            json!({"action":"approve"}), json!({"decision":"accept"}), json!("accept")] {
            assert!(validate(&request, &response).is_err(), "{response}");
        }
        let mut once = tool_call();
        once["_meta"]["persist"] = json!("always");
        assert!(validate(&once, &json!({"action":"accept","content":{},"_meta":{"persist":"session"}})).is_err());
        once["_meta"].as_object_mut().unwrap().remove("persist");
        assert!(validate(&once, &json!({"action":"accept","content":{},"_meta":{"persist":"session"}})).is_err());
        validate(&once, &json!({"action":"accept","content":{}})).unwrap();
    }

    #[test]
    fn a_form_a_page_or_a_sign_in_can_only_be_turned_down() {
        let mut form = tool_call();
        form["requestedSchema"] = json!({"type":"object","properties":{"password":{"type":"string"}},"required":["password"]});
        let mut page = tool_call();
        page["mode"] = json!("url");
        let mut sign_in = tool_call();
        sign_in["_meta"]["codex_approval_kind"] = json!("browser_auth");
        let mut widget = tool_call();
        widget["_meta"]["openai/elicitation"] = json!({});
        for request in [form, page, sign_in, widget] {
            assert!(!simple(&request));
            assert!(validate(&request, &json!({"action":"accept","content":{}})).is_err());
            validate(&request, &json!({"action":"decline"})).unwrap();
            validate(&request, &json!({"action":"cancel"})).unwrap();
        }
    }
}
