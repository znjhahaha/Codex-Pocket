//! The helper's side of the wire: one JSON object per line each way, as the Runtime Host
//! frames a native's standard streams.
use crate::{
    MAX_FRAME,
    adapter::{Adapter, Options},
};
use serde_json::{Value, json};
use std::time::Duration;
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader},
    sync::mpsc,
};

/// A frame the Runtime Host would refuse ends its connection to the native, so one is never
/// sent: a reply that long becomes an error, an event that long is not sent.
fn frame(value: &Value) -> Option<Vec<u8>> {
    let mut bytes = serde_json::to_vec(value).ok()?;
    if bytes.len() + 1 >= MAX_FRAME {
        eprintln!("pocket-acp-adapter: a frame of {} bytes was withheld", bytes.len());
        if value.get("method").is_some() {
            return None;
        }
        let error = json!({"code":-32603,"message":"The reply is too large to send"});
        bytes = serde_json::to_vec(&json!({"id":value["id"],"error":error})).ok()?;
    }
    bytes.push(b'\n');
    Some(bytes)
}

/// Serves one helper until it closes its end. Nothing but frames is written to `writer`.
pub async fn serve<R, W>(options: Options, reader: R, writer: W) -> anyhow::Result<()>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let (out, mut frames) = mpsc::unbounded_channel::<Value>();
    let adapter = Adapter::open(options, out)?;
    let writing = tokio::spawn(async move {
        let mut writer = writer;
        while let Some(value) = frames.recv().await {
            let mut bytes = frame(&value).unwrap_or_default();
            // What is already waiting leaves in the same write.
            while bytes.len() < 64 * 1024
                && let Ok(value) = frames.try_recv()
            {
                bytes.extend(frame(&value).unwrap_or_default());
            }
            if writer.write_all(&bytes).await.is_err() || writer.flush().await.is_err() {
                break;
            }
        }
    });
    let mut reader = BufReader::new(reader);
    let mut line = Vec::new();
    loop {
        line.clear();
        let read = (&mut reader).take(MAX_FRAME as u64 + 1).read_until(b'\n', &mut line).await;
        if !matches!(read, Ok(n) if n > 0) || line.last() != Some(&b'\n') {
            break;
        }
        let Ok(mut value) = serde_json::from_slice::<Value>(&line) else { continue };
        let id = value.get("id").filter(|id| !id.is_null()).cloned();
        match (value["method"].as_str().map(str::to_owned), id) {
            (Some(method), Some(id)) => {
                let (adapter, params) = (adapter.clone(), value["params"].take());
                tokio::spawn(async move { adapter.call(id, &method, params).await });
            }
            (None, Some(id)) => adapter.answer(&id, &value),
            // `initialized`, and any other notification: there is nothing to do for them.
            _ => {}
        }
    }
    adapter.shutdown().await;
    drop(adapter);
    let _ = tokio::time::timeout(Duration::from_millis(250), writing).await;
    Ok(())
}
