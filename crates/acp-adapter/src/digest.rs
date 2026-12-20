//! What was said in a conversation, short enough to give to an agent that was not there: the
//! first request, then the latest turns, each as what was asked, what was answered and what was
//! done. It is how a conversation is carried into a session that knows nothing of it: a fork, a
//! session the agent lost, a compaction done here, a hand-over to another agent. Turns are read
//! in the shape `thread/read` gives them, Codex's own, so the helper digests Codex's the same way.
use crate::store::clip;
use serde_json::Value;

/// What a digest may weigh, in bytes of text.
pub const BUDGET: usize = 24_000;
const REQUEST: usize = 3_000;
const ASKED: usize = 2_000;
const ANSWERED: usize = 4_000;
const COMMANDS: usize = 6;
const FILES: usize = 12;

/// Context Pocket itself put ahead of a message (a hand-over, a delegated task) is not what the
/// reader said: only what follows it is.
pub const CONTEXT_OPEN: &str = "<pocket-context";
pub const CONTEXT_CLOSE: &str = "</pocket-context>";

/// A message without the context Pocket put ahead of it.
pub fn without_context(text: &str) -> &str {
    let trimmed = text.trim_start();
    if !trimmed.starts_with(CONTEXT_OPEN) {
        return text;
    }
    match trimmed.find(CONTEXT_CLOSE) {
        Some(end) => trimmed[end + CONTEXT_CLOSE.len()..].trim_start(),
        None => text,
    }
}

fn asked(item: &Value) -> String {
    let parts = item["content"].as_array().into_iter().flatten();
    let texts: Vec<&str> = parts.filter(|part| part["type"] == "text").filter_map(|part| part["text"].as_str()).collect();
    without_context(&texts.join("\n")).trim().to_owned()
}

fn short(text: &str, limit: usize) -> String {
    clip(text.trim(), limit).0
}

fn first<'a>(turn: &'a Value, kind: &str) -> Option<&'a Value> {
    turn["items"].as_array()?.iter().find(|item| item["type"] == kind)
}

/// One turn: what was asked, the answer it ended on, the commands it ran and the files it changed.
fn told(turn: &Value) -> Option<String> {
    let items = turn["items"].as_array()?;
    let mut lines = Vec::new();
    let request = first(turn, "userMessage").map(asked).unwrap_or_default();
    if !request.is_empty() {
        lines.push(format!("User: {}", short(&request, ASKED)));
    }
    let answers: Vec<&str> =
        items.iter().filter(|item| item["type"] == "agentMessage").filter_map(|item| item["text"].as_str()).collect();
    let answer = items
        .iter()
        .rev()
        .find(|item| item["type"] == "agentMessage" && item["phase"] == "final_answer")
        .and_then(|item| item["text"].as_str())
        .or(answers.last().copied())
        .map(str::trim)
        .filter(|text| !text.is_empty());
    if let Some(answer) = answer {
        lines.push(format!("Assistant: {}", short(answer, ANSWERED)));
    }
    let commands: Vec<String> = items
        .iter()
        .filter(|item| item["type"] == "commandExecution")
        .filter_map(|item| {
            let command = short(item["command"].as_str()?, 200).replace('\n', " ");
            Some(match item["exitCode"].as_i64() {
                Some(0) | None => format!("`{command}`"),
                Some(code) => format!("`{command}` (exit {code})"),
            })
        })
        .collect();
    if !commands.is_empty() {
        let more = commands.len().saturating_sub(COMMANDS);
        let shown = commands[more..].join("; ");
        lines.push(if more > 0 { format!("Ran ({more} earlier not shown): {shown}") } else { format!("Ran: {shown}") });
    }
    let mut files: Vec<&str> = Vec::new();
    for change in items.iter().filter(|item| item["type"] == "fileChange").flat_map(|item| item["changes"].as_array().into_iter().flatten()) {
        if let Some(path) = change["path"].as_str().filter(|path| !files.contains(path)) {
            files.push(path);
        }
    }
    if !files.is_empty() {
        let more = files.len().saturating_sub(FILES);
        let shown = files[..files.len() - more].join(", ");
        lines.push(if more > 0 { format!("Changed: {shown} and {more} more") } else { format!("Changed: {shown}") });
    }
    match turn["status"].as_str() {
        Some("interrupted") => lines.push("(This turn was stopped before it finished.)".into()),
        Some("failed") => lines.push("(This turn failed.)".into()),
        _ => {}
    }
    (!lines.is_empty()).then(|| lines.join("\n"))
}

/// The conversation `turns` hold, within `budget`: the first request whole, then as many of the
/// latest turns as fit, oldest first, and how many between were left out. None when nothing
/// was said.
pub fn digest(turns: &[Value], budget: usize) -> Option<String> {
    let request = turns.iter().filter_map(|turn| first(turn, "userMessage")).map(asked).find(|text| !text.is_empty());
    let told: Vec<(usize, String)> = turns.iter().enumerate().filter_map(|(index, turn)| Some((index, told(turn)?))).collect();
    if told.is_empty() {
        return None;
    }
    let mut out = String::new();
    if let Some(request) = &request {
        out.push_str("# The first request\n");
        out.push_str(&short(request, REQUEST));
        out.push_str("\n\n");
    }
    let mut left = budget.saturating_sub(out.len());
    let mut kept = Vec::new();
    for (index, text) in told.iter().rev() {
        // The newest turn is always told, cut down if it must be.
        let cut = kept.is_empty() && text.len() > left;
        let text = if cut { clip(text, left.max(600)).0 } else { text.clone() };
        if !cut && text.len() > left {
            break;
        }
        left = left.saturating_sub(text.len() + 16);
        kept.push((*index, text));
    }
    kept.reverse();
    let omitted = told.len() - kept.len();
    out.push_str(&match omitted {
        0 => "# The turns so far\n".to_owned(),
        n => format!("# The latest turns ({n} earlier left out)\n"),
    });
    for (index, text) in kept {
        out.push_str(&format!("\n## Turn {}\n{text}\n", index + 1));
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn turn(asked: &str, answered: &str) -> Value {
        json!({"id":"t","status":"completed","items":[
            {"type":"userMessage","content":[{"type":"text","text":asked},{"type":"localImage","path":"C:/x.png"}]},
            {"type":"reasoning","summary":["thinking it over"]},
            {"type":"agentMessage","text":"Looking.","phase":"commentary"},
            {"type":"commandExecution","command":"cargo test","exitCode":101},
            {"type":"fileChange","changes":[{"path":"src/a.rs"},{"path":"src/b.rs"},{"path":"src/a.rs"}]},
            {"type":"agentMessage","text":answered,"phase":"final_answer"}]})
    }

    #[test]
    fn a_turn_is_told_by_what_was_asked_answered_and_done() {
        let said = digest(&[turn("Fix the login page", "Fixed: the form now submits.")], BUDGET).unwrap();
        assert!(said.starts_with("# The first request\nFix the login page\n\n# The turns so far\n\n## Turn 1\n"), "{said}");
        assert!(said.contains("User: Fix the login page\nAssistant: Fixed: the form now submits.\nRan: `cargo test` (exit 101)\nChanged: src/a.rs, src/b.rs\n"), "{said}");
        assert!(!said.contains("thinking it over") && !said.contains("Looking."), "neither thoughts nor asides are carried");
        assert_eq!(digest(&[], BUDGET), None);
        assert_eq!(digest(&[json!({"id":"t","items":[]})], BUDGET), None);
    }

    #[test]
    fn the_first_request_and_the_latest_turns_are_kept_when_not_everything_fits() {
        let long = "x".repeat(1500);
        let turns: Vec<Value> = (1..=30).map(|n| turn(&format!("ask {n} {long}"), &format!("answer {n} {long}"))).collect();
        let said = digest(&turns, 12_000).unwrap();
        assert!(said.len() <= 12_600, "{}", said.len());
        assert!(said.contains("# The first request\nask 1 "));
        assert!(said.contains("## Turn 30\n") && said.contains("answer 30 "), "the newest turn is told");
        assert!(!said.contains("## Turn 2\n"));
        let left_out: usize = said.split("# The latest turns (").nth(1).unwrap().split(' ').next().unwrap().parse().unwrap();
        assert_eq!(left_out + said.matches("\n## Turn ").count(), 30);
        // One turn larger than everything allowed is still told, cut down.
        let huge = digest(&[turn("ask", &"y".repeat(100_000))], 2_000).unwrap();
        assert!(huge.len() < 6_000 && huge.contains("bytes omitted"), "{}", huge.len());
    }

    #[test]
    fn context_pocket_put_ahead_of_a_message_is_not_carried_again() {
        let message = "<pocket-context kind=\"handoff\" from=\"Codex\">\n# The first request\nold\n</pocket-context>\n\nCarry on with the tests";
        assert_eq!(without_context(message), "Carry on with the tests");
        assert_eq!(without_context("plain"), "plain");
        assert_eq!(without_context("<pocket-context never closed"), "<pocket-context never closed");
        let said = digest(&[turn(message, "Done.")], BUDGET).unwrap();
        assert!(said.contains("User: Carry on with the tests") && !said.contains("old"), "{said}");
        let stopped = json!({"id":"t","status":"interrupted","items":[{"type":"userMessage","content":[{"type":"text","text":"go"}]}]});
        assert!(digest(&[stopped], BUDGET).unwrap().ends_with("(This turn was stopped before it finished.)\n"));
    }
}
