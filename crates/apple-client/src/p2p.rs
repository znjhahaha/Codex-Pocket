use crate::{
    PocketClient, PocketWireError, Result,
    config::Config,
    transport::{Opened, Pump},
};
use pocket_p2p::{DataChannelStream, Signal};
use serde_json::{Value, json};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

fn invalid() -> PocketWireError {
    PocketWireError::Protocol {
        code: "invalid_p2p_signal".into(),
    }
}
fn check(reply: &Value, id: &str, generation: u64) -> Result<()> {
    if reply["negotiationId"] != id || reply["networkGeneration"].as_u64() != Some(generation) {
        Err(invalid())
    } else {
        Ok(())
    }
}
fn request(client: &PocketClient, method: &str, params: Value) -> Result<Value> {
    serde_json::from_str(&client.request(method.into(), params.to_string(), None, 5000)?)
        .map_err(|_| invalid())
}
struct Signals {
    running: Arc<AtomicBool>,
    worker: Option<std::thread::JoinHandle<()>>,
}
impl Drop for Signals {
    fn drop(&mut self) {
        self.running.store(false, Ordering::SeqCst);
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

pub fn open(
    config: &Config,
    signaling: Arc<PocketClient>,
    mut credentials: Value,
    generation: u64,
    use_stun: bool,
) -> Result<(Opened, Value)> {
    let id = uuid::Uuid::new_v4().to_string();
    let started = request(
        &signaling,
        "p2p/start",
        json!({"negotiationId":id,"networkGeneration":generation,"useStun":use_stun}),
    )?;
    check(&started, &id, generation)?;
    let stun = started["stun"].as_str();
    if stun.is_some_and(|s| {
        !use_stun
            || s.len() > 256
            || !s.starts_with("stun:")
            || !s[5..]
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b".-:[]".contains(&b))
    }) {
        return Err(invalid());
    }
    let (tx, rx) = std::sync::mpsc::sync_channel(256);
    let overflow = Arc::new(AtomicBool::new(false));
    let callback_overflow = overflow.clone();
    let (stream, control) = DataChannelStream::new_with_stun(generation, None, stun, move |s| {
        if tx.try_send(s).is_err() {
            callback_overflow.store(true, Ordering::SeqCst);
        }
    })
    .map_err(|_| invalid())?;
    let control = Arc::new(control);
    control.start(false).map_err(|_| invalid())?;
    let running = Arc::new(AtomicBool::new(true));
    let active = running.clone();
    let peer = control.clone();
    let negotiation = id.clone();
    let worker = std::thread::spawn(move || {
        let work = || -> Result<()> {
            while active.load(Ordering::SeqCst) {
                if overflow.load(Ordering::SeqCst) {
                    return Err(invalid());
                }
                let mut signals = Vec::new();
                for s in rx.try_iter().take(32) {
                    signals.push(match s {
                        Signal::Description {
                            generation: g,
                            sdp,
                            kind,
                        } if g == generation => json!({"kind":"description","sdp":sdp,"type":kind}),
                        Signal::Candidate {
                            generation: g,
                            candidate,
                            mid,
                        } if g == generation => {
                            json!({"kind":"candidate","candidate":candidate,"mid":mid})
                        }
                        _ => return Err(invalid()),
                    });
                }
                if !signals.is_empty() {
                    request(
                        &signaling,
                        "p2p/signal",
                        json!({"negotiationId":negotiation,"networkGeneration":generation,"signals":signals}),
                    )?;
                }
                let reply = request(
                    &signaling,
                    "p2p/poll",
                    json!({"negotiationId":negotiation,"networkGeneration":generation}),
                )?;
                check(&reply, &negotiation, generation)?;
                if reply["phase"] == "ended" {
                    return Err(invalid());
                }
                let signals = reply["signals"]
                    .as_array()
                    .filter(|v| v.len() <= 32)
                    .ok_or_else(invalid)?;
                for signal in signals {
                    match signal["kind"].as_str() {
                        Some("description") => {
                            let sdp = signal["sdp"]
                                .as_str()
                                .filter(|s| !s.is_empty() && s.len() <= 65536)
                                .ok_or_else(invalid)?;
                            if signal["type"] != "offer" {
                                return Err(invalid());
                            }
                            peer.remote_description(generation, sdp, "offer")
                                .map_err(|_| invalid())?;
                        }
                        Some("candidate") => {
                            let candidate = signal["candidate"]
                                .as_str()
                                .filter(|s| !s.is_empty() && s.len() <= 4096)
                                .ok_or_else(invalid)?;
                            let mid = signal["mid"]
                                .as_str()
                                .filter(|s| !s.is_empty() && s.len() <= 256)
                                .ok_or_else(invalid)?;
                            peer.remote_candidate(generation, candidate, mid)
                                .map_err(|_| invalid())?;
                        }
                        _ => return Err(invalid()),
                    }
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            Ok(())
        };
        if work().is_err() {
            peer.close(false);
        }
    });
    let signals = Signals {
        running,
        worker: Some(worker),
    };
    let result = crate::runtime().block_on(async {
        tokio::time::timeout(Duration::from_secs(25), async {
            control.opened().await.map_err(|_| invalid())?;
            crate::transport::pinned(config, Box::new(stream), Pump::none()).await
        })
        .await
        .map_err(|_| PocketWireError::Transport {
            code: "p2p_timeout".into(),
        })?
    });
    drop(signals);
    if result.is_err() {
        control.close(false);
    }
    credentials["p2pNegotiationId"] = json!(id);
    credentials["p2pNetworkGeneration"] = json!(generation);
    Ok((result?, credentials))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stale_signaling_is_rejected() {
        assert!(
            check(
                &json!({"negotiationId":"one","networkGeneration":2}),
                "one",
                3
            )
            .is_err()
        );
        assert!(
            check(
                &json!({"negotiationId":"two","networkGeneration":3}),
                "one",
                3
            )
            .is_err()
        );
    }
}
