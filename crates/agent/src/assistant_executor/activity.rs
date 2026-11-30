//! Bounded, display-only tool history. Never authority to retry a native call.
use super::*;

const MAX_STEPS: usize = 64;

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Activity {
    pub id: String,
    pub kind: String,
    pub label: String,
    pub status: String,
    pub started_at_ms: Option<i64>,
    pub completed_at_ms: Option<i64>,
    pub detail: Option<String>,
}

fn label(text: &str) -> String {
    text.chars().map(|c| if c.is_control() { ' ' } else { c }).take(160).collect::<String>().trim().to_owned()
}

fn browser_tool(item: &Value) -> bool {
    let server = item["server"].as_str().unwrap_or_default().to_ascii_lowercase();
    let tool = item["tool"].as_str().unwrap_or_default().to_ascii_lowercase();
    server.contains("cua") || server.contains("computer_use") || tool.contains("cua_repl")
}

/// Titles are explicitly supplied tool metadata; do not expose arbitrary arguments or output.
fn description(item: &Value) -> Option<(&'static str, String)> {
    let text = |key: &str| item[key].as_str().unwrap_or_default();
    let (kind, fallback) = match text("type") {
        "commandExecution" => ("command", "执行命令"),
        "fileChange" => ("file_change", "修改文件"),
        "webSearch" => ("web_search", "搜索网页"),
        "mcpToolCall" | "dynamicToolCall" if browser_tool(item) => ("browser", "操作浏览器或应用"),
        "mcpToolCall" | "dynamicToolCall" => ("tool", "调用工具"),
        "collabAgentToolCall" | "subAgentActivity" => ("subagent", "处理子任务"),
        _ => return None,
    };
    let args = item["arguments"].as_str().and_then(|s| serde_json::from_str::<Value>(s).ok());
    let args = args.as_ref().unwrap_or(&item["arguments"]);
    let title = args["title"].as_str().or_else(|| item["title"].as_str());
    let tool_label = match text("tool") {
        "assistant_search_projects" => Some("查找项目"),
        "assistant_list_project_sessions" | "assistant_list_sessions" => Some("查看对话列表"),
        "assistant_read_session" | "assistant_read_main" => Some("阅读对话"),
        "assistant_list_jobs" | "assistant_progress" => Some("查看任务进度"),
        "assistant_read_project_file" => Some("读取项目文件"),
        "assistant_list_project_files" => Some("查看项目文件"),
        _ => None,
    };
    let name = match kind {
        "command" => item["command"].as_str(),
        "file_change" => item["changes"].as_array().and_then(|v| v.first()).and_then(|v| v["path"].as_str()),
        "web_search" => item["query"].as_str(),
        _ => title.or(tool_label).or_else(|| item["tool"].as_str()),
    }.filter(|v| !v.trim().is_empty()).unwrap_or(fallback);
    Some((kind, label(name)))
}

fn known_error(item: &Value, message: &str) -> bool {
    // Only classify the known tool error; the output itself stays out of the phone projection.
    [&item["error"], &item["result"], &item["contentItems"]].iter().any(|v| {
        v.to_string().to_ascii_lowercase().contains(message)
    })
}

impl<R: RuntimeIo> HostExecutor<R> {
    pub fn activity(&self, operation: &str) -> Vec<Activity> {
        self.state.activity.get(operation).cloned().unwrap_or_default()
    }

    /// `started=None` is a history read, not evidence that a tool just started now.
    pub(super) fn observe_activity(&mut self, operation: &str, item: &Value, started: Option<bool>, now: i64) {
        if self.state.redacted_operations.contains(operation) { return; }
        let Some((kind, name)) = description(item) else { return };
        let Some(id) = item["id"].as_str().filter(|id| !id.is_empty() && id.len() <= 256) else { return };
        let steps = self.state.activity.entry(operation.to_owned()).or_default();
        let existing = steps.iter().position(|s| s.id == id);
        // A replayed start cannot revive a completed native item.
        if started == Some(true) && existing.is_some_and(|i| steps[i].status != "running" && steps[i].status != "unknown") { return; }
        let timeout = kind == "browser" && known_error(item, "computer use app approval timed out");
        let disconnected = kind == "browser" && known_error(item, "computer use native pipe is unavailable");
        let status = if timeout || disconnected || item["success"] == false || item["result"]["isError"] == true
            || !item["error"].is_null() || item["exitCode"].as_i64().is_some_and(|code| code != 0)
            || matches!(item["status"].as_str(), Some("failed" | "declined")) {
            "failed"
        } else if matches!(item["status"].as_str(), Some("interrupted" | "cancelled")) {
            "interrupted"
        } else if started == Some(false) || item["status"] == "completed" {
            "completed"
        } else { "running" };
        if existing.is_some_and(|i| steps[i].status != "running" && steps[i].status != "unknown"
            && (status == "running" || (steps[i].status == "failed" && status == "completed"))) { return; }
        let native_duration = item["durationMs"].as_i64().filter(|ms| *ms >= 0);
        let native_start = item["startedAtMs"].as_i64().filter(|v| *v > 0);
        let completed = if status == "running" { None } else {
            item["completedAtMs"].as_i64().filter(|v| *v > 0)
                .or_else(|| existing.and_then(|i| steps[i].completed_at_ms))
                .or_else(|| native_start.zip(native_duration).and_then(|(start, ms)| start.checked_add(ms)))
                .or_else(|| started.is_some().then_some(now))
        };
        let start = native_start
            .or_else(|| existing.and_then(|i| steps[i].started_at_ms))
            .or_else(|| completed.zip(native_duration).map(|(end, ms)| end.saturating_sub(ms).max(0)))
            .or_else(|| (started == Some(true)).then_some(now));
        let detail = if timeout {
            Some("应用授权等待超时；下次操作时可在手机处理授权。".into())
        } else if disconnected {
            Some("电脑控制通道已断开；下次操作前会刷新连接配置。".into())
        } else if status == "failed" {
            existing.filter(|i| steps[*i].status == "failed").and_then(|i| steps[i].detail.clone())
                .or_else(|| Some(if item["status"] == "declined" { "操作已拒绝" } else { "工具执行失败" }.into()))
        } else if kind == "browser" && status == "running" {
            Some("正在访问应用；需要授权时会在手机上显示。".into())
        } else { None };
        let name = existing.filter(|_| item["arguments"].is_null()).map(|i| steps[i].label.clone()).unwrap_or(name);
        let step = Activity { id: id.to_owned(), kind: kind.into(), label: name, status: status.into(),
            started_at_ms: start, completed_at_ms: completed, detail };
        if let Some(i) = existing { steps[i] = step; }
        else {
            if steps.len() == MAX_STEPS {
                // Keep unfinished work visible when a long turn produces many completed steps.
                let drop = steps.iter().position(|s| s.status != "running").unwrap_or(0);
                steps.remove(drop);
            }
            steps.push(step);
        }
    }

    pub(super) fn settle_activity(&mut self, operation: &str, turn: &Value, now: i64) {
        for item in turn["items"].as_array().into_iter().flatten() {
            self.observe_activity(operation, item, None, now);
        }
        let status = match turn["status"].as_str() {
            Some("completed") => "unknown", // A turn ending does not prove every tool succeeded.
            Some("failed") => "failed",
            Some("interrupted") => "interrupted",
            _ => return,
        };
        for step in self.state.activity.entry(operation.into()).or_default().iter_mut().filter(|s| s.status == "running") {
            step.status = status.into();
            step.completed_at_ms = Some(now);
            step.detail = (status == "unknown").then(|| "本轮已结束，工具结果未确认".into());
        }
    }
}
