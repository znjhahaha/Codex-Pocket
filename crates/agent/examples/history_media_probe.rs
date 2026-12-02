//! Read-only acceptance of native viewed-image projection. Emits no text or bytes.
use anyhow::{Context, Result, ensure};
use pocket_agent::{history_catalog, media::{MediaOwner, MediaStore, NativeHistory}};
use serde_json::json;
use std::path::PathBuf;
fn main() -> Result<()> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if let [home, thread, flag, call] = args.as_slice() && flag == "--call" {
        return exec_gallery(&PathBuf::from(home), thread, call);
    }
    ensure!(args.len() == 4, "Pass CODEX_HOME THREAD IMAGE_FILENAME ISOLATED_STATE");
    let home=PathBuf::from(&args[0]);
    let page=history_catalog::read(&home,&args[1],None,20)?;
    let mut native=page["thread"].clone();native["turns"]=page["data"].clone();
    let mut roots=vec![std::env::temp_dir(),home.join("generated_images")];
    if let Some(cwd)=native["cwd"].as_str(){roots.push(PathBuf::from(cwd));}
    let proof=NativeHistory::from_native_thread(&native,"history-probe","persisted")?
        .with_image_roots(roots.into_iter().filter_map(|p|pocket_agent::workspace::native_image_root(&p).ok()).collect());
    let store=MediaStore::new(&args[3])?;
    let projected=store.project_with_history(&json!({"thread":native}),"history-probe","persisted",&args[1],&proof);
    let mut found=0;
    for turn in projected["thread"]["turns"].as_array().context("No turns")? {
        for item in turn["items"].as_array().context("No items")? {
            if item["type"]!="imageView" || !item["path"].as_str().is_some_and(|p|p.ends_with(&args[2])){continue}
            let block=&item["toolOutputBlocks"][0];ensure!(block["status"]=="ready","Viewed image is not readable: {}",block["status"]);
            let owner=MediaOwner{runtime_id:"history-probe".into(),connection_id:"persisted".into(),thread_id:args[1].clone(),turn_id:turn["id"].as_str().context("Turn missing")?.into(),item_id:item["id"].as_str().context("Item missing")?.into()};
            let mut bytes=Vec::new();
            loop {
                let chunk=store.read(&owner,block["mediaId"].as_str().context("No media")?,bytes.len() as u64,65536)?;
                ensure!(chunk["status"]=="ready","Image chunk unavailable");
                use base64::Engine;
                bytes.extend(base64::engine::general_purpose::STANDARD.decode(chunk["data"].as_str().context("No bytes")?)?);
                if chunk["eof"]==true {break}
            }
            ensure!(bytes==std::fs::read(item["path"].as_str().unwrap())?,"Image differs from native source");
            println!("{}",json!({"status":"ready","bytes":bytes.len(),"mime":block["mimeType"],"sameAsNative":true}));found+=1;
        }
    }
    ensure!(found>0,"Target viewed image absent from current page");
    Ok(())
}

/// Replay an exec result using only bytes retained in the selected conversation.
/// The media cache lives for this invocation and the original files are unnecessary.
fn exec_gallery(home: &std::path::Path, thread: &str, call: &str) -> Result<()> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    use serde_json::Value;
    let dir = tempfile::tempdir()?;
    let store = MediaStore::new(dir.path())?;
    let mut cursor = None;
    loop {
        let page = history_catalog::read(home, thread, cursor.as_deref(), 5)?;
        let mut native = page["thread"].clone();
        native["turns"] = page["data"].clone();
        let proof = NativeHistory::from_native_thread(&native, "history-probe", "persisted")?
            .with_viewed_output_profile(home, &pocket_agent::storage::config_store(home)?);
        let projected = store.project_with_history(
            &json!({"thread":native}),
            "history-probe",
            "persisted",
            thread,
            &proof,
        );
        for turn in projected["thread"]["turns"]
            .as_array()
            .context("No turns")?
        {
            let Some(item) = turn["items"]
                .as_array()
                .context("No items")?
                .iter()
                .find(|i| i["id"] == call)
            else {
                continue;
            };
            let source = pocket_agent::storage::read_physical(
                std::path::Path::new(native["path"].as_str().context("No rollout")?),
                64 * 1024 * 1024,
            )?;
            let original = source
                .split(|b| *b == b'\n')
                .filter_map(|line| serde_json::from_slice::<Value>(line).ok())
                .find(|r| {
                    r["type"] == "response_item"
                        && r["payload"]["type"] == "custom_tool_call_output"
                        && r["payload"]["call_id"] == call
                })
                .context("No call output")?;
            let original: Vec<_> = original["payload"]["output"]
                .as_array()
                .context("No output parts")?
                .iter()
                .filter(|b| b["type"] == "input_image")
                .collect();
            let blocks: Vec<_> = item["toolOutputBlocks"]
                .as_array()
                .context("No projected blocks")?
                .iter()
                .filter(|b| b["type"] == "image")
                .collect();
            ensure!(
                !original.is_empty() && blocks.len() == original.len(),
                "Gallery length differs"
            );
            let owner = MediaOwner {
                runtime_id: "history-probe".into(),
                connection_id: "persisted".into(),
                thread_id: thread.into(),
                turn_id: turn["id"].as_str().context("No turn")?.into(),
                item_id: call.into(),
            };
            for (slot, (block, part)) in blocks.into_iter().zip(original).enumerate() {
                let uri = part["image_url"].as_str().context("Missing image URL")?;
                let (mime, data) = uri
                    .strip_prefix("data:")
                    .and_then(|s| s.split_once(";base64,"))
                    .context("Not an inline image")?;
                let expected = STANDARD.decode(data)?;
                ensure!(
                    block["mimeType"] == mime && block["byteLength"] == expected.len(),
                    "Image metadata mismatch"
                );
                let id = block["mediaId"].as_str().context("Missing media ID")?;
                let mut offset = 0;
                let mut chunks = 0;
                while offset < expected.len() {
                    let chunk = store.read(&owner, id, offset as u64, 65536)?;
                    ensure!(
                        chunk["status"] == "ready"
                            && chunk["mediaId"] == id
                            && chunk["offset"] == offset
                            && chunk["size"] == expected.len()
                            && chunk["mimeType"] == mime,
                        "Chunk metadata mismatch"
                    );
                    let bytes = STANDARD.decode(chunk["data"].as_str().context("Missing data")?)?;
                    ensure!(
                        !bytes.is_empty()
                            && expected.get(offset..offset + bytes.len()) == Some(bytes.as_slice()),
                        "Image bytes differ"
                    );
                    offset += bytes.len();
                    chunks += 1;
                    ensure!(chunk["eof"] == (offset == expected.len()), "Incorrect EOF");
                }
                println!(
                    "{}",
                    json!({"image":slot+1,"mime":mime,"bytes":offset,"chunks":chunks,"sameAsRollout":true})
                );
            }
            return Ok(());
        }
        cursor = Some(
            page["nextCursor"]
                .as_str()
                .context("Call gallery absent from history")?
                .to_owned(),
        );
    }
}
