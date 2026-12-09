//! Native MCP consent uses its original request ID and the ordinary phone reply path.
//! Only a confirmation with no requested input fields fits a two-button approval.
use super::*;

pub(super) fn is_simple_approval(params: &Value) -> bool {
    crate::mcp_consent::simple(params)
}

pub(super) fn response(params: &Value, approved: bool) -> Result<Value> {
    ensure!(is_simple_approval(params), "MCP request requires a different input form");
    Ok(if approved {
        json!({"action":"accept","content":{}})
    } else {
        json!({"action":"decline"})
    })
}
