//! An exec result owns the images it emitted. Nested image views may complete in a
//! different order, so never attach individual output slots to their file names.
use super::{MediaStore, NativeHistory, history_media::open_history};
use anyhow::{Result, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    io::{BufRead, BufReader, Read},
    path::{Path, PathBuf},
};

#[derive(Deserialize, Default)]
#[serde(default)]
struct Item {
    id: String,
    path: String,
    r#type: String,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct Turn {
    turn_id: String,
}
#[derive(Deserialize, Default)]
#[serde(default)]
struct Payload {
    id: Option<String>,
    session_id: Option<String>,
    name: Option<String>,
    r#type: Option<String>,
    call_id: Option<String>,
    thread_id: Option<String>,
    turn_id: Option<String>,
    item: Option<Item>,
    internal_chat_message_metadata_passthrough: Option<Turn>,
}
#[derive(Deserialize)]
struct Record {
    r#type: String,
    #[serde(default)]
    payload: Payload,
}

struct Gallery {
    call: String,
    views: Vec<String>,
    turn: String,
    output: Value,
}
type Views = BTreeMap<(String, String), PathBuf>;

// Match only an uninterrupted exec / completed ImageViews / same-call output sequence.
// Token accounting in between the events carries no content.
fn galleries(path: &Path, thread: &str, wanted: &Views) -> Result<Vec<Gallery>> {
    const MAX_SCAN: u64 = 64 * 1024 * 1024;
    let file = open_history(path)?;
    let len = file.metadata()?.len();
    ensure!(len <= MAX_SCAN, "Rollout exceeds view recovery limit");
    let mut reader = BufReader::new(file.take(len));
    let mut line = Vec::new();
    let mut result = Vec::new();
    let mut pending: Option<Gallery> = None;
    let mut header = true;
    loop {
        line.clear();
        reader.read_until(b'\n', &mut line)?;
        if !line.ends_with(b"\n") {
            break;
        }
        let record: Record = serde_json::from_slice(&line)?;
        let p = record.payload;
        if header {
            ensure!(
                record.r#type == "session_meta"
                    && p.id.as_deref() == Some(thread)
                    && p.session_id
                        .as_deref()
                        .is_none_or(|session| session == thread),
                "Wrong rollout"
            );
            header = false;
            continue;
        }
        ensure!(record.r#type != "session_meta", "Ambiguous rollout");
        match (record.r#type.as_str(), p.r#type.as_deref()) {
            ("response_item", Some("custom_tool_call")) if p.name.as_deref() == Some("exec") => {
                pending = p
                    .call_id
                    .filter(|id| !id.is_empty() && id.len() <= 512)
                    .map(|call| Gallery {
                        call,
                        views: Vec::new(),
                        turn: String::new(),
                        output: Value::Null,
                    });
            }
            ("event_msg", Some("item_completed")) => {
                let matched = (|| {
                    let g = pending.as_mut()?;
                    let item = p.item.filter(|i| i.r#type == "ImageView")?;
                    let turn = p.turn_id?;
                    let path = url::Url::parse(&item.path).ok()?.to_file_path().ok()?;
                    if p.thread_id.as_deref() != Some(thread)
                        || (!g.turn.is_empty() && g.turn != turn)
                        || wanted.get(&(turn.clone(), item.id.clone())) != Some(&path)
                        || g.views.contains(&item.id)
                        || g.views.len() >= 256
                    {
                        return None;
                    }
                    g.turn = turn;
                    g.views.push(item.id);
                    Some(())
                })();
                if matched.is_none() {
                    pending = None;
                }
            }
            ("token_usage_record", _) => {}
            ("response_item", Some("custom_tool_call_output")) => {
                let Some(mut g) = pending.take() else {
                    continue;
                };
                if g.views.is_empty()
                    || p.call_id.as_ref() != Some(&g.call)
                    || p.internal_chat_message_metadata_passthrough
                        .as_ref()
                        .map(|m| &m.turn_id)
                        != Some(&g.turn)
                {
                    continue;
                }
                let mut record: Value = serde_json::from_slice(&line)?;
                let output = record["payload"]["output"].take();
                let Some(parts) = output.as_array() else {
                    continue;
                };
                if parts.len() > 256
                    || parts.iter().filter(|b| b["type"] == "input_image").count() != g.views.len()
                    || !parts.iter().all(|b| {
                        b["type"] == "input_text"
                            || (b["type"] == "input_image"
                                && b["image_url"]
                                    .as_str()
                                    .is_some_and(|s| s.starts_with("data:image/")))
                    })
                {
                    continue;
                }
                g.output = output;
                result.push(g);
            }
            _ => pending = None,
        }
    }
    Ok(result)
}

fn visit(page: &mut Value, mut f: impl FnMut(&str, &mut Vec<Value>)) {
    if let Some(turn) = page["turnId"].as_str().map(str::to_owned) {
        if let Some(items) = page["data"].as_array_mut() {
            f(&turn, items);
        }
        return;
    }
    let turns = if page.pointer("/thread/turns").is_some() {
        page.pointer_mut("/thread/turns")
    } else {
        page.get_mut("data")
    };
    for turn in turns.and_then(Value::as_array_mut).into_iter().flatten() {
        if let Some(id) = turn["id"].as_str().map(str::to_owned)
            && let Some(items) = turn["items"].as_array_mut()
        {
            f(&id, items);
        }
    }
}

pub(super) fn restore(
    store: &MediaStore,
    page: &mut Value,
    runtime: &str,
    connection: &str,
    thread: &str,
    history: &NativeHistory,
) {
    let mut wanted = Views::new();
    let mut missing = false;
    visit(page, |turn, items| {
        for item in items.iter().filter(|i| i["type"] == "imageView") {
            if let (Some(id), Some(path)) = (item["id"].as_str(), item["path"].as_str()) {
                missing |= item["toolOutputBlocks"][0]["status"] != "ready";
                wanted.insert((turn.into(), id.into()), path.into());
            }
        }
    });
    if !missing {
        return;
    }
    let Some(path) = history.viewed_rollout() else {
        return;
    };
    let Ok(groups) = galleries(&path, thread, &wanted) else {
        return;
    };
    visit(page, |turn, items| {
        for group in groups.iter().filter(|g| g.turn == turn) {
            let matches =
                |i: &Value| i["type"] == "imageView" && group.views.iter().any(|id| i["id"] == *id);
            if items.iter().any(|i| i["id"] == group.call)
                || items.iter().filter(|i| matches(i)).count() != group.views.len()
                || !items
                    .iter()
                    .any(|i| matches(i) && i["toolOutputBlocks"][0]["status"] != "ready")
            {
                continue;
            }
            let wrapper = json!({"threadId":thread,"turnId":turn,"item":{
                "id":group.call,"type":"functionCallOutput","tool":"exec","output":group.output,
                "pocketViewedImageGallery":true
            }});
            let mut projected = store.project(&wrapper, runtime, connection, thread);
            let item = projected["item"].take();
            let Some(blocks) = item["toolOutputBlocks"].as_array() else {
                continue;
            };
            if blocks
                .iter()
                .filter(|b| b["type"] == "image" && b["status"] == "ready")
                .count()
                != group.views.len()
            {
                continue;
            }
            let position = items.iter().position(matches).unwrap();
            items.retain(|i| !matches(i));
            items.insert(position, item);
        }
    });
}
