//! Authenticated application request routing, native ownership and replay.
#[path = "history_questions.rs"]
mod history_questions;
#[cfg(test)]
#[path = "broker/history_perf_tests.rs"]
mod history_perf_tests;
#[cfg(test)]
#[path = "broker/history_compat_tests.rs"]
mod history_compat_tests;
#[cfg(test)]
#[path = "broker/session_lifecycle_tests.rs"]
mod session_lifecycle_tests;
use crate::{
    access,
    attachments::{self, Attachment},
    auth::{self, DeviceStore},
    config::Config,
    error::{Code, classify},
    native::{self, Connected, NativeEvent, Rpc, RpcFailure},
    storage,
};
use anyhow::{Context, Result, bail};
use futures_util::{stream::FuturesUnordered, StreamExt};
use pocket_core::{
    directory::{
        ResolveError, RuntimeAdvertisement, RuntimeDirectory, RuntimeId, RuntimeSource, ThreadKey,
    },
    journal::{Cursor, EventJournal, JournalConfig, NativeEvent as JournalEvent, Replay},
    ledger::{Begin, CommandKey, CommandLedger, LedgerConfig, LedgerError, Status},
    native_process::NativeProcess,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    path::PathBuf,
    sync::Arc,
    time::Duration,
};
use tokio::sync::{Mutex, broadcast, mpsc};
mod v051;
mod session_access;
mod history;
mod history_native;
mod history_takeover;
mod stash_ai;
mod preview_evaluate;
mod desktop_control;
mod idle_yield;
mod agent_hosts;
mod collab;
mod team;
#[cfg(test)]
mod resilience_tests;
mod history_settings;
#[cfg(test)]
mod context_tests;
#[cfg(test)]
mod history_settings_tests;
#[path = "broker_usage.rs"]
mod usage_backend;
#[path = "broker_usage_v2.rs"]
mod usage_v2_backend;
#[path = "broker_handoff.rs"]
mod broker_handoff;
#[path = "broker_lifecycle.rs"]
mod broker_lifecycle;
#[path = "broker_assistant.rs"]
mod broker_assistant;

#[cfg(test)]
mod management_tests {
    use super::tests::{fixture, loaded, peer};
    use super::*;
    #[tokio::test]
    async fn extension_catalog_failure_is_local_and_status_read_is_concurrent() {
        let (_dir,b)=fixture().await;
        let mut native=peer(&b,"r","desktop").await;
        let mut caps=crate::capabilities::Capabilities::default();
        caps.0.insert("config/read".into(),["includeLayers".into()].into_iter().collect());
        caps.0.insert("skills/list".into(),Default::default());
        caps.0.insert("mcpServerStatus/list".into(),Default::default());
        let task=tokio::spawn({let b=b.clone();async move{b.request("phone","extensions/list",json!({"runtimeId":"r"})).await}});
        inventory_reply(&mut native,&caps,true,"v1").await;
        let skills=native.recv().await;
        assert_eq!(skills["method"],"skills/list");
        let status=tokio::time::timeout(Duration::from_secs(1),native.recv()).await.expect("MCP status must not wait for a stuck skills read");
        assert_eq!(status["method"],"mcpServerStatus/list");
        native.reply(&status,json!({"data":[{"name":"known","startupState":"ready"}]})).await;
        native.send(json!({"id":skills["id"],"error":{"code":-32000,"message":"private fixture failure"}})).await;
        let value=task.await.unwrap().unwrap();
        assert_eq!(value["categories"]["skills"]["status"],"unavailable");
        assert_eq!(value["categories"]["mcp"]["status"],"ready");
        assert!(value["data"].as_array().unwrap().iter().any(|row|row["name"]=="known"&&row["status"]=="ready"));
        assert!(!value.to_string().contains("private fixture failure"));
    }
    fn history(turns: bool) -> Value {
        json!({"thread":{"id":"t","cwd":"D:/fixture","updatedAt":1,"status":{"type":"idle"},"turns":if turns {json!([{ "id":"u","status":"completed","items":[{"id":"i","type":"userMessage","content":[{"type":"text","text":"original"}]}]}])} else {json!([])}}})
    }
    async fn inventory_reply(
        native: &mut crate::native::test_peer::Peer,
        caps: &crate::capabilities::Capabilities,
        enabled: bool,
        version: &str,
    ) {
        let request = native.recv().await;
        assert_eq!(request["method"], "pocket/status");
        native.reply(&request,json!({"runtimeId":"r","initialized":true,"schemaState":"ready","nativeCapabilities":caps})).await;
        let request = native.recv().await;
        assert_eq!(request["method"], "pocket/managementStatus");
        native
            .reply(
                &request,
                json!({"protocol":1,"initialized":true,"busy":false}),
            )
            .await;
        let request = native.recv().await;
        assert_eq!(request["method"], "config/read");
        assert_eq!(request["params"], json!({"includeLayers":true}));
        native.reply(&request,json!({"config":{"mcp_servers":{"known":{"enabled":enabled,"env":{"TOKEN":"PRIVATE"},"url":"PRIVATE"}}},"layers":[{"name":{"type":"user","file":"C:/PRIVATE/config.toml"},"version":version,"config":{"mcp_servers":{"known":{"enabled":enabled}}}}]})).await;
    }
    #[tokio::test]
    async fn v054_extension_apps_are_optional_cached_sanitized_and_never_toggle() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "r", "desktop").await;
        let installed = json!({"apps":[{"id":"PRIVATE-ID","runtimeName":"Calendar","enabled":true,"callable":false,"token":"PRIVATE-TOKEN","path":"C:/PRIVATE"}]});
        for (supported, reply, expected) in [
            (true, Some(installed.clone()), "ready"),
            (true, Some(json!({"apps":[]})), "ready"),
            (false, None, "unsupported"),
            (true, None, "unavailable"),
            (true, Some(json!({"apps":[{"id":"broken","enabled":true}]})), "unavailable"),
        ] {
            let mut caps = crate::capabilities::Capabilities::default();
            caps.0.insert("config/read".into(), ["includeLayers".into()].into_iter().collect());
            if supported {
                caps.0.insert("app/installed".into(), ["forceRefresh".into(), "threadId".into()].into_iter().collect());
            }
            b.state.lock().await.runtimes.get_mut("r").unwrap().capabilities = caps.clone();
            let task = tokio::spawn({
                let b = b.clone();
                async move { b.request("phone", "extensions/list", json!({"runtimeId":"r"})).await }
            });
            inventory_reply(&mut native, &caps, true, "native-v1").await;
            if supported {
                let request = native.recv().await;
                assert_eq!(request["method"], "app/installed");
                assert_eq!(request["params"], json!({"forceRefresh":false}));
                if let Some(reply) = &reply {
                    native.reply(&request, reply.clone()).await;
                } else {
                    native.send(json!({"id":request["id"],"error":{"code":-32601,"message":"PRIVATE native error"}})).await;
                }
            }
            let list = task.await.unwrap().unwrap();
            assert_eq!(list["status"], "ready");
            assert_eq!(list["appInventory"]["status"], expected);
            assert!(!list.to_string().contains("PRIVATE"));
            assert_eq!(list["data"][0]["kind"], "mcp");
            if reply.as_ref() == Some(&installed) {
                let app = &list["data"][1];
                assert_eq!(app["kind"], "app");
                assert_eq!(app["enabled"], true);
                assert_eq!(app["callable"], false);
                assert_eq!(app["reason"], "native_app_toggle_not_supported");
                assert_eq!(app["capabilities"]["update"], false);
                let p = json!({"runtimeId":"r","commandId":"app-toggle","id":app["id"],"enabled":false,"expectedVersion":list["version"]});
                let task = tokio::spawn({
                    let b = b.clone();
                    async move { b.request("phone", "extensions/update", p).await }
                });
                inventory_reply(&mut native, &caps, true, "native-v1").await;
                let request = native.recv().await;
                assert_eq!(request["method"], "app/installed");
                assert_eq!(request["params"], json!({"forceRefresh":false}));
                native.reply(&request, installed.clone()).await;
                // Preserve the explicit capability error without dispatching a native write.
                assert_eq!(crate::error::code(&task.await.unwrap().unwrap_err()), Code::Unsupported);
                let status = b.request("phone", "commands/status", json!({"commandId":"app-toggle"})).await.unwrap();
                assert_eq!(status["status"], "rejected");
            } else {
                assert_eq!(list["data"].as_array().unwrap().len(), 1);
            }
            native.assert_idle().await;
        }
    }
    #[tokio::test]
    async fn v054_extension_known_toggle_cas_reload_verification_and_dedupe() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "r", "desktop").await;
        let caps = crate::capabilities::Capabilities(
            [
                ("thread/read", vec!["threadId", "includeTurns"]),
                ("config/read", vec!["includeLayers"]),
                (
                    "config/value/write",
                    vec!["keyPath", "value", "mergeStrategy", "expectedVersion"],
                ),
                ("config/mcpServer/reload", vec![]),
            ]
            .into_iter()
            .map(|(m, f)| (m.into(), f.into_iter().map(str::to_owned).collect()))
            .collect(),
        );
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("r")
            .unwrap()
            .capabilities = caps.clone();
        let task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request("phone", "extensions/list", json!({"runtimeId":"r"}))
                    .await
            }
        });
        inventory_reply(&mut native, &caps, true, "native-v1").await;
        let list = task.await.unwrap().unwrap();
        assert!(!list.to_string().contains("PRIVATE"));
        assert_eq!(list["data"][0]["capabilities"]["update"], true);
        let p = json!({"runtimeId":"r","commandId":"toggle","id":list["data"][0]["id"],"enabled":false,"expectedVersion":list["version"]});
        let task = tokio::spawn({
            let b = b.clone();
            let p = p.clone();
            async move { b.request("phone", "extensions/update", p).await }
        });
        inventory_reply(&mut native, &caps, true, "native-v1").await;
        loaded(&mut native, &["t"]).await;
        let read = native.recv().await;
        native.reply(&read, history(false)).await;
        let write = native.recv().await;
        assert_eq!(write["method"], "config/value/write");
        assert_eq!(
            write["params"],
            json!({"keyPath":"mcp_servers.known.enabled","value":false,"mergeStrategy":"replace","expectedVersion":"native-v1"})
        );
        native
            .reply(&write, json!({"status":"ok","version":"native-v2"}))
            .await;
        loaded(&mut native, &["t"]).await;
        let read = native.recv().await;
        native.reply(&read, history(false)).await;
        let reload = native.recv().await;
        assert_eq!(reload["method"], "config/mcpServer/reload");
        assert!(reload["params"].is_null());
        native.reply(&reload, json!({})).await;
        inventory_reply(&mut native, &caps, false, "native-v2").await;
        let result = task.await.unwrap().unwrap();
        assert_eq!(result["data"][0]["enabled"], false);
        assert_eq!(
            b.request("phone", "extensions/update", p.clone())
                .await
                .unwrap(),
            result
        );
        native.assert_idle().await;
        let mut stale = p;
        stale["commandId"] = json!("stale");
        let task = tokio::spawn({
            let b = b.clone();
            async move { b.request("phone", "extensions/update", stale).await }
        });
        inventory_reply(&mut native, &caps, false, "native-v2").await;
        assert_eq!(
            crate::error::code(&task.await.unwrap().unwrap_err()),
            Code::Rejected
        );
        native.assert_idle().await;
    }
    #[tokio::test]
    async fn v054_edit_prepare_revert_verifies_history_and_deduplicates() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "r", "desktop").await;
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("r")
            .unwrap()
            .capabilities
            .0
            .insert(
                "thread/revert".into(),
                ["threadId", "beforeTurnId"]
                    .into_iter()
                    .map(str::to_owned)
                    .collect(),
            );
        let identity = json!({"runtimeId":"r","threadId":"t","turnId":"u","itemId":"i"});
        let task = tokio::spawn({
            let b = b.clone();
            let p = identity.clone();
            async move { b.request("phone", "thread/edit/prepare", p).await }
        });
        let read = native.recv().await;
        assert_eq!(read["method"], "thread/read");
        assert_eq!(read["params"], json!({"threadId":"t","includeTurns":true}));
        native.reply(&read, history(true)).await;
        let prepared = task.await.unwrap().unwrap();
        assert_eq!(prepared["allowed"], true);
        assert_eq!(prepared["text"], "original");
        let mut p = identity;
        p["commandId"] = json!("revert-command");
        p["version"] = prepared["version"].clone();
        p["editToken"] = prepared["editToken"].clone();
        let task = tokio::spawn({
            let b = b.clone();
            let p = p.clone();
            async move { b.request("phone", "thread/edit/revert", p).await }
        });
        loaded(&mut native, &["t"]).await;
        let read = native.recv().await;
        native.reply(&read, history(true)).await;
        let revert = native.recv().await;
        assert_eq!(revert["method"], "thread/revert");
        assert_eq!(revert["params"], json!({"threadId":"t","beforeTurnId":"u"}));
        native.reply(&revert, history(false)).await;
        let read = native.recv().await;
        assert_eq!(read["method"], "thread/read");
        native.reply(&read, history(false)).await;
        let result = task.await.unwrap().unwrap();
        assert_eq!(result["status"], "reverted");
        assert_eq!(
            b.request("phone", "thread/edit/revert", p).await.unwrap(),
            result
        );
        native.assert_idle().await;
        let status = b
            .request(
                "phone",
                "thread/edit/status",
                json!({"runtimeId":"r","threadId":"t","editToken":prepared["editToken"]}),
            )
            .await
            .unwrap();
        assert_eq!(status["status"], "reverted");
        assert_eq!(status["allowed"], true);
        let send = json!({"runtimeId":"r","commandId":"edited-send","preparedInput":prepared["preparedInput"],"method":"turn/start","params":{"threadId":"t","input":[{"type":"text","text":"edited"}]}});
        let task = tokio::spawn({
            let b = b.clone();
            let p = send.clone();
            async move { b.request("phone", "codex/request", p).await }
        });
        let read = native.recv().await;
        assert_eq!(read["method"], "thread/read");
        native.reply(&read, history(false)).await;
        loaded(&mut native, &["t"]).await;
        let request = native.recv().await;
        assert_eq!(request["method"], "turn/start");
        assert_eq!(
            request["params"]["input"],
            json!([{"type":"text","text":"edited"}])
        );
        assert!(request["params"].get("preparedInput").is_none());
        native.reply(&request, json!({"turn":{"id":"new"}})).await;
        assert_eq!(task.await.unwrap().unwrap()["turn"]["id"], "new");
        assert_eq!(
            b.request("phone", "codex/request", send).await.unwrap()["turn"]["id"],
            "new"
        );
        let status = b
            .request(
                "phone",
                "thread/edit/status",
                json!({"runtimeId":"r","threadId":"t","editToken":prepared["editToken"]}),
            )
            .await
            .unwrap();
        assert_eq!(status["status"], "sent");
        assert_eq!(status["sentTurnId"], "new");
        assert_eq!(status["allowed"], false);
        native.assert_idle().await;
    }
    #[tokio::test]
    async fn v054_unverified_revert_stays_unknown_reconciles_and_restart_expires_token() {
        let (dir, b) = fixture().await;
        b.save_devices(&*b.state.lock().await).unwrap();
        let mut native = peer(&b, "r", "desktop").await;
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("r")
            .unwrap()
            .capabilities
            .0
            .insert(
                "thread/revert".into(),
                ["threadId", "beforeTurnId"]
                    .into_iter()
                    .map(str::to_owned)
                    .collect(),
            );
        let identity = json!({"runtimeId":"r","threadId":"t","turnId":"u","itemId":"i"});
        let task = tokio::spawn({
            let b = b.clone();
            let p = identity.clone();
            async move { b.request("phone", "thread/edit/prepare", p).await }
        });
        let read = native.recv().await;
        native.reply(&read, history(true)).await;
        let proof = task.await.unwrap().unwrap();
        let mut p = identity;
        p["commandId"] = json!("unknown-revert");
        p["editToken"] = proof["editToken"].clone();
        p["version"] = proof["version"].clone();
        let task = tokio::spawn({
            let b = b.clone();
            let p = p.clone();
            async move { b.request("phone", "thread/edit/revert", p).await }
        });
        loaded(&mut native, &["t"]).await;
        let read = native.recv().await;
        native.reply(&read, history(true)).await;
        let revert = native.recv().await;
        native.reply(&revert, history(false)).await;
        let read = native.recv().await;
        native.reply(&read, history(true)).await;
        assert_eq!(
            crate::error::code(&task.await.unwrap().unwrap_err()),
            Code::Unknown
        );
        assert_eq!(
            b.request(
                "phone",
                "commands/status",
                json!({"commandId":"unknown-revert"})
            )
            .await
            .unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            crate::error::code(
                &b.request("phone", "thread/edit/revert", p)
                    .await
                    .unwrap_err()
            ),
            Code::Unknown
        );
        native.assert_idle().await;
        let status = json!({"runtimeId":"r","threadId":"t","editToken":proof["editToken"]});
        let task = tokio::spawn({
            let b = b.clone();
            let p = status.clone();
            async move { b.request("phone", "thread/edit/status", p).await }
        });
        let read = native.recv().await;
        native.reply(&read, history(false)).await;
        assert_eq!(task.await.unwrap().unwrap()["status"], "reverted");
        let (restored, _) = Broker::open(b.config.clone(), dir.path().into()).unwrap();
        let expired = restored
            .request("phone", "thread/edit/status", status)
            .await
            .unwrap();
        assert_eq!(expired["status"], "expired");
        assert_eq!(expired["allowed"], false);
        assert!(expired["preparedInput"].is_null());
        native.assert_idle().await;
    }
    #[tokio::test]
    async fn v054_consumed_send_without_authoritative_turn_id_never_replays() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "r", "desktop").await;
        let generation = b.state.lock().await.runtimes["r"].connection_id.clone();
        let now = storage::now();
        let original =
            crate::message_edit::inspect(&history(true)["thread"], "t", "u", "i").unwrap();
        let version = crate::message_edit::version(&history(false)["thread"]);
        let token = b.state.lock().await.edits.prepare(
            crate::message_edit::Prepared {
                device: "phone".into(),
                runtime: "r".into(),
                generation,
                thread: "t".into(),
                turn: "u".into(),
                item: "i".into(),
                proof: original,
                expires: now + 900,
                reverted_version: Some(version),
                revert_dispatched: true,
                consumed: false,
                sent_turn: None,
            },
            now,
        );
        let send = json!({"runtimeId":"r","commandId":"uncertain-send","preparedInput":token,"method":"turn/start","params":{"threadId":"t","input":[{"type":"text","text":"edited"}]}});
        let task = tokio::spawn({
            let b = b.clone();
            let p = send.clone();
            async move { b.request("phone", "codex/request", p).await }
        });
        let read = native.recv().await;
        native.reply(&read, history(false)).await;
        loaded(&mut native, &["t"]).await;
        let request = native.recv().await;
        assert_eq!(request["method"], "turn/start");
        native.reply(&request, json!({})).await;
        assert_eq!(
            crate::error::code(&task.await.unwrap().unwrap_err()),
            Code::Unknown
        );
        let status = b
            .request(
                "phone",
                "thread/edit/status",
                json!({"runtimeId":"r","threadId":"t","editToken":token}),
            )
            .await
            .unwrap();
        assert_eq!(status["status"], "unknown");
        assert_eq!(status["allowed"], false);
        assert_eq!(
            crate::error::code(
                &b.request("phone", "codex/request", send.clone())
                    .await
                    .unwrap_err()
            ),
            Code::Unknown
        );
        let mut fresh = send;
        fresh["commandId"] = json!("different-send");
        assert_eq!(
            crate::error::code(
                &b.request("phone", "codex/request", fresh)
                    .await
                    .unwrap_err()
            ),
            Code::Rejected
        );
        native.assert_idle().await;
    }
}

/// Streaming deltas from every desktop thread share this fan-out. A phone session
/// that is writing a large history reply over the relay must not fall behind it
/// after a few hundred tokens; lagging is handled in-band, never by disconnecting.
pub(crate) const NOTIFICATION_CAPACITY: usize = 4096;

struct Runtime {
    role: crate::native::NativeRole,
    readiness_started: std::time::Instant,
    schema_state: String,
    bridge_version: Option<String>,
    usage: crate::context_usage::UsageCache,
    config_home: PathBuf,
    settings: crate::settings::SettingsCache,
    // Earlier connections' cached permissions cannot authorize assistant work.
    assistant_permission_floor: u64,
    fast_models: BTreeSet<String>,
    capabilities: crate::capabilities::Capabilities,
    // Only authenticated status proves false; empty capabilities or a timeout do not.
    // This evidence belongs to this connection and is never persisted as a release.
    desktop_initialized: Option<bool>,
    rpc: Rpc,
    native_process: Option<NativeProcess>,
    connection_id: String,
    source: String,
    version: String,
    store: String,
    loaded: BTreeSet<String>,
    inventory_ready: bool,
    inventory_revision: uuid::Uuid,
    subscribed: BTreeSet<String>,
    /// Conversations begun through this connection in which nothing has been said yet. The connection
    /// that begins one hears from it already, and until its first turn Codex has nothing to resume it
    /// from (`thread/resume` is refused: "no rollout found"), so it is neither resumed nor given back.
    begun: BTreeSet<String>,
    journal: EventJournal,
}
#[derive(Clone)]
struct Pending {
    runtime: String,
    native_id: Value,
    event: Value,
    command: Option<CommandKey>,
    response: Option<Value>,
    // Arbitration closes the UI, but this command still awaits native handling.
    winner_received: bool,
}
#[derive(Clone, Serialize, Deserialize)]
struct OwnershipClaim {
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    auxiliary: bool,
    #[serde(flatten)]
    advertisement: RuntimeAdvertisement,
    #[serde(default)]
    native_process: Option<NativeProcess>,
}
struct State {
    questions: crate::questions::Receipts,
    edits: crate::message_edit::Edits,
    extensions: HashMap<String, crate::extensions::Inventory>,
    discovery_errors: BTreeSet<(String, String)>,
    devices: DeviceStore,
    ledger: CommandLedger,
    runtimes: BTreeMap<String, Runtime>,
    pending: HashMap<String, Pending>,
    attachments: HashMap<String, Attachment>,
    ownership: BTreeMap<String, OwnershipClaim>,
    ownership_persist_failed: bool,
    /// Bytes last written to ownership.json by this process. An identical
    /// inventory is not rewritten: each write is two fsyncs under the state lock.
    ownership_persisted: Option<Vec<u8>>,
}
pub struct Broker {
    assistant_permission_reader: std::sync::OnceLock<Arc<dyn crate::assistant_executor::ProjectPermissionReader>>,
    assistant_permission_handle: std::sync::OnceLock<tokio::runtime::Handle>,
    assistant: Mutex<Option<crate::assistant_product::Actor>>,
    assistant_error: Mutex<Option<&'static str>>,
    pub(crate) handoff: std::sync::OnceLock<Arc<crate::handoff::Handoff>>,
    access: Mutex<session_access::AccessStore>,
    access_drive: Mutex<()>,
    desktop_launch: Mutex<Option<u64>>,
    cli_launch: Mutex<()>,
    /// Other coding agents hosted as runtimes, and who is told of them.
    agents: agent_hosts::AgentHosts,
    /// Conversations handed on to, or given a task by, another.
    collab: collab::Collab,
    teams: team::Teams,
    /// Per config store: no CLI daemon start for session recovery before this.
    cli_start_retry: std::sync::Mutex<HashMap<String, std::time::Instant>>,
    /// Wakes discovery early when a phone queued work it is waiting for.
    discovery_wake: tokio::sync::Notify,
    /// Wakes the scan for runtimes, which no longer waits behind the work above.
    scan_wake: tokio::sync::Notify,
    discovery_watch: std::sync::Mutex<[RoundWatch; 2]>,
    request_times: std::sync::Mutex<RequestTimes>,
    /// When every online runtime last answered with its complete inventory.
    inventory_read: std::sync::Mutex<Option<std::time::Instant>>,
    /// The search each device has under way: a newer one of the same device ends it.
    searches: std::sync::Mutex<HashMap<String, Arc<std::sync::atomic::AtomicBool>>>,
    #[cfg(test)]
    discovery_fault: std::sync::atomic::AtomicBool,
    desktop_attach: Mutex<()>,
    /// Conversations held on the CLI that no phone has in front, and since when.
    unseen: std::sync::Mutex<idle_yield::Unseen>,
    inventory_refresh: Mutex<()>,
    media: Arc<crate::media::MediaStore>,
    media_histories: Arc<std::sync::Mutex<MediaHistoryCache>>,
    quota: crate::quota::Quota,
    native_usage: crate::native_usage::service::NativeUsage,
    pub push: Arc<crate::push::PushDelivery>,
    /// Pages on this computer that a paired phone is looking at.
    preview: crate::preview::Previews,
    push_delivery: Arc<Mutex<()>>,
    pub connection: Arc<crate::connection::Connection>,
    pub config: Config,
    state_dir: PathBuf,
    state: Mutex<State>,
    writes: Mutex<()>,
    lifecycle_reads: Mutex<()>,
    notifications: broadcast::Sender<Value>,
    native_events: mpsc::Sender<NativeEvent>,
}
/// How long phone requests take, by method: names and durations only, kept in memory.
/// A slow computer side was otherwise only visible as a phone that waits.
#[derive(Default)]
struct RequestTimes {
    methods: BTreeMap<String, (u64, u64, u64)>,
    slow: std::collections::VecDeque<Value>,
}
impl RequestTimes {
    const SLOW_MILLIS: u64 = 300;
    fn record(&mut self, method: String, taken: Duration, ok: bool) {
        if method.len() > 80 || !method.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b':' | b'.' | b'_' | b'-')) {
            return;
        }
        let millis = taken.as_millis().min(u128::from(u64::MAX)) as u64;
        // A read that waits for the page's socket to say something is long by design, not slow.
        if millis >= Self::SLOW_MILLIS && method != "preview/ws/read" {
            if self.slow.len() == 48 {
                self.slow.pop_front();
            }
            self.slow.push_back(json!({"method":method,"millis":millis,"ok":ok,"at":crate::connection::now()}));
        }
        if self.methods.len() < 128 || self.methods.contains_key(&method) {
            let entry = self.methods.entry(method).or_default();
            entry.0 += 1;
            entry.1 += millis;
            entry.2 = entry.2.max(millis);
        }
    }
    fn shown(&self) -> Value {
        json!({"methods":self.methods.iter().map(|(method,(count,total,longest))|
            json!({"method":method,"count":count,"averageMillis":total/(*count).max(1),"longestMillis":longest})).collect::<Vec<_>>(),
            "slow":self.slow})
    }
}
const SCAN: usize = 0;
const DRIVE: usize = 1;
/// Where one of discovery's two loops is, and how often it has had to be started again.
struct RoundWatch {
    stage: &'static str,
    since: Option<std::time::Instant>,
    rounds: u64,
    restarts: u64,
    stalled: u64,
}
impl Default for RoundWatch {
    fn default() -> Self {
        Self { stage: "starting", since: None, rounds: 0, restarts: 0, stalled: 0 }
    }
}
// Native-history media metadata; no message bodies or local image paths are retained.
type MediaHistoryKey = (String, String, String);
struct MediaHistoryMetadata {
    store: String,
    path: PathBuf,
    turns: BTreeSet<String>,
    image_roots: Vec<PathBuf>,
    // Only canonical IDs on the preceding pages of this exact cursor traversal.
    question_pages: BTreeMap<(String, String), BTreeSet<String>>,
    used: u64,
}
struct MediaHistoryProof {
    native: crate::media::NativeHistory,
    used: u64,
}
#[derive(Default)]
struct MediaHistoryCache {
    metadata: BTreeMap<MediaHistoryKey, MediaHistoryMetadata>,
    proofs: BTreeMap<(MediaHistoryKey, String), MediaHistoryProof>,
    /// Where the last projection's time went: names and durations only.
    stages: Vec<(&'static str, Duration)>,
}
impl MediaHistoryCache {
    fn project(
        &mut self,
        media: &crate::media::MediaStore,
        native: &Value,
        method: &str,
        runtime: &str,
        connection: &str,
        thread: &str,
        turn: &str,
        home: &std::path::Path,
        store: &str,
        extra_image_roots: &[PathBuf],
        request_cursor: Option<&str>,
    ) -> Result<Value> {
        let now = storage::now();
        self.stages.clear();
        let mut stage_started = std::time::Instant::now();
        self.metadata.retain(|(r, c, _), entry| {
            now.saturating_sub(entry.used) < 24 * 60 * 60 && (r != runtime || c == connection)
        });
        self.proofs.retain(|(key, _), entry| {
            now.saturating_sub(entry.used) < 24 * 60 * 60 && self.metadata.contains_key(key)
        });
        let key = (runtime.to_owned(), connection.to_owned(), thread.to_owned());
        if !thread.is_empty() {
            if let Some(id) = native.pointer("/thread/id").and_then(Value::as_str) {
                if matches!(method, "thread/read" | "thread/resume") && id != thread {
                    bail!("Native media history thread identity mismatch");
                }
            }
            for (field, expected) in [("threadId", thread), ("turnId", turn)] {
                if !expected.is_empty() && native.get(field).is_some_and(|id| id != expected) {
                    bail!("Native media page identity mismatch");
                }
            }
        }
        if method == "thread/read"
            && native.pointer("/thread/id").and_then(Value::as_str) == Some(thread)
        {
            if let Some(path) = native.pointer("/thread/path").and_then(Value::as_str) {
                match media_history_path(home, store, std::path::Path::new(path)) {
                    Ok(path) => {
                        let mut roots = extra_image_roots.to_vec();
                        if let Some(cwd) = native.pointer("/thread/cwd").and_then(Value::as_str) { roots.push(PathBuf::from(cwd)); }
                        let image_roots: Vec<_> = roots.into_iter().filter_map(|root| {
                            crate::workspace::native_image_root(&root).ok()
                        }).take(32).collect();
                        let changed = self
                            .metadata
                            .get(&key)
                            .is_some_and(|old| old.path != path || old.store != store);
                        if changed {
                            self.metadata.remove(&key);
                            self.proofs.retain(|(candidate, _), _| candidate != &key);
                        }
                        self.metadata
                            .entry(key.clone())
                            .or_insert_with(|| MediaHistoryMetadata {
                                store: store.into(),
                                path,
                                turns: BTreeSet::new(),
                                image_roots: image_roots.clone(),
                                question_pages: BTreeMap::new(),
                                used: now,
                            })
                            .used = now;
                        self.metadata.get_mut(&key).unwrap().image_roots = image_roots;
                    }
                    Err(_) => {
                        self.metadata.remove(&key);
                        self.proofs.retain(|(candidate, _), _| candidate != &key);
                    }
                }
            }
        }
        while self.metadata.len() > 128 {
            let oldest = self
                .metadata
                .iter()
                .min_by_key(|(_, entry)| entry.used)
                .map(|(key, _)| key.clone())
                .unwrap();
            self.metadata.remove(&oldest);
            self.proofs.retain(|(candidate, _), _| candidate != &oldest);
        }
        let proof = (|| -> Option<crate::media::NativeHistory> {
            if !matches!(method, "thread/turns/list" | "thread/items/list")
                && native.pointer("/thread/id").and_then(Value::as_str) != Some(thread)
            {
                return None;
            }
            let metadata = self.metadata.get_mut(&key)?;
            if metadata.store != store
                || media_history_path(home, store, &metadata.path).ok()? != metadata.path
            {
                return None;
            }
            let turns = media_history_turns(native, method, turn, &metadata.turns)?;
            metadata.used = now;
            for id in turns.iter().filter_map(|turn| turn["id"].as_str()) {
                metadata.turns.insert(id.into());
            }
            while metadata.turns.len() > 4096 {
                metadata.turns.pop_first();
            }
            let skeleton = json!({"id":thread,"path":metadata.path,"turns":turns,"imageRoots":metadata.image_roots});
            let signature = auth::hash(&skeleton.to_string());
            let proof_key = (key.clone(), signature);
            if let Some(proof) = self.proofs.get_mut(&proof_key) {
                proof.used = now;
                return Some(proof.native.clone());
            }
            let proof =
                crate::media::NativeHistory::from_native_thread(&skeleton, runtime, connection)
                    .ok()?.with_image_roots(metadata.image_roots.clone()).with_viewed_output_profile(home, store);
            while self.proofs.len() >= 256 {
                let oldest = self
                    .proofs
                    .iter()
                    .min_by_key(|(_, entry)| entry.used)
                    .map(|(key, _)| key.clone())?;
                self.proofs.remove(&oldest);
            }
            self.proofs.insert(
                proof_key,
                MediaHistoryProof {
                    native: proof.clone(),
                    used: now,
                },
            );
            Some(proof)
        })();
        self.stages.push(("proof", stage_started.elapsed()));
        stage_started = std::time::Instant::now();
        let mut supplemented = native.clone();
        if matches!(method, "thread/read" | "thread/turns/list" | "thread/items/list") {
            if let Some(metadata) = self.metadata.get_mut(&key) {
                let mut canonical = BTreeMap::new();
                let mut complete_traversal = true;
                if method == "thread/items/list" {
                    if let Some(cursor) = request_cursor {
                        if let Some(seen) = metadata.question_pages.get(&(turn.to_owned(), cursor.to_owned())) {
                            canonical.insert(turn.to_owned(), seen.clone());
                        } else {
                            // A cache miss means preceding native pages are unknown,
                            // not that they contained no canonical question cards.
                            complete_traversal = false;
                        }
                    }
                }
                let path = (proof.is_some() && complete_traversal).then_some(metadata.path.as_path());
                history_questions::project(&mut supplemented,path,thread,method,turn,&metadata.turns,&mut canonical);
                if method == "thread/items/list" {
                    if let Some(cursor) = native["nextCursor"].as_str().filter(|cursor| cursor.len() <= 8192) {
                        if !complete_traversal {
                            metadata.question_pages.remove(&(turn.to_owned(),cursor.to_owned()));
                        } else if let Some(seen) = canonical.remove(turn) {
                            while metadata.question_pages.len() >= 128 { metadata.question_pages.pop_first(); }
                            metadata.question_pages.insert((turn.to_owned(),cursor.to_owned()),seen);
                        }
                    }
                }
            } else {
                history_questions::project(&mut supplemented,None,thread,method,turn,&BTreeSet::new(),&mut BTreeMap::new());
            }
        }
        history_questions::sanitize_history(&mut supplemented);
        self.stages.push(("questions", stage_started.elapsed()));
        stage_started = std::time::Instant::now();
        let mut projected = match proof {
            Some(proof) => media.project_with_history(&supplemented, runtime, connection, thread, &proof),
            None => media.project(&supplemented, runtime, connection, thread),
        };
        media_connection_refs(&mut projected, runtime, connection, 0);
        self.stages.push(("media", stage_started.elapsed()));
        Ok(projected)
    }
}
pub(crate) fn media_history_path(
    home: &std::path::Path,
    store: &str,
    path: &std::path::Path,
) -> Result<PathBuf> {
    if storage::config_store(home)? != store
        || !path.is_absolute()
        || path.components().any(|part| {
            matches!(
                part,
                std::path::Component::ParentDir | std::path::Component::CurDir
            )
        })
        || path.extension().and_then(|ext| ext.to_str()) != Some("jsonl")
    {
        bail!("Invalid native media history path");
    }
    for ancestor in path.ancestors() {
        let metadata = std::fs::symlink_metadata(ancestor)?;
        if metadata.is_symlink() {
            bail!("Linked media history path");
        }
        #[cfg(windows)]
        {
            use std::os::windows::fs::MetadataExt;
            if metadata.file_attributes() & 0x400 != 0 {
                bail!("Linked media history path");
            }
        }
    }
    if !std::fs::metadata(path)?.is_file() {
        bail!("Invalid media history file");
    }
    let path = dunce::canonicalize(path)?;
    let home = dunce::canonicalize(home)?;
    for name in ["sessions", "archived_sessions"] {
        if let Ok(root) = dunce::canonicalize(home.join(name)) {
            if path.starts_with(&root) && path != root {
                return Ok(path);
            }
        }
    }
    bail!("Media history is outside the current native store");
}
fn media_history_turns(
    native: &Value,
    method: &str,
    requested_turn: &str,
    known_turns: &BTreeSet<String>,
) -> Option<Vec<Value>> {
    let turns: Vec<(&str, &[Value])> = match method {
        "thread/items/list" => {
            if !known_turns.contains(requested_turn) {
                return None;
            }
            vec![(requested_turn, native["data"].as_array()?)]
        }
        _ => {
            let turns = if method == "thread/turns/list" {
                native.get("data")?
            } else {
                native.pointer("/thread/turns")?
            };
            let turns = turns.as_array()?;
            if turns.len() > 4096 {
                return None;
            }
            let mut selected = Vec::new();
            for turn in turns {
                selected.push((
                    turn["id"].as_str()?,
                    match turn.get("items") {
                        Some(items) => items.as_array()?.as_slice(),
                        None => &[],
                    },
                ));
            }
            selected
        }
    };
    if turns.len() > 4096 {
        return None;
    }
    let mut result = Vec::new();
    let mut identities = BTreeSet::new();
    let mut part_count = 0;
    for (id, native_items) in turns {
        if !media_identity(id) {
            return None;
        }
        if !identities.insert(id.to_owned()) {
            return None;
        }
        let mut items = Vec::new();
        {
            for item in native_items {
                if item["type"] == "imageView" {
                    let id = item["id"].as_str().filter(|id| media_identity(id))?;
                    let path = item["path"].as_str().filter(|path| path.len() <= 4096)?;
                    part_count += 1;
                    if part_count > 16 * 1024 { return None; }
                    items.push(json!({"type":"imageView","id":id,"path":path}));
                    continue;
                }
                if item["type"] != "userMessage" {
                    items.push(json!({"type":"other"}));
                    continue;
                }
                let id = item["id"].as_str().filter(|id| media_identity(id))?;
                let parts = item["content"].as_array()?;
                part_count += parts.len();
                if parts.len() > 4096 || part_count > 16 * 1024 {
                    return None;
                }
                let content: Vec<_> = parts
                    .iter()
                    .map(|part| {
                        let kind = part["type"].as_str().unwrap_or("");
                        if !matches!(
                            kind,
                            "image"
                                | "inputImage"
                                | "input_image"
                                | "imageUrl"
                                | "image_url"
                                | "localImage"
                        ) {
                            return json!({"type":"other"});
                        }
                        let mut projected = json!({"type":kind});
                        if kind == "localImage" {
                            if let Some(path) = part.get("path").and_then(Value::as_str).filter(|path| path.len() <= 4096) { projected["path"] = json!(path); }
                        }
                        for field in ["fileId", "url", "imageUrl", "image_url", "data"] {
                            if let Some(value) = part.get(field) {
                                projected[field] = if value.is_null() {
                                    Value::Null
                                } else if value.as_str() == Some("") {
                                    json!("")
                                } else {
                                    json!(true)
                                };
                            }
                        }
                        projected
                    })
                    .collect();
                items.push(json!({"type":"userMessage","id":id,"content":content}));
            }
        }
        result.push(json!({"id":id,"items":items}));
    }
    Some(result)
}
fn media_identity(id: &str) -> bool {
    !id.is_empty() && id.len() <= 512 && !id.chars().any(char::is_control)
}
fn media_connection_refs(value: &mut Value, runtime: &str, connection: &str, depth: usize) {
    if depth > 64 {
        return;
    }
    if value["type"] == "image" && value["runtimeId"] == runtime && value.get("mediaId").is_some() {
        value["connectionId"] = json!(connection);
        return;
    }
    match value {
        Value::Array(values) => {
            for value in values {
                media_connection_refs(value, runtime, connection, depth + 1);
            }
        }
        Value::Object(values) => {
            for value in values.values_mut() {
                media_connection_refs(value, runtime, connection, depth + 1);
            }
        }
        _ => {}
    }
}
/// Where desktop-pasted attachments and generated images live, outside any project root.
fn image_roots(state_dir: &std::path::Path) -> Vec<PathBuf> {
    let mut roots = vec![state_dir.join("attachments"), std::env::temp_dir()];
    let home = std::env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("USERPROFILE")
                .or_else(|| std::env::var_os("HOME"))
                .map(|h| PathBuf::from(h).join(".codex"))
        });
    if let Some(home) = home {
        roots.push(home.join("generated_images"));
    }
    roots
}
fn field<'a>(v: &'a Value, name: &str) -> Result<&'a str> {
    v[name]
        .as_str()
        .filter(|s| !s.is_empty() && s.len() <= 4096)
        .ok_or_else(|| {
            classify(
                anyhow::anyhow!("Missing or invalid {name}"),
                Code::InvalidParams,
            )
        })
}
/// Characters of command output kept per item in a history snapshot.
pub(crate) const HISTORY_OUTPUT_TAIL: usize = 2000;

/// History pages travel through a bandwidth-limited relay. Command output is about two thirds
/// of a full page (4.9 of 7.6MB measured) yet the phone shows it only after an explicit expand,
/// so keep its tail (where results and errors are) and mark the item. Live deltas stay complete.
fn trim_history_outputs(value: &mut Value) {
    let trim = |turn: &mut Value| {
        let Some(items) = turn.get_mut("items").and_then(Value::as_array_mut) else {
            return;
        };
        for item in items.iter_mut().filter(|i| i["type"] == "commandExecution") {
            let Some(output) = item.get("aggregatedOutput").and_then(Value::as_str) else {
                continue;
            };
            let count = output.chars().count();
            if count <= HISTORY_OUTPUT_TAIL {
                continue;
            }
            let tail: String = output.chars().skip(count - HISTORY_OUTPUT_TAIL).collect();
            item["aggregatedOutput"] = Value::String(tail);
            item["pocketOutputTruncated"] = Value::Bool(true);
        }
    };
    if let Some(page) = value.get_mut("data").and_then(Value::as_array_mut) {
        for turn in page {
            trim(turn)
        }
    }
    if let Some(list) = value
        .pointer_mut("/thread/turns")
        .and_then(Value::as_array_mut)
    {
        for turn in list {
            trim(turn)
        }
    }
}

fn cursor_value(c: &Cursor) -> Value {
    json!({"epoch":c.epoch,"sequence":c.sequence})
}
impl Broker {
    pub fn install_handoff(&self, handoff:Arc<crate::handoff::Handoff>)->Result<()> {
        self.handoff.set(handoff).map_err(|_|anyhow::anyhow!("Handoff already installed"))
    }
    pub fn check_write_fence(&self)->Result<()> {
        if self.handoff.get().is_some_and(|h|!h.accepting_writes()) {
            return Err(classify(anyhow::anyhow!("Computer helper updating"),Code::OperationInProgress));
        }
        Ok(())
    }
}
impl Broker {
    async fn read_media(&self, device: &str, p: &Value) -> Result<Value> {
        let fields = [
            "runtimeId",
            "threadId",
            "turnId",
            "itemId",
            "mediaId",
            "offset",
            "maxBytes",
        ];
        if p.as_object()
            .is_none_or(|o| o.keys().any(|k| !fields.contains(&k.as_str())))
        {
            return Err(classify(
                anyhow::anyhow!("Invalid media read"),
                Code::InvalidParams,
            ));
        }
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let persisted=runtime.strip_prefix("history:");
        let generation=if let Some(store)=persisted {
            if !self.history_homes().await.contains_key(store)||self.coordinator_visibility()?.internal(store,Some(thread)){bail!("Unknown history media owner")}
            "persisted".to_owned()
        }else{self.edit_context(runtime).await?.1};
        let offset = match p.get("offset") {
            None => 0,
            Some(v) => v.as_u64().ok_or_else(|| {
                classify(anyhow::anyhow!("Invalid media offset"), Code::InvalidParams)
            })?,
        };
        let max = match p.get("maxBytes") {
            None => crate::workspace::IMAGE_CHUNK,
            Some(v) => v
                .as_u64()
                .filter(|v| *v > 0 && *v <= crate::workspace::IMAGE_CHUNK as u64)
                .ok_or_else(|| {
                    classify(anyhow::anyhow!("Invalid media chunk"), Code::InvalidParams)
                })? as usize,
        };
        let owner = crate::media::MediaOwner {
            runtime_id: runtime.into(),
            connection_id: generation.clone(),
            thread_id: thread.into(),
            turn_id: field(p, "turnId")?.into(),
            item_id: field(p, "itemId")?.into(),
        };
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        let media = self.media.clone();
        let media_id = field(p, "mediaId")?.to_owned();
        let result =
            tokio::task::spawn_blocking(move || media.read(&owner, &media_id, offset, max))
                .await
                .map_err(|_| classify(anyhow::anyhow!("Media worker unavailable"), Code::Unknown))?
                .map_err(|e| classify(e, Code::InvalidParams))?;
        if persisted.is_none(){self.check_generation(runtime, &generation).await?;}
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        Ok(result)
    }
    async fn project_native_media(
        &self,
        native: Value,
        method: &str,
        runtime: &str,
        connection: &str,
        thread: &str,
        turn: &str,
        request_cursor: Option<&str>,
    ) -> Result<Value> {
        let (home, store) = {
            let state = self.state.lock().await;
            let current = state
                .runtimes
                .get(runtime)
                .filter(|r| r.connection_id == connection && r.rpc.online())
                .ok_or(RpcFailure::Disconnected)?;
            (current.config_home.clone(), current.store.clone())
        };
        let media = self.media.clone();
        let histories = self.media_histories.clone();
        let request_cursor = request_cursor.map(str::to_owned);
        let mut extra_roots = image_roots(&self.state_dir);
        extra_roots.push(home.join("generated_images"));
        let (method, runtime, connection, thread, turn) = (
            method.to_owned(),
            runtime.to_owned(),
            connection.to_owned(),
            thread.to_owned(),
            turn.to_owned(),
        );
        let timed = matches!(method.as_str(), "thread/turns/list" | "thread/items/list").then(|| method.clone());
        let (projected, stages) = tokio::task::spawn_blocking(move || -> Result<(Value, Vec<(&'static str, Duration)>)> {
            let (mut projected, mut stages) = {
                let mut histories = histories.lock().map_err(|_| anyhow::anyhow!("Media metadata unavailable"))?;
                let projected = histories.project(
                    &media,
                    &native,
                    &method,
                    &runtime,
                    &connection,
                    &thread,
                    &turn,
                    &home,
                    &store,
                    &extra_roots,
                    request_cursor.as_deref(),
                )?;
                (projected, std::mem::take(&mut histories.stages))
            };
            let context_started = std::time::Instant::now();
            let context_thread = if thread.is_empty() { projected["thread"]["id"].as_str().unwrap_or("").to_owned() } else { thread.clone() };
            crate::history_catalog::mark_internal_context(&home, &context_thread, &mut projected);
            stages.push(("context", context_started.elapsed()));
            Ok((projected, stages))
        })
        .await
        .map_err(|_| classify(anyhow::anyhow!("Media worker unavailable"), Code::Unknown))??;
        if let Some(method) = timed {
            let mut times = self.request_times.lock().unwrap_or_else(|e| e.into_inner());
            for (name, taken) in stages {
                times.record(format!("codex:{method}.project.{name}"), taken, true);
            }
        }
        Ok(projected)
    }
    async fn edit_owner(&self, runtime: &str, thread: &str, generation: &str) -> Result<()> {
        let s = self.state.lock().await;
        let r = s
            .runtimes
            .get(runtime)
            .filter(|r| r.connection_id == generation && r.rpc.online())
            .ok_or(RpcFailure::Disconnected)?;
        let key = ThreadKey {
            computer_id: self.config.computer_id.clone(),
            config_store_id: r.store.clone(),
            native_thread_id: thread.into(),
        };
        match self.directory(&s)?.resolve_write(&key) {
            Ok(owner) if owner.runtime_id == runtime => Ok(()),
            Err(ResolveError::NoOnlineOwner) => Ok(()), // Read proof still required; revert additionally refreshes inventory.
            _ => Err(classify(
                anyhow::anyhow!("Edit ownership is ambiguous or foreign"),
                Code::Rejected,
            )),
        }
    }
    async fn edit_context(
        &self,
        runtime: &str,
    ) -> Result<(Rpc, String, crate::capabilities::Capabilities)> {
        let s = self.state.lock().await;
        let r = s
            .runtimes
            .get(runtime)
            .filter(|r| r.rpc.online())
            .ok_or_else(|| classify(anyhow::anyhow!("Runtime unavailable"), Code::NotFound))?;
        Ok((
            r.rpc.clone(),
            r.connection_id.clone(),
            r.capabilities.clone(),
        ))
    }
    async fn edit_idle(
        &self,
        device: &str,
        runtime: &str,
        thread: &str,
        generation: &str,
    ) -> Result<()> {
        self.check_generation(runtime, generation).await?;
        let s = self.state.lock().await;
        if !s.devices.devices.contains_key(device) {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        if s.pending
            .values()
            .any(|p| p.runtime == runtime && p.event["params"]["threadId"] == thread)
        {
            return Err(classify(
                anyhow::anyhow!("Thread has pending tools"),
                Code::Rejected,
            ));
        }
        Ok(())
    }
    async fn prepare_edit(&self, device: &str, p: &Value) -> Result<Value> {
        if !crate::message_edit::validate(p, false) {
            return Err(classify(
                anyhow::anyhow!("Invalid edit prepare"),
                Code::InvalidParams,
            ));
        }
        let _write = self.writes.lock().await;
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let turn = field(p, "turnId")?;
        let item = field(p, "itemId")?;
        let (rpc, generation, caps) = self.edit_context(runtime).await?;
        let mut denied = p.clone();
        denied.as_object_mut().unwrap().extend(json!({"allowed":false,"status":"unsupported","reason":"native_revert_unsupported","version":null,"editToken":null,"preparedInput":null,"text":"","originalInput":[],"capabilities":{"revert":false,"historyOnly":true}}).as_object().unwrap().clone());
        if !caps.supports(
            "thread/revert",
            &json!({"threadId":thread,"beforeTurnId":turn}),
        ) || !caps.supports(
            "thread/read",
            &json!({"threadId":thread,"includeTurns":true}),
        ) {
            return Ok(denied);
        }
        self.edit_owner(runtime, thread, &generation).await?;
        let read = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":true}),
            )
            .await?;
        self.edit_idle(device, runtime, thread, &generation).await?;
        let proof = match crate::message_edit::inspect(&read["thread"], thread, turn, item) {
            Ok(p) => p,
            Err(e) => {
                denied["reason"] = json!(e.to_string());
                return Ok(denied);
            }
        };
        // Prove retained local images through existing rooted, magic-checked image access.
        for input in proof["input"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|v| v["type"] == "localImage")
        {
            let cwd = read["thread"]["cwd"].as_str().ok_or_else(|| {
                classify(anyhow::anyhow!("Image root unavailable"), Code::Rejected)
            })?;
            let workspace = crate::workspace::Workspace::new(vec![PathBuf::from(cwd)])?
                .with_image_roots(image_roots(&self.state_dir));
            if workspace.image(field(input, "path")?, 0).is_err() {
                denied["reason"] = json!("retained_image_unavailable");
                return Ok(denied);
            }
        }
        let now = storage::now();
        let token = self.state.lock().await.edits.prepare(
            crate::message_edit::Prepared {
                device: device.into(),
                runtime: runtime.into(),
                generation,
                thread: thread.into(),
                turn: turn.into(),
                item: item.into(),
                proof: proof.clone(),
                expires: now + 900,
                reverted_version: None,
                consumed: false,
                revert_dispatched: false,
                sent_turn: None,
            },
            now,
        );
        let mut result = p.clone();
        result.as_object_mut().unwrap().extend(json!({"status":"ready","allowed":true,"reason":null,"capabilities":{"revert":true,"historyOnly":true},"version":proof["version"],"editToken":token,"preparedInput":token,"text":proof["text"],"originalInput":crate::message_edit::displayed_input(&proof["input"],&token)}).as_object().unwrap().clone());
        Ok(result)
    }
    async fn revert_edit(&self, device: &str, p: &Value) -> Result<Value> {
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let token = field(p, "editToken")?;
        let (rpc, generation, caps) = self.edit_context(runtime).await?;
        let prepared = self
            .state
            .lock()
            .await
            .edits
            .get(token, device, runtime, &generation, thread, storage::now())
            .map_err(|e| classify(e, Code::Rejected))?;
        if p["turnId"] != prepared.turn
            || p["itemId"] != prepared.item
            || p["version"] != prepared.proof["version"]
            || prepared.reverted_version.is_some()
        {
            return Err(classify(
                anyhow::anyhow!("Stale edit proof"),
                Code::Rejected,
            ));
        }
        if !caps.supports(
            "thread/revert",
            &json!({"threadId":thread,"beforeTurnId":prepared.turn}),
        ) {
            return Err(classify(
                anyhow::anyhow!("Native revert unsupported"),
                Code::Unsupported,
            ));
        }
        self.refresh_loaded()
            .await
            .map_err(|e| classify(e, Code::Rejected))?;
        self.edit_owner(runtime, thread, &generation).await?;
        let read = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":true}),
            )
            .await
            .map_err(|e| classify(e.into(), Code::Rejected))?;
        let current =
            crate::message_edit::inspect(&read["thread"], thread, &prepared.turn, &prepared.item)
                .map_err(|e| classify(e, Code::Rejected))?;
        if current["version"] != prepared.proof["version"] {
            return Err(classify(
                anyhow::anyhow!("Native history changed"),
                Code::Rejected,
            ));
        }
        self.edit_idle(device, runtime, thread, &generation).await?;
        self.state.lock().await.edits.dispatched(token);
        let result = rpc
            .call(
                "thread/revert",
                json!({"threadId":thread,"beforeTurnId":prepared.turn}),
            )
            .await?;
        if result["thread"]["id"] != thread {
            return Err(classify(
                anyhow::anyhow!("Revert identity not verified"),
                Code::Unknown,
            ));
        }
        let read = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":true}),
            )
            .await
            .map_err(|e| classify(e.into(), Code::Unknown))?;
        self.edit_idle(device, runtime, thread, &generation)
            .await
            .map_err(|e| classify(e, Code::Unknown))?;
        crate::message_edit::verify_reverted(&read["thread"], thread, &prepared.proof["prefix"])
            .map_err(|e| classify(e, Code::Unknown))?;
        let version = crate::message_edit::version(&read["thread"]);
        self.state
            .lock()
            .await
            .edits
            .reverted(token, version.clone());
        Ok(
            json!({"runtimeId":runtime,"threadId":thread,"turnId":prepared.turn,"status":"reverted","historyOnly":true,"version":version}),
        )
    }
    async fn edit_status(&self, device: &str, p: &Value) -> Result<Value> {
        if p.as_object().is_none_or(|o| {
            o.len() != 3
                || o.keys()
                    .any(|k| !["runtimeId", "threadId", "editToken"].contains(&k.as_str()))
        }) {
            return Err(classify(
                anyhow::anyhow!("Invalid edit status"),
                Code::InvalidParams,
            ));
        }
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let token = field(p, "editToken")?;
        let mut result = json!({"runtimeId":runtime,"threadId":thread,"editToken":token,"preparedInput":null,"version":null,"turnId":null,"itemId":null,"sentTurnId":null,"status":"expired","allowed":false,"reason":"edit_token_unavailable_after_expiry_restart_or_reconnect"});
        let Ok((rpc, generation, _)) = self.edit_context(runtime).await else {
            return Ok(result);
        };
        let Some(proof) = self.state.lock().await.edits.status_proof(
            token,
            device,
            runtime,
            &generation,
            thread,
            storage::now(),
        ) else {
            return Ok(result);
        };
        result["turnId"] = json!(proof.turn);
        result["itemId"] = json!(proof.item);
        result["preparedInput"] = json!(token);
        result["version"] = proof
            .reverted_version
            .as_ref()
            .map_or_else(|| proof.proof["version"].clone(), |v| json!(v));
        result["reason"] = Value::Null;
        if proof.consumed {
            result["status"] = json!(if proof.sent_turn.is_some() {
                "sent"
            } else {
                "unknown"
            });
            result["sentTurnId"] = json!(proof.sent_turn);
            return Ok(result);
        }
        if proof.reverted_version.is_some() {
            result["status"] = json!("reverted");
            result["allowed"] = json!(true);
            return Ok(result);
        }
        if !proof.revert_dispatched {
            result["status"] = json!("prepared");
            return Ok(result);
        }
        let read = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":true}),
            )
            .await;
        self.edit_idle(device, runtime, thread, &generation).await?;
        match read {
            Ok(read)
                if crate::message_edit::verify_reverted(
                    &read["thread"],
                    thread,
                    &proof.proof["prefix"],
                )
                .is_ok() =>
            {
                let version = crate::message_edit::version(&read["thread"]);
                self.state
                    .lock()
                    .await
                    .edits
                    .reverted(token, version.clone());
                result["status"] = json!("reverted");
                result["version"] = json!(version);
                result["allowed"] = json!(true);
            }
            _ => {
                result["status"] = json!("unknown");
                result["reason"] = json!("authoritative_history_not_reconciled");
            }
        }
        Ok(result)
    }
    async fn extension_inventory(&self, device: &str, runtime: &str) -> Result<Value> {
        let (rpc, generation, mut caps) = self.edit_context(runtime).await?;
        let desktop = self.state.lock().await.runtimes[runtime].source == "desktop";
        let mut unavailable = None;
        if desktop {
            match rpc.call("pocket/status", json!({})).await {
                Ok(status) if status["runtimeId"] == runtime => {
                    caps = serde_json::from_value(status["nativeCapabilities"].clone())
                        .unwrap_or_default();
                    if status["initialized"] != true || status["schemaPending"] == true {
                        unavailable = Some(("initializing", "capability_initializing"));
                    } else if status["schemaState"] != "ready" {
                        unavailable = Some(("unsupported", "native_schema_unavailable"));
                    }
                }
                Ok(_) => {
                    return Err(classify(
                        anyhow::anyhow!("Bridge identity changed"),
                        Code::Rejected,
                    ));
                }
                Err(_) => unavailable = Some(("bridge_missing", "bridge_status_unavailable")),
            }
            if unavailable.is_none() {
                match rpc.call("pocket/managementStatus", json!({})).await {
                    Ok(status) if status["protocol"] == 1 && status["initialized"] == true => {}
                    Ok(status) if status["initialized"] != true => {
                        unavailable = Some(("initializing", "bridge_initializing"))
                    }
                    _ => unavailable = Some(("update_required", "bridge_update_required")),
                }
            }
        }
        if let Some((status, reason)) = unavailable {
            self.edit_idle(device, runtime, "", &generation).await?;
            return Ok(
                json!({"runtimeId":runtime,"status":status,"reason":reason,"version":null,"data":[]}),
            );
        }
        let read = if caps.supports("config/read", &json!({"includeLayers":true})) {
            match tokio::time::timeout(Duration::from_secs(8),rpc.call("config/read",json!({"includeLayers":true}))).await {
                Ok(Ok(value))=>value,
                _=>json!({"pocketLoadStatus":"unavailable"}),
            }
        } else {
            json!({})
        };
        let slots=Arc::new(tokio::sync::Semaphore::new(3));
        let section=|method: &'static str, params: Value| {
            let supported=caps.supports(method,&params);let rpc=rpc.clone();let slots=slots.clone();
            async move {
                if !supported {return json!({"status":"unsupported"});}
                let _slot=slots.acquire().await.expect("local semaphore stays open");
                match tokio::time::timeout(Duration::from_secs(8),rpc.call(method,params)).await {
                    Ok(Ok(mut value)) if value.is_object()=>{value["pocketLoadStatus"]=json!("ready");value},
                    _=>json!({"status":"unavailable","pocketLoadStatus":"unavailable"}),
                }
            }
        };
        let (plugin_method,plugin_params)=if caps.supports("plugin/installed",&json!({})) {
            ("plugin/installed",json!({}))
        }else{("plugin/list",json!({"forceRefetch":false}))};
        let (skills,plugins,mut apps,status)=tokio::join!(
            section("skills/list",json!({})), section(plugin_method,plugin_params),
            section("app/installed",json!({"forceRefresh":false})), section("mcpServerStatus/list",json!({}))
        );
        if apps["pocketLoadStatus"]=="ready" && !apps["apps"].as_array().is_some_and(|rows|rows.iter().all(|app|
            app["id"].as_str().is_some_and(crate::message_edit::valid_id)&&app["enabled"].is_boolean()&&app["callable"].is_boolean()
                &&(app["runtimeName"].is_null()||app["runtimeName"].is_string()))) {
            apps=json!({"status":"unavailable","pocketLoadStatus":"unavailable"});
        }
        let category=|value:&Value|json!({"status":value["pocketLoadStatus"].as_str().or(value["status"].as_str()).unwrap_or("unsupported")});
        let categories=json!({"mcp":{"status":if read["pocketLoadStatus"]=="unavailable"{"unavailable"}else if caps.supports("config/read",&json!({"includeLayers":true})){"ready"}else{"unsupported"},"runtime":category(&status)},
            "skills":category(&skills),"plugins":category(&plugins),"apps":category(&apps)});
        self.edit_idle(device, runtime, "", &generation).await?;
        let mut inventory = crate::extensions::Inventory::build(
            runtime,
            &generation,
            &read,
            &skills,
            &plugins,
            &apps,
            &status,
            &caps,
        );
        // A failed category keeps its last same-generation rows visible, read-only.
        // Never retain selectors or enabled-state authority after its source failed.
        if let Some(previous)=self.state.lock().await.extensions.get(runtime).filter(|v|v.generation==generation) {
            for (category,kind) in [("mcp","mcp"),("skills","skill"),("plugins","plugin"),("apps","app")] {
                if categories[category]["status"]!="unavailable"{continue;}
                for row in previous.data.iter().filter(|row|row["kind"]==kind) {
                    let mut row=row.clone();row["capabilities"]["update"]=json!(false);
                    row["reason"]=json!("catalog_refresh_failed");row["cached"]=json!(true);
                    row["version"]=json!(inventory.version);
                    inventory.data.push(row);
                }
            }
        }
        let mut result = inventory.response(runtime);
        result["categories"]=categories;
        self.state
            .lock()
            .await
            .extensions
            .insert(runtime.into(), inventory);
        Ok(result)
    }
    async fn runtime_idle(
        &self,
        device: &str,
        runtime: &str,
        rpc: &Rpc,
        generation: &str,
    ) -> Result<()> {
        self.refresh_loaded()
            .await
            .map_err(|e| classify(e, Code::Rejected))?;
        let threads = self.state.lock().await.runtimes[runtime].loaded.clone();
        if threads.len() > 256 {
            return Err(classify(
                anyhow::anyhow!("Runtime idle cannot be proved"),
                Code::Rejected,
            ));
        }
        for thread in threads {
            let read = rpc
                .call(
                    "thread/read",
                    json!({"threadId":thread,"includeTurns":false}),
                )
                .await
                .map_err(|e| classify(e.into(), Code::Rejected))?;
            if read["thread"]["id"] != thread || read["thread"]["status"]["type"] != "idle" {
                return Err(classify(anyhow::anyhow!("Runtime busy"), Code::Rejected));
            }
        }
        self.edit_idle(device, runtime, "", generation).await?;
        if self
            .state
            .lock()
            .await
            .pending
            .values()
            .any(|p| p.runtime == runtime)
        {
            return Err(classify(
                anyhow::anyhow!("Runtime tools pending"),
                Code::Rejected,
            ));
        }
        Ok(())
    }
    async fn update_extension(&self, device: &str, p: &Value) -> Result<Value> {
        let runtime = field(p, "runtimeId")?;
        let current = self.extension_inventory(device, runtime).await?;
        if current["status"] != "ready" {
            return Err(classify(
                anyhow::anyhow!("Extension discovery is not ready"),
                Code::Unsupported,
            ));
        }
        let (rpc, generation, _) = self.edit_context(runtime).await?;
        let (method, params) = {
            let s = self.state.lock().await;
            let inventory = s.extensions.get(runtime).ok_or_else(|| {
                classify(
                    anyhow::anyhow!("Extension inventory unavailable"),
                    Code::Unsupported,
                )
            })?;
            if inventory.version != field(p, "expectedVersion")? {
                return Err(classify(
                    anyhow::anyhow!("Extension version changed"),
                    Code::Rejected,
                ));
            }
            inventory
                .update(field(p, "id")?, p["enabled"].as_bool().unwrap())
                .ok_or_else(|| {
                    classify(
                        anyhow::anyhow!("Unknown or read-only extension"),
                        Code::Unsupported,
                    )
                })?
        };
        self.runtime_idle(device, runtime, &rpc, &generation)
            .await?;
        let result = rpc.call(&method, params).await?;
        if method == "skills/config/write" && result["effectiveEnabled"] != p["enabled"] {
            return Err(classify(
                anyhow::anyhow!("Skill toggle not effective"),
                Code::Unknown,
            ));
        }
        if method == "config/value/write" {
            if result["status"] != "ok" || !result["overriddenMetadata"].is_null() {
                return Err(classify(
                    anyhow::anyhow!("Config toggle not effective"),
                    Code::Unknown,
                ));
            }
            self.runtime_idle(device, runtime, &rpc, &generation)
                .await
                .map_err(|e| classify(e, Code::Unknown))?;
            rpc.call("config/mcpServer/reload", Value::Null)
                .await
                .map_err(|e| classify(e.into(), Code::Unknown))?;
        }
        let result = self
            .extension_inventory(device, runtime)
            .await
            .map_err(|e| classify(e, Code::Unknown))?;
        let record = result["data"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|r| r["id"] == p["id"]);
        if record.is_none_or(|r| r["enabled"] != p["enabled"]) {
            return Err(classify(
                anyhow::anyhow!("Extension update not verified"),
                Code::Unknown,
            ));
        }
        Ok(result)
    }
}
fn valid_reference(value: &Value) -> bool {
    ["name", "path"].iter().all(|k| {
        value[k]
            .as_str()
            .is_some_and(|s| !s.is_empty() && s.len() <= 4096 && !s.chars().any(char::is_control))
    })
}
fn push_event(event: &Value) -> bool {
    matches!(
        event["method"].as_str(),
        Some(
            "turn/completed"
                | "error"
                | "item/commandExecution/requestApproval"
                | "item/fileChange/requestApproval"
                | "item/tool/requestUserInput"
                | crate::mcp_consent::METHOD
        )
    ) || (event["method"] == "item/completed"
        && event["params"]["item"]["type"] == "agentMessage"
        && event["params"]["item"]["delivery"] == "async")
}
fn validate_push(method: &str, p: &Value) -> Result<()> {
    let fields: &[&str] = match method {
        "push/register" => &["token", "commandId", "provider", "environment"],
        "push/unregister" => &["commandId"],
        "push/presence" => &["foreground", "threadId"],
        "push/resolve" => &["eventId"],
        _ => &[],
    };
    let invalid = p
        .as_object()
        .is_none_or(|v| v.keys().any(|k| !fields.contains(&k.as_str())))
        || (method == "push/register"
            && p["token"].as_str().is_none_or(|v| {
                v.is_empty() || v.len() > 4096 || !v.bytes().all(|b| b.is_ascii_graphic())
            }))
        || (method == "push/presence"
            && (!p["foreground"].is_boolean()
                || (!p["threadId"].is_null()
                    && p["threadId"]
                        .as_str()
                        .is_none_or(|s| s.is_empty() || s.len() > 4096))))
        || (method == "push/resolve"
            && p["eventId"]
                .as_str()
                .is_none_or(|s| uuid::Uuid::parse_str(s).is_err()));
    if invalid {
        return Err(classify(
            anyhow::anyhow!("Invalid push request"),
            Code::InvalidParams,
        ));
    }
    if method == "push/register" {
        for name in ["provider", "environment"] {
            if p.get(name).is_some_and(|value| !value.is_string()) {
                return Err(classify(anyhow::anyhow!("Invalid push request"), Code::InvalidParams));
            }
        }
        crate::push::registration_payload("00000000-0000-0000-0000-000000000001", p["token"].as_str().unwrap_or_default(), p["provider"].as_str(), p["environment"].as_str())
            .map_err(|e| classify(e, Code::InvalidParams))?;
    }
    Ok(())
}
fn question_outcome(phase: crate::questions::Phase) -> Status {
    match phase {
        crate::questions::Phase::Confirmed => Status::Accepted { native_result:json!({"status":"accepted","evidence":"native_question_result"}) },
        crate::questions::Phase::AnsweredElsewhere => Status::Rejected {reason:"Question answered on another client".into()},
        crate::questions::Phase::Cancelled => Status::Rejected {reason:"Native question cancelled without an answer".into()},
        _ => Status::Unknown,
    }
}
const ASSISTANT_STATE_OMITTED: &str = "assistantState";
fn assistant_state(value: &Value) -> bool {
    value.get("assistantId").is_some() && value.get("coordinatorThreadId").is_some()
}
/// What the ledger keeps of an accepted reply. The assistant answers every command with its
/// whole state: hundreds of kilobytes, out of date by the next message, and the ledger is
/// written in full before and after every command. The outcome stays; a repeated command is
/// answered with the state as it is then (`Broker::replayed`).
fn retained_result(value: &Value) -> Option<Value> {
    let omitted = || json!({"pocketOmitted":ASSISTANT_STATE_OMITTED});
    if assistant_state(value) {
        return Some(omitted());
    }
    if !value.get("snapshot").is_some_and(assistant_state) {
        return None;
    }
    let mut kept = value.clone();
    kept["snapshot"] = omitted();
    Some(kept)
}
fn retained(value: &Value) -> Value {
    retained_result(value).unwrap_or_else(|| value.clone())
}
fn state_omitted(value: &Value) -> bool {
    value["pocketOmitted"] == ASSISTANT_STATE_OMITTED
}
fn status_value(s: &Status) -> Value {
    match s {
        Status::Submitted => json!({"status":"submitted"}),
        Status::Unknown => json!({"status":"unknown"}),
        Status::Accepted { native_result } => json!({"status":"accepted","result":native_result}),
        Status::Rejected { .. } => json!({"status":"rejected","message":Code::Rejected.message()}),
    }
}
impl Broker {
    pub fn open(
        config: Config,
        state_dir: PathBuf,
    ) -> Result<(Arc<Self>, mpsc::Receiver<NativeEvent>)> {
        storage::private_directory(&state_dir)?;
        storage::private_directory(&state_dir.join("attachments"))?;
        let devices = if state_dir.join("devices.json").exists() {
            serde_json::from_slice(&std::fs::read(state_dir.join("devices.json"))?)?
        } else {
            DeviceStore::default()
        };
        let identity = RuntimeId {
            computer_id: config.computer_id.clone(),
            runtime_id: "broker".into(),
        };
        let policy = LedgerConfig {
            capacity: 50000,
            terminal_ttl: u64::MAX,
        };
        let ledger_text = if state_dir.join("commands.json").exists() {
            Some(std::fs::read_to_string(state_dir.join("commands.json"))?)
        } else {
            None
        };
        let persisted_now = ledger_text
            .as_deref()
            .and_then(|text| {
                serde_json::from_str::<Value>(text)
                    .ok()?
                    .get("last_now")?
                    .as_u64()
            })
            .unwrap_or(0);
        storage::observe(persisted_now);
        let now = storage::now();
        let mut ledger = if let Some(text) = ledger_text {
            CommandLedger::restore_json(&text, identity, policy, 1, now)
        } else {
            CommandLedger::new(identity, policy, 1, now)
        }
        .map_err(|e| anyhow::anyhow!("Invalid command ledger: {e:?}"))?;
        // Replies kept before they were trimmed: tens of megabytes rewritten around every command.
        ledger.rewrite_results(retained_result);
        let questions = crate::questions::Receipts::open(&state_dir)?;
        for (key, phase) in questions.terminal_receipts() {
            if matches!(ledger.status(&key),Some(Status::Unknown | Status::Submitted)) {
                let _ = ledger.finish(&key, question_outcome(phase), now);
            }
        }
        storage::atomic_write(
            &state_dir.join("commands.json"),
            ledger.snapshot_json().as_bytes(),
        )?;
        let attachment_dir = state_dir.join("attachments");
        let mut attachments: HashMap<String, Attachment> =
            if state_dir.join("attachments.json").exists() {
                serde_json::from_slice(&std::fs::read(state_dir.join("attachments.json"))?)?
            } else {
                HashMap::new()
            };
        attachments.retain(|id, attachment| {
            // Metadata is not authority to delete arbitrary paths. Only UUID
            // files created by upload in this exact directory can be retained
            // or expired; reject traversal and links without following them.
            if uuid::Uuid::parse_str(id).is_err()
                || !["png", "jpg", "webp"]
                    .iter()
                    .any(|ext| attachment.path == attachment_dir.join(format!("{id}.{ext}")))
                || !std::fs::symlink_metadata(&attachment.path)
                    .is_ok_and(|m| m.file_type().is_file())
            {
                return false;
            }
            if attachment.expires <= now {
                let _ = std::fs::remove_file(&attachment.path);
                false
            } else {
                true
            }
        });
        let (notifications, _) = broadcast::channel(NOTIFICATION_CAPACITY);
        let (native_events, rx) = mpsc::channel(512);
        let ownership_file = state_dir.join("ownership.json");
        let mut ownership: Vec<OwnershipClaim> = if ownership_file.exists() {
            serde_json::from_slice(&std::fs::read(ownership_file)?)?
        } else {
            Vec::new()
        };
        for claim in &mut ownership {
            if claim.advertisement.id.computer_id != config.computer_id {
                bail!("Ownership state belongs to another computer");
            }
            claim.advertisement.online = false;
        }
        RuntimeDirectory::new(ownership.iter().map(|claim| claim.advertisement.clone()))
            .map_err(|e| anyhow::anyhow!("Invalid ownership state: {e:?}"))?;
        let broker = Arc::new(Self {
                assistant_permission_reader: std::sync::OnceLock::new(),
                assistant_permission_handle: std::sync::OnceLock::new(),
                handoff: std::sync::OnceLock::new(),
                assistant: Mutex::new(None),
                assistant_error: Mutex::new(None),
                access: Mutex::new(session_access::AccessStore::open(&state_dir, &config.computer_id)?),
                access_drive: Mutex::new(()),
                desktop_launch: Mutex::new(None),
                cli_launch: Mutex::new(()),
                agents: agent_hosts::AgentHosts::open(&state_dir),
                collab: collab::Collab::open(&state_dir),
                teams: team::Teams::open(&state_dir),
                cli_start_retry: Default::default(),
                discovery_wake: tokio::sync::Notify::new(),
                scan_wake: tokio::sync::Notify::new(),
                discovery_watch: Default::default(),
                request_times: Default::default(),
                preview: Default::default(),
                inventory_read: Default::default(),
                searches: Default::default(),
                #[cfg(test)]
                discovery_fault: Default::default(),
                desktop_attach: Mutex::new(()),
                unseen: Default::default(),
                inventory_refresh: Mutex::new(()),
                media: Arc::new(crate::media::MediaStore::new(&state_dir)?),
                media_histories: Arc::new(std::sync::Mutex::new(MediaHistoryCache::default())),
                quota: {
                    #[cfg(test)]
                    let quota = crate::quota::Quota::new(state_dir.join("test-cc-switch.db"));
                    #[cfg(not(test))]
                    let quota = crate::quota::Quota::default();
                    quota
                },
                // Opened lazily on a blocking worker; profiles are added as they become known.
                native_usage: crate::native_usage::service::NativeUsage::new(
                    state_dir.join("usage-ledger.sqlite"),
                    [],
                ),
                push: Arc::new(crate::push::PushDelivery::open(state_dir.clone())?),
                push_delivery: Arc::new(Mutex::new(())),
                connection: Arc::new(crate::connection::Connection::default()),
                config,
                state_dir,
                state: Mutex::new(State {
                    questions,
                    edits: Default::default(),
                    extensions: Default::default(),
                    discovery_errors: BTreeSet::new(),
                    devices,
                    ledger,
                    runtimes: BTreeMap::new(),
                    pending: HashMap::new(),
                    attachments,
                    ownership: ownership
                        .into_iter()
                        .map(|a| (a.advertisement.id.runtime_id.clone(), a))
                        .collect(),
                    ownership_persist_failed: false,
                    ownership_persisted: None,
                }),
                writes: Mutex::new(()),
                lifecycle_reads: Mutex::new(()),
                notifications,
                native_events,
            });
        broker.register_assistant_permission_reader()?;
        Ok((broker, rx))
    }
    /// A reply as the ledger kept it, with the assistant's state as it is now where the
    /// original carried it. Unavailable, the place stays marked rather than invented.
    async fn replayed(&self, mut value: Value) -> Value {
        let whole = state_omitted(&value);
        if !whole && !state_omitted(&value["snapshot"]) {
            return value;
        }
        let Ok(current) = self.assistant_read(&json!({})).await else {
            return value;
        };
        if whole {
            return current;
        }
        value["snapshot"] = current;
        value
    }
    fn save_ledger(&self, state: &State) -> Result<()> {
        storage::atomic_write(
            &self.state_dir.join("commands.json"),
            state.ledger.snapshot_json().as_bytes(),
        )
    }
    fn observe_question_results(&self, state: &mut State, runtime: &str, value: &Value) {
        let Some(store)=state.runtimes.get(runtime).map(|r|r.store.clone()) else {return;};
        let before=state.questions.clone();
        let changes=state.questions.observe(&store,value);
        if changes.is_empty() {return;}
        if state.questions.save(&self.state_dir).is_err() {state.questions=before;return;}
        for (key,phase) in changes {
            if matches!(phase,crate::questions::Phase::Confirmed|crate::questions::Phase::AnsweredElsewhere|crate::questions::Phase::Cancelled) {
                let _=state.ledger.finish(&key,question_outcome(phase),storage::now());
            }
        }
        // Durable receipts replay terminal evidence on restart if this second save fails.
        let _=self.save_ledger(state);
    }
    fn save_devices(&self, state: &State) -> Result<()> {
        storage::atomic_write(
            &self.state_dir.join("devices.json"),
            &serde_json::to_vec(&state.devices)?,
        )
    }
    fn save_attachments(&self, state: &State) -> Result<()> {
        storage::atomic_write(
            &self.state_dir.join("attachments.json"),
            &serde_json::to_vec(&state.attachments)?,
        )
    }
    fn runtime_values(state: &State) -> Vec<Value> {
        state.runtimes.iter().filter(|(_,r)| !r.role.is_auxiliary()).map(|(id,r)| {
            let mut capabilities=r.capabilities.methods();
            capabilities.push("thread/settings/read".into());
            capabilities.retain(|m| !matches!(m.as_str(), "config/read" | "account/rateLimits/read" | "config/value/write" | "config/mcpServer/reload" | "skills/config/write" | "thread/revert"));
            let mut fields=r.capabilities.clone();fields.0.retain(|m,_|!matches!(m.as_str(),"config/value/write"|"config/mcpServer/reload"|"skills/config/write"|"thread/revert"));
            // What the helper adds by reading Codex's own files and settings is not said of another agent.
            if r.role.agent().is_some() {
                capabilities.extend(["thread/media/read","thread/context/read"].into_iter().map(str::to_owned));
            } else {
            capabilities.extend(["extensions/list","extensions/update","extensions/refresh","thread/edit/prepare","thread/edit/revert","thread/edit/status","thread/media/read"].into_iter().map(str::to_owned));
            capabilities.extend(["quota/sources", "quota/read"].into_iter().map(str::to_owned));
            capabilities.extend(["thread/context/read","thread/permissions/read","thread/permissions/update"].into_iter().map(str::to_owned));
            }
            if r.capabilities.supports("thread/read",&json!({"threadId":"probe","includeTurns":false})) {
                capabilities.extend(["workspace/list","workspace/read","workspace/image","references/list"].into_iter().map(str::to_owned));
            }
            let stage = if !r.rpc.online() { "disconnected" } else if r.source == "desktop" && r.desktop_initialized != Some(true) { "native_handshake" } else if r.capabilities.0.is_empty() { "native_schema" } else if !r.inventory_ready { "session_inventory" } else { "ready" };
            let mut row = json!({"id":id,"source":r.source,"role":r.role.shown(),"version":r.version,"bridgeVersion":r.bridge_version,"helperVersion":env!("CARGO_PKG_VERSION"),"bridgeUpdatePending":r.bridge_version.as_deref().is_some_and(|v|v!=env!("CARGO_PKG_VERSION")),"configStoreId":r.store,"online":r.rpc.online(),"loadedThreadIds":r.loaded,"capabilities":capabilities,"capabilityFields":fields,"fastModels":r.fast_models,"initialized":r.desktop_initialized,"schemaState":r.schema_state,"inventoryReady":r.inventory_ready,"readiness":{"stage":stage,"timedOut":stage!="ready" && r.readiness_started.elapsed() >= Duration::from_secs(15),"schemaState":r.schema_state}});
            if let Some(agent) = r.role.agent() {
                row["agent"] = json!(agent);
                row["agentName"] = json!(r.role.agent_name());
            }
            row
        }).collect()
    }
    pub async fn diagnostics(&self) -> Value {
        let homes=self.config.codex_homes.clone();
        let installation=tokio::task::spawn_blocking(move||crate::runtime_catalog::installed(&homes)).await.unwrap_or(Value::Null);
        let (desktop_control, cli_control) = {
            let state = self.state.lock().await;
            let ready = Self::runtime_values(&state);
            crate::runtime_catalog::native_controls(&ready)
        };
        let native_observation = crate::runtime_catalog::observation(desktop_control, cli_control).await;
        let upstream_versions = self.upstream_version_snapshot().await;
        let assistant_error = *self.assistant_error.lock().await;
        let s = self.state.lock().await;
        let mut value = self.connection.snapshot();
        value["upstreamVersions"] = upstream_versions;
        value["assistantRestoreError"] = json!(assistant_error);
        if let Some(handoff) = self.handoff.get() {
            value["handoffCapabilities"] = handoff.capabilities(&json!({})).unwrap_or(Value::Null);
            value["acceptingWrites"] = json!(handoff.accepting_writes());
        }
        value["protocol"] = json!(1);
        value["nativeInstallation"] = installation;
        value["nativeObservation"] = native_observation;
        value["helperRuntime"] = crate::installation::current();
        value["updatedAt"] = json!(crate::connection::now());
        value["runtimes"] = json!(
            self.public_runtime_values(&s)
                .into_iter()
                .map(|mut v| {
                    let o = v.as_object_mut().unwrap();
                    o.remove("loadedThreadIds");
                    o.remove("configStoreId");
                    o.remove("capabilityFields");
                    v
                })
                .collect::<Vec<_>>()
        );
        value["auxiliaryRuntimes"] = json!(s.runtimes.iter().filter(|(_,r)|r.role.is_auxiliary()).map(|(id,r)|json!({"id":id,"role":r.role,"online":r.rpc.online(),"version":r.version})).collect::<Vec<_>>());
        value["discovery"] = self.discovery_progress();
        value["requestTimes"] = self.request_times.lock().unwrap_or_else(|e| e.into_inner()).shown();
        value["discoveryErrors"] = json!(
            s.discovery_errors
                .iter()
                .map(|(source, code)| json!({"source":source,"code":code}))
                .collect::<Vec<_>>()
        );
        value
    }
    pub async fn devices(&self) -> Value {
        json!({"data":self.state.lock().await.devices.devices.values().map(|d|json!({"id":d.id,"name":d.name,"createdAt":d.created_at})).collect::<Vec<_>>()})
    }
    pub async fn local_pair(&self) -> Result<Value> {
        let _state = self.state.lock().await;
        self.check_write_fence()?;
        crate::local::pair_files(&self.state_dir)
    }
    pub async fn local_revoke(&self, id: &str) -> Result<Value> {
        let _delivery = self.push_delivery.lock().await;
        let _write = self.writes.lock().await;
        self.check_write_fence()?;
        let mut s = self.state.lock().await;
        let result = self.revoke_locked(&mut s, id)?;
        drop(s);
        // Paired-device authority is already durably removed. A gateway outage
        // cannot restore it; the next emit checks current broker authorization.
        let _ = self.push.unregister(id).await;
        Ok(result)
    }
    fn revoke_locked(&self, s: &mut State, id: &str) -> Result<Value> {
        let removed = s.devices.devices.remove(id);
        if let Err(e) = self.save_devices(s) {
            if let Some(d) = removed {
                s.devices.devices.insert(id.to_owned(), d);
            }
            return Err(e);
        }
        let _ = self
            .notifications
            .send(json!({"method":"devices/revoked","params":{"deviceId":id}}));
        Ok(json!({"revoked":removed.is_some(),"deviceId":id}))
    }
    fn ownership_values(&self, state: &State) -> BTreeMap<String, OwnershipClaim> {
        let mut values = state.ownership.clone();
        for claim in values.values_mut() {
            claim.advertisement.online = false;
        }
        for (id, r) in &state.runtimes {
            values.insert(
                id.clone(),
                OwnershipClaim {
                    auxiliary: r.role.is_auxiliary(),
                    native_process: r.native_process.clone(),
                    advertisement: RuntimeAdvertisement {
                        id: RuntimeId {
                            computer_id: self.config.computer_id.clone(),
                            runtime_id: id.clone(),
                        },
                        source: if r.source == "desktop" {
                            RuntimeSource::Desktop
                        } else {
                            RuntimeSource::Cli
                        },
                        config_store_id: r.store.clone(),
                        online: r.rpc.online() && r.inventory_ready,
                        loaded_native_thread_ids: r.loaded.clone(),
                    },
                },
            );
        }
        values
    }
    fn save_ownership(&self, state: &mut State) -> Result<()> {
        let values = self.ownership_values(state);
        let bytes = serde_json::to_vec(&values.values().collect::<Vec<_>>())?;
        if !state.ownership_persist_failed && state.ownership_persisted.as_deref() == Some(bytes.as_slice()) {
            state.ownership = values;
            return Ok(());
        }
        state.ownership_persist_failed = true;
        state.ownership_persisted = None;
        storage::atomic_write(&self.state_dir.join("ownership.json"), &bytes)?;
        state.ownership = values;
        state.ownership_persist_failed = false;
        state.ownership_persisted = Some(bytes);
        Ok(())
    }
    fn directory(&self, state: &State) -> Result<RuntimeDirectory> {
        if state.ownership_persist_failed {
            bail!("Native ownership persistence is unavailable");
        }
        RuntimeDirectory::new(
            self.ownership_values(state)
                .into_values()
                .filter(|claim| !claim.auxiliary)
                .map(|claim| claim.advertisement),
        )
        .map_err(|e| anyhow::anyhow!("Runtime directory invalid: {e:?}"))
    }
    fn release_terminated_owners(&self, state: &mut State) -> Result<()> {
        let terminated: BTreeSet<_> = self
            .ownership_values(state)
            .into_iter()
            .filter(|(_, claim)| {
                claim
                    .native_process
                    .as_ref()
                    .is_some_and(NativeProcess::terminated)
            })
            .map(|(id, _)| id)
            .collect();
        if terminated.is_empty() {
            return Ok(());
        }
        for key in state
            .pending
            .values()
            .filter(|p| terminated.contains(&p.runtime))
            .filter_map(|p| p.command.as_ref())
        {
            state
                .ledger
                .finish(key, Status::Unknown, storage::now())
                .map_err(|e| anyhow::anyhow!("Cannot retire terminated runtime command: {e:?}"))?;
        }
        self.save_ledger(state)?;
        state
            .pending
            .retain(|_, p| !terminated.contains(&p.runtime));
        for id in &terminated {
            state.ownership.remove(id);
            state.runtimes.remove(id);
        }
        // Never authorize using a release that could not be persisted.
        self.save_ownership(state)?;
        let _ = self.notifications.send(
            json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(state)}}),
        );
        Ok(())
    }
    pub fn subscribe(&self) -> broadcast::Receiver<Value> {
        self.notifications.subscribe()
    }
    #[cfg(test)]
    pub(crate) fn notify_for_test(&self, value: Value) {
        let _ = self.notifications.send(value);
    }
    pub async fn device_exists(&self, device: &str) -> bool {
        self.state.lock().await.devices.devices.contains_key(device)
    }
    pub async fn authenticate(&self, p: &Value) -> Result<String> {
        if p["protocol"] != 1 {
            return Err(classify(
                anyhow::anyhow!("Unsupported protocol"),
                Code::ProtocolMismatch,
            ));
        };
        let id = field(p, "deviceId")?;
        let secret = field(p, "deviceSecret")?;
        if !self.state.lock().await.devices.verify(id, secret) {
            return Err(classify(
                anyhow::anyhow!("Device authentication failed"),
                Code::Unauthorized,
            ));
        };
        Ok(id.to_owned())
    }
    pub async fn hello(&self) -> Value {
        self.hello_for(false).await
    }
    pub(crate) async fn hello_for(&self, agents: bool) -> Value {
        let s = self.state.lock().await;
        // Top-level native capabilities are the intersection of online runtimes;
        // the selected runtime's capabilityFields is authoritative for new fields.
        // Another agent's runtime answers for itself and narrows nothing of Codex.
        let runtimes = self.shown_runtime_values(&s, agents);
        let mut online = runtimes.iter().filter(|r| r["online"] == true && r.get("agent").is_none());
        let methods = |r: &Value| {
            r["capabilities"]
                .as_array()
                .unwrap()
                .iter()
                .filter_map(|m| m.as_str().map(str::to_owned))
                .collect::<BTreeSet<_>>()
        };
        let mut capabilities: BTreeSet<String> = online.next().map(methods).unwrap_or_default();
        for r in online {
            let actual = methods(r);
            capabilities.retain(|m| actual.contains(m));
        }
        capabilities.extend(
            [
                "sync",
                "transport.chunkedReplies.v1",
                "transport.zlibReplies.v1",
                crate::chunks::BINARY_CAPABILITY,
                crate::preview::CAPABILITY,
                crate::mcp_consent::CAPABILITY,
                "approvals/respond",
                "attachment/upload",
                "devices/revoke",
                "devices/list",
                "runtimes/list",
                "routes/list",
                "threads/list",
                "threads/history/read",
                history::SEARCH,
                "threads/settings/read",
                "threads/catalog/read",
                "threads/control/read",
                "assistant/artifact/read",
                "threads/takeover",
                "threads/takeover/status",
                "commands/status",
                "ping",
                "questions/list",
                "questions.v2",
                "commands.delivery.v2",
                "diagnostics",
                "workspace/list",
                "workspace/read",
                "workspace/image",
                "references/list",
                "thread/settings/read",
                "thread/context/read",
                "thread/permissions/read",
                "thread/permissions/update",
                "extensions/list",
                "extensions/update",
                "extensions/refresh",
                "thread/edit/prepare",
                "thread/edit/revert",
                "thread/edit/status",
                "thread/media/read",
                "session/preferences/read",
                "session/preferences/update",
                "runtime/ensure",
                "thread/access/read",
                "thread/access/update",
                "thread/access/cancel",
                "quota/sources",
                "quota/read",
                "usage/read",
                "usage/dashboard/read",
                "usage/requests/read",
                "usage/sources",
                crate::usage_stats::service::EXPLICIT_REFRESH_CAPABILITY,
                "usage.v1",
                "usage/v2/sources",
                "usage/v2/read",
                "usage/v2/requests/read",
                crate::native_usage::CAPABILITY,
                "upstream.versions.v1",
                "assistant.v1",
                "assistant.v2",
                "assistant.jobs.v1",
                "assistant.stream.v1",
                "assistant/read",
                "assistant/v2/read",
                "assistant/v2/send",
                "assistant/v2/conversation/create",
                "assistant/v2/conversation/list",
                "assistant/v2/conversation/interrupt",
                "assistant/project/read",
                stash_ai::CAPABILITY,
                preview_evaluate::CAPABILITY,
                preview_evaluate::OPTIONS,
                preview_evaluate::CODE,
                preview_evaluate::TASKS,
                "push/status",
                "push.apns.v1",
                "push/register",
                "push/unregister",
                "push/presence",
                "push/resolve",
            ]
            .into_iter()
            .map(str::to_owned),
        );
        // Other agents are spoken of only by an installation that has the adapter they run through.
        if cfg!(test) || Self::agent_adapter().is_some() {
            capabilities.extend([crate::agents::CAPABILITY, "agents/list", "agents/stop", "agents.history.import", "collab.v1", "team.v1", "team.v2", "team.v3", "team/models",
                "threads.search.agents"].into_iter().map(str::to_owned));
        }
        #[cfg(any(windows, target_os = "linux", target_os = "macos"))]
        capabilities.insert("runtime.ensure.cli".to_owned());
        // macOS keeps the desktop choice even when private follower IPC is gated.
        #[cfg(not(any(windows, target_os = "macos")))]
        capabilities.insert("runtime.desktop.unavailable".to_owned());
        #[cfg(target_os = "macos")]
        if !s.runtimes.iter().any(|(id,r)|id.starts_with("desktop-follower-") && r.rpc.online()
            && r.desktop_initialized==Some(true) && r.inventory_ready
            && r.native_process.as_ref().is_some_and(|p|!p.terminated())) {
            capabilities.insert("runtime.desktop.protocol_unverified".to_owned());
        }
        let routes=crate::config::routes::snapshot(&self.config,&self.state_dir);
        json!({"protocol":1,"computerId":self.config.computer_id,"computerName":self.config.computer_name,"helperVersion":env!("CARGO_PKG_VERSION"),"routes":routes["routes"],"routePolicy":routes["policy"],"capabilities":capabilities,"runtimes":runtimes})
    }
    pub async fn pair(&self, p: &Value) -> Result<Value> {
        let mut state = self.state.lock().await;
        self.check_write_fence()?;
        let path = self.state_dir.join("pairing.json");
        let pair: Value = serde_json::from_slice(&std::fs::read(&path).map_err(|e| {
            let code = if e.kind() == std::io::ErrorKind::NotFound {
                Code::Expired
            } else {
                Code::Unknown
            };
            classify(e.into(), code)
        })?)?;
        let token = field(p, "pairingToken")?;
        let expected = pair["tokenHash"].as_str().unwrap_or_default();
        use subtle::ConstantTimeEq;
        if pair["expiresAt"].as_u64().unwrap_or(0) <= storage::now() {
            return Err(classify(
                anyhow::anyhow!("Pairing invitation expired"),
                Code::Expired,
            ));
        }
        if !bool::from(auth::hash(token).as_bytes().ct_eq(expected.as_bytes())) {
            return Err(classify(
                anyhow::anyhow!("Pairing invitation invalid"),
                Code::Unauthorized,
            ));
        }
        let id = field(p, "deviceId")?.to_owned();
        let name = field(p, "deviceName")?.to_owned();
        let secret = storage::secret();
        state
            .devices
            .add_for_pairing(id.clone(), name, &secret, storage::now())?;
        // Consume first. A crash may require re-pairing but can never reuse the invitation.
        if let Err(error) =
            storage::atomic_write(&path, br#"{"tokenHash":"","expiresAt":0,"used":true}"#)
                .and_then(|_| self.save_devices(&state))
        {
            state.devices.devices.remove(&id);
            return Err(error);
        }
        Ok(
            json!({"deviceId":id,"deviceSecret":secret,"computerId":self.config.computer_id,"computerName":self.config.computer_name}),
        )
    }
    async fn add_runtime(&self, c: Connected) -> Result<()> {
        let rpc = c.rpc.clone();
        let initial_status = c.initial_status.clone();
        let runtime_id = c.runtime_id.clone();
        let connection_id = c.connection_id.clone();
        let recover_pending = c.source == "desktop" && !c.role.is_auxiliary();
        let store = storage::config_store(&c.config_home)?;
        let mut s = self.state.lock().await;
        if s.runtimes
            .get(&c.runtime_id)
            .is_some_and(|r| r.rpc.online())
        {
            return Ok(());
        }
        // Retire approvals before publishing a replacement. Its predecessor's
        // disconnect may still be queued and will be ignored by generation.
        let keys: Vec<_> = s
            .pending
            .values()
            .filter(|p| p.runtime == c.runtime_id)
            .filter_map(|p| p.command.clone())
            .collect();
        for key in keys {
            s.ledger
                .finish(&key, Status::Unknown, storage::now())
                .map_err(|e| anyhow::anyhow!("Cannot retire runtime command: {e:?}"))?;
        }
        self.save_ledger(&s)?;
        s.pending.retain(|_, p| p.runtime != c.runtime_id);
        let journal = EventJournal::new(
            RuntimeId {
                computer_id: self.config.computer_id.clone(),
                runtime_id: c.runtime_id.clone(),
            },
            JournalConfig {
                max_events: 4096,
                max_bytes: 16 * 1024 * 1024,
            },
        )
        .map_err(|e| anyhow::anyhow!("Journal: {e:?}"))?;
        let known = self.ownership_values(&s).remove(&c.runtime_id);
        if known
            .as_ref()
            .is_some_and(|a| a.advertisement.config_store_id != store)
        {
            bail!("Runtime changed configuration store");
        }
        if let (Some(previous), Some(current)) = (
            known.as_ref().and_then(|a| a.native_process.as_ref()),
            c.native_process.as_ref(),
        ) && previous != current
        {
            bail!("Runtime changed native process identity");
        }
        let native_process = c
            .native_process
            .or_else(|| known.as_ref().and_then(|a| a.native_process.clone()));
        let loaded = known
            .map(|a| a.advertisement.loaded_native_thread_ids)
            .unwrap_or_default();
        let mut settings = s
            .runtimes
            .get(&c.runtime_id)
            .filter(|r| {
                r.store == store && r.native_process.is_some() && r.native_process == native_process
            })
            .map(|r| r.settings.clone())
            .unwrap_or_default();
        let assistant_permission_floor = settings.checkpoint();
        let usage = s
            .runtimes
            .get(&c.runtime_id)
            .filter(|r| {
                r.store == store && r.native_process.is_some() && r.native_process == native_process
            })
            .map(|r| r.usage.clone().stale())
            .unwrap_or_default();
        s.runtimes.insert(
            c.runtime_id,
            Runtime {
                readiness_started: std::time::Instant::now(),
                schema_state: if c.capabilities.0.is_empty() { "initializing" } else { "ready" }.into(),
                role: c.role,
                bridge_version: c.bridge_version,
                usage,
                config_home: c.config_home,
                settings,
                assistant_permission_floor,
                fast_models: BTreeSet::new(),
                desktop_initialized: (c.source == "desktop" && !c.capabilities.0.is_empty()).then_some(true),
                capabilities: c.capabilities,
                rpc: c.rpc,
                native_process,
                connection_id: c.connection_id,
                source: c.source,
                version: c.version,
                store,
                loaded,
                inventory_ready: false,
                inventory_revision: uuid::Uuid::new_v4(),
                subscribed: BTreeSet::new(),
                begun: BTreeSet::new(),
                journal,
            },
        );
        if let Some(status) = initial_status {
            Self::apply_desktop_status(&mut s, &runtime_id, &connection_id, &status);
        }
        // A runtime that has just joined has not been asked yet.
        *self.inventory_read.lock().unwrap_or_else(|e| e.into_inner()) = None;
        let _ = self
            .notifications
            .send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&s)}}));
        drop(s);
        rpc.activate_events();
        if recover_pending {
            rpc.call("pocket/approvals/list", json!({})).await?;
        }
        Ok(())
    }
    fn restore_pending(
        &self,
        state: &mut State,
        runtime: &str,
        value: &Value,
    ) -> Result<Vec<Value>> {
        let entries = value["data"]
            .as_array()
            .context("Invalid pending approval snapshot")?;
        let mut seen = BTreeSet::new();
        for event in entries {
            if !(event["id"].is_string() || event["id"].is_number())
                || !matches!(
                    event["method"].as_str(),
                    Some(
                        "item/commandExecution/requestApproval"
                            | "item/fileChange/requestApproval"
                            | "item/tool/requestUserInput"
                            | crate::mcp_consent::METHOD
                    )
                )
                || !event["params"].is_object()
                || !seen.insert(event["id"].to_string())
            {
                bail!("Invalid pending approval snapshot entry");
            }
        }
        let mut pending: HashMap<_, _> = state
            .pending
            .iter()
            .filter(|(_, p)| p.runtime != runtime)
            .map(|(id, p)| (id.clone(), p.clone()))
            .collect();
        if pending.len() + entries.len() > 256 {
            bail!("Pending approval snapshot exceeds capacity");
        }
        let mut events = Vec::new();
        for event in entries {
            if let Some((token, existing)) = state
                .pending
                .iter()
                .find(|(_, p)| p.runtime == runtime && p.native_id == event["id"])
            {
                pending.insert(token.clone(), existing.clone());
            } else {
                let token = uuid::Uuid::new_v4().to_string();
                let mut restored = event.clone();
                restored["id"] = json!(token);
                pending.insert(
                    token,
                    Pending {
                        runtime: runtime.into(),
                        native_id: event["id"].clone(),
                        event: restored.clone(),
                        command: None,
                        response: None,
                        winner_received: false,
                    },
                );
                events.push(restored);
            }
        }
        for (token, old) in &state.pending {
            if old.runtime == runtime && !pending.contains_key(token) {
                if let Some(key) = &old.command {
                    state
                        .ledger
                        .finish(key, Status::Unknown, storage::now())
                        .map_err(|e| anyhow::anyhow!("Approval reconciliation failed: {e:?}"))?;
                }
                events
                    .push(json!({"method":"pocket/approvalResolved","params":{"requestId":token}}));
            }
        }
        state.pending = pending;
        self.save_ledger(state)?;
        Ok(events)
    }
    /// Discovery is the only thing that makes a Codex opened later reachable from a phone, and
    /// the only thing that carries a queued recovery forward. Nothing else starts it again, so
    /// neither a round that panics nor a stage that never returns may be its last: both loops
    /// are restarted when they end, every stage of the scan has a limit, and where each loop is
    /// can be read in the local status (`discovery`).
    pub async fn discover(self: Arc<Self>) {
        struct Rounds(tokio::task::JoinHandle<()>);
        impl Drop for Rounds {
            fn drop(&mut self) {
                self.0.abort();
            }
        }
        let scanning = async {
            loop {
                let mut rounds = Rounds(tokio::spawn(self.clone().scan_rounds()));
                let _ = (&mut rounds.0).await;
                self.restarted(SCAN);
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        };
        let driving = async {
            loop {
                let mut rounds = Rounds(tokio::spawn(self.clone().drive_rounds()));
                let _ = (&mut rounds.0).await;
                self.restarted(DRIVE);
                tokio::time::sleep(Duration::from_secs(1)).await;
            }
        };
        tokio::join!(scanning, driving);
    }
    fn at(&self, round: usize, stage: &'static str) {
        let mut watch = self.discovery_watch.lock().unwrap_or_else(|e| e.into_inner());
        watch[round].stage = stage;
        watch[round].since = Some(std::time::Instant::now());
    }
    fn finished(&self, round: usize) {
        let mut watch = self.discovery_watch.lock().unwrap_or_else(|e| e.into_inner());
        watch[round].stage = "waiting";
        watch[round].since = Some(std::time::Instant::now());
        watch[round].rounds += 1;
    }
    fn restarted(&self, round: usize) {
        self.discovery_watch.lock().unwrap_or_else(|e| e.into_inner())[round].restarts += 1;
    }
    pub(crate) fn discovery_progress(&self) -> Value {
        let watch = self.discovery_watch.lock().unwrap_or_else(|e| e.into_inner());
        let shown = |round: &RoundWatch| json!({"stage":round.stage,"stageSeconds":round.since.map(|at|at.elapsed().as_secs()),
            "rounds":round.rounds,"restarts":round.restarts,"stalled":round.stalled});
        json!({"scan":shown(&watch[SCAN]),"drive":shown(&watch[DRIVE])})
    }
    /// Queued work a phone is waiting for: carry it forward now, and look for the Codex it may have started.
    pub(super) fn wake_discovery(&self) {
        self.discovery_wake.notify_one();
        self.scan_wake.notify_one();
    }
    /// One stage of the scan. Reads and subscriptions only: abandoning one is what a lost
    /// connection already does, and the next round asks again.
    async fn bounded<T>(&self, stage: &'static str, seconds: u64, errors: &mut BTreeSet<(String, String)>,
        work: impl std::future::Future<Output = T>) -> Option<T> {
        self.at(SCAN, stage);
        match tokio::time::timeout(Duration::from_secs(seconds), work).await {
            Ok(value) => Some(value),
            Err(_) => {
                errors.insert(("discovery".into(), format!("{stage}_stalled")));
                self.discovery_watch.lock().unwrap_or_else(|e| e.into_inner())[SCAN].stalled += 1;
                None
            }
        }
    }
    async fn scan_rounds(self: Arc<Self>) {
        loop {
            self.at(SCAN, "runtimes");
            #[cfg(test)]
            if self.discovery_fault.swap(false, std::sync::atomic::Ordering::AcqRel) {
                panic!("discovery round fault");
            }
            let mut errors = BTreeSet::new();
            let mut descriptors = Vec::new();
            for dir in &self.config.runtime_directories {
                if let Ok(mut entries) = tokio::fs::read_dir(dir).await {
                    while let Ok(Some(e)) = entries.next_entry().await {
                        if e.path().extension().is_none_or(|e| e != "json") {
                            continue;
                        }
                        let id = e
                            .path()
                            .file_stem()
                            .map(|s| s.to_string_lossy().into_owned())
                            .unwrap_or_default();
                        if self
                            .state
                            .lock()
                            .await
                            .runtimes
                            .get(&id)
                            .is_some_and(|r| r.rpc.online())
                        {
                            continue;
                        }
                        if native::desktop_ended(&e.path()).await {
                            continue;
                        }
                        descriptors.push(e.path());
                    }
                } else {
                    errors.insert(("desktop".into(), "discovery_unavailable".into()));
                }
            }
            let mut registrations = futures_util::stream::iter(descriptors).map(|path| {let broker=&*self;async move {
                let c = native::desktop(&path,broker.native_events.clone()).await.map_err(|_|"unavailable")?;
                tokio::time::timeout(Duration::from_secs(3),broker.add_runtime(c)).await
                    .map_err(|_|"registration_pending")?.map_err(|_|"registration_failed")
            }}).buffer_unordered(16);
            while let Some(result)=registrations.next().await {
                if let Err(code)=result {errors.insert(("desktop".into(),code.into()));}
            }
            drop(registrations);
            for home in &self.config.codex_homes {
                let Ok(store) = storage::config_store(home) else {
                    errors.insert(("cli".into(), "discovery_unavailable".into()));
                    continue;
                };
                if self
                    .state
                    .lock()
                    .await
                    .runtimes
                    .values()
                    .any(|r| r.role.serves_cli_sessions() && r.store == store && r.rpc.online())
                    || crate::managed_runtime::packaged()
                {
                    continue;
                }
                self.at(SCAN, "cli");
                match tokio::time::timeout(Duration::from_secs(30), native::cli(home, self.native_events.clone())).await {
                    Ok(Ok(c)) => {
                        if !matches!(tokio::time::timeout(Duration::from_secs(10), self.add_runtime(c)).await, Ok(Ok(()))) {
                            errors.insert(("cli".into(), "registration_failed".into()));
                        }
                    }
                    _ => {
                        errors.insert(("cli".into(), "unavailable".into()));
                    }
                }
            }
            if !matches!(self.bounded("observers",5,&mut errors,self.restore_managed_observers())
                .await, Some(Ok(()))) {
                errors.insert(("assistant".into(), "observer_unavailable".into()));
            }
            if self.bounded("agents", 45, &mut errors, self.restore_agent_hosts()).await != Some(true) {
                errors.insert(("agents".into(), "observer_unavailable".into()));
            }
            self.bounded("followers", 60, &mut errors, self.restore_desktop_followers()).await;
            self.bounded("capabilities", 30, &mut errors, self.refresh_desktop_capabilities()).await;
            if !matches!(self.bounded("inventory", 120, &mut errors, self.refresh_loaded()).await, Some(Ok(()))) {
                errors.insert(("native".into(), "inventory_unavailable".into()));
            }
            self.bounded("speeds", 100, &mut errors, self.refresh_fast_capabilities()).await;
            self.at(SCAN, "publishing");
            self.state.lock().await.discovery_errors = errors;
            self.finished(SCAN);
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs(2)) => {}
                _ = self.scan_wake.notified() => {}
            }
        }
    }
    /// Handoffs and recoveries write, and keep their own durable phases: they are never cut
    /// short here. They run beside the scan so that one waiting on a runtime cannot keep a
    /// newly opened Codex from being found.
    async fn drive_rounds(self: Arc<Self>) {
        loop {
            self.at(DRIVE, "access");
            self.drive_access_operations().await;
            self.at(DRIVE, "recovery");
            self.drive_history_migrations().await;
            self.at(DRIVE, "yield");
            self.yield_unseen_threads().await;
            self.finished(DRIVE);
            tokio::select! {
                _ = tokio::time::sleep(Duration::from_secs(2)) => {}
                _ = self.discovery_wake.notified() => {}
            }
        }
    }
    // Capability discovery can finish after authenticated registration. Keep it
    // independent of conversation writes and bind every reply to its connection.
    fn apply_desktop_status(
        state: &mut State,
        runtime: &str,
        generation: &str,
        status: &Value,
    ) -> bool {
        let Some(r) = state.runtimes.get_mut(runtime).filter(|r| {
            r.source == "desktop" && r.connection_id == generation && r.rpc.online()
        }) else {
            return false;
        };
        if status["runtimeId"] != runtime
            || (r.native_process.is_some()
                && serde_json::from_value::<Option<NativeProcess>>(status["nativeProcess"].clone())
                    .ok() != Some(r.native_process.clone()))
        {
            return false;
        }
        // The desktop handshake only advances on a connection. Do not let an older
        // negative status erase a successful initial status or ready notification.
        if r.desktop_initialized == Some(true) && status["initialized"] == false {
            return false;
        }
        let previous_initialized = r.desktop_initialized;
        let previous_auxiliary = r.role.is_auxiliary();
        let previous_schema = r.schema_state.clone();
        if native::desktop_role(status).is_auxiliary() {
            r.role = crate::native::NativeRole::DesktopAuxiliary;
            r.loaded.clear();
            r.inventory_ready = false;
            r.inventory_revision = uuid::Uuid::new_v4();
        }
        if let Some(schema) = status["schemaState"].as_str().filter(|s| matches!(*s, "ready" | "initializing" | "error")) {
            r.schema_state = schema.to_owned();
        }
        if let Some(initialized) = status["initialized"].as_bool() {
            r.desktop_initialized = Some(initialized);
            if !initialized && previous_initialized != Some(false) {
                // Keep loaded claims, but no longer advertise their inventory as
                // authoritative. Skipping startup reads must not release ownership.
                r.inventory_ready = false;
                r.inventory_revision = uuid::Uuid::new_v4();
            }
        }
        let capabilities = if !r.role.is_auxiliary() && status["initialized"] == true
            && status["schemaState"] == "ready"
            && status["schemaPending"] != true
        {
            let Some(caps) = status.get("nativeCapabilities").and_then(|v| {
                serde_json::from_value::<crate::capabilities::Capabilities>(v.clone()).ok()
            }) else {
                return false;
            };
            if !caps.supports("thread/read", &json!({"threadId":"probe","includeTurns":false})) {
                return false;
            }
            caps
        } else {
            Default::default()
        };
        let changed = r.capabilities.0 != capabilities.0
            || previous_auxiliary != r.role.is_auxiliary()
            || previous_schema != r.schema_state
            || previous_initialized != r.desktop_initialized;
        r.capabilities = capabilities;
        if let Some(version) = status["nativeVersion"].as_str().filter(|v| {
            !v.is_empty() && v.len() <= 512 && !v.chars().any(char::is_control)
        }) {
            r.version = version.into();
        }
        changed
    }
    async fn refresh_desktop_capabilities(&self) {
        let pending: Vec<_> = self.state.lock().await.runtimes.iter()
            .filter(|(_, r)| r.source == "desktop" && !r.role.is_auxiliary() && r.rpc.online() && r.capabilities.0.is_empty())
            .map(|(id, r)| (id.clone(), r.connection_id.clone(), r.rpc.clone()))
            .collect();
        for (id, generation, rpc) in pending {
            // A slow/old helper must not hold discovery or the phone list for 90s.
            if let Ok(Ok(status)) = tokio::time::timeout(
                Duration::from_secs(3), rpc.call("pocket/status", json!({})),
            ).await {
                let mut state = self.state.lock().await;
                // A ready notification may have arrived while this older read
                // was in flight. Initialization only advances on a connection.
                let still_pending = state.runtimes.get(&id).is_some_and(|r| {
                    r.connection_id == generation && r.capabilities.0.is_empty()
                });
                if still_pending && Self::apply_desktop_status(&mut state, &id, &generation, &status) {
                    let _ = self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
                }
            }
        }
    }
    async fn refresh_fast_capabilities(&self) {
        let runtimes = self
            .state
            .lock()
            .await
            .runtimes
            .iter()
            .filter(|(_, r)| {
                r.rpc.online()
                    && r.capabilities.supports(
                        "thread/settings/update",
                        &json!({"threadId":"probe","serviceTier":"fast"}),
                    )
            })
            .map(|(id, r)| {
                (
                    id.clone(),
                    r.connection_id.clone(),
                    r.rpc.clone(),
                    r.capabilities.clone(),
                )
            })
            .collect::<Vec<_>>();
        for (id, generation, rpc, capabilities) in runtimes {
            let models = Self::fast_catalog(&rpc, &capabilities)
                .await
                .unwrap_or_default();
            if let Some(r) = self
                .state
                .lock()
                .await
                .runtimes
                .get_mut(&id)
                .filter(|r| r.connection_id == generation)
            {
                r.fast_models = models;
            }
        }
    }
    async fn fast_catalog(
        rpc: &Rpc,
        capabilities: &crate::capabilities::Capabilities,
    ) -> Result<BTreeSet<String>> {
        let mut cursor = Value::Null;
        let mut models = BTreeSet::new();
        let mut seen = BTreeSet::new();
        for _ in 0..20 {
            let mut params = json!({"limit":100});
            if !cursor.is_null() {
                params["cursor"] = cursor.clone();
            }
            if !capabilities.supports("model/list", &params) {
                bail!("Model catalog schema unavailable");
            }
            let result = rpc.call("model/list", params).await?;
            for model in result["data"]
                .as_array()
                .context("Invalid native model catalog")?
            {
                if model["serviceTiers"]
                    .as_array()
                    .is_some_and(|tiers| tiers.iter().any(|t| t["id"] == "fast"))
                    || model["additionalSpeedTiers"]
                        .as_array()
                        .is_some_and(|tiers| tiers.contains(&json!("fast")))
                {
                    for key in ["model", "id"] {
                        if let Some(id) = model[key]
                            .as_str()
                            .filter(|id| !id.is_empty() && id.len() <= 4096)
                        {
                            models.insert(id.to_owned());
                        }
                    }
                }
            }
            cursor = result.get("nextCursor").cloned().unwrap_or(Value::Null);
            if cursor.is_null() {
                return Ok(models);
            }
            let next = cursor
                .as_str()
                .filter(|s| !s.is_empty())
                .context("Invalid catalog cursor")?;
            if !seen.insert(next.to_owned()) {
                bail!("Repeated catalog cursor");
            }
        }
        bail!("Model catalog incomplete")
    }
    async fn verify_fast(&self, runtime: &str, thread: &str) -> Result<()> {
        let (rpc, generation, capabilities) = {
            let s = self.state.lock().await;
            let r = s
                .runtimes
                .get(runtime)
                .filter(|r| r.rpc.online())
                .ok_or_else(||classify(anyhow::anyhow!("Runtime offline"),Code::RuntimeOffline))?;
            (
                r.rpc.clone(),
                r.connection_id.clone(),
                r.capabilities.clone(),
            )
        };
        let result = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":false}),
            )
            .await?;
        if result["thread"]["id"] != thread {
            bail!("Native thread identity mismatch");
        }
        let model = field(&result["thread"], "model")?;
        let models = Self::fast_catalog(&rpc, &capabilities).await?;
        self.check_generation(runtime, &generation).await?;
        if let Some(r) = self
            .state
            .lock()
            .await
            .runtimes
            .get_mut(runtime)
            .filter(|r| r.connection_id == generation)
        {
            r.fast_models = models.clone();
        }
        if !models.contains(model) {
            return Err(classify(
                anyhow::anyhow!("Fast tier unavailable for selected model"),
                Code::Unsupported,
            ));
        }
        Ok(())
    }
    async fn refresh_loaded(&self) -> Result<()> {
        let _inventory = self.inventory_refresh.lock().await;
        self.release_terminated_owners(&mut *self.state.lock().await)?;
        let runtimes: Vec<_> = self
            .state
            .lock()
            .await
            .runtimes
            .iter()
            .filter(|(_, r)| r.rpc.online() && !r.role.is_auxiliary())
            .map(|(id, r)| (id.clone(), r.connection_id.clone(), r.rpc.clone()))
            .collect();
        // Independent runtimes must not wait behind an unresponsive old connection.
        // Publish each complete inventory, then consider subscriptions only if all
        // reads succeeded. Partial lists never release an earlier ownership claim.
        let mut reads = FuturesUnordered::new();
        for (id, connection_id, rpc) in &runtimes {
            let Some(revision) = self
                .state
                .lock()
                .await
                .runtimes
                .get(id)
                .filter(|r| {
                    r.connection_id == *connection_id
                        && !(r.source == "desktop" && r.desktop_initialized == Some(false))
                })
                .map(|r| r.inventory_revision)
            else {
                continue;
            };
            reads.push(async move {
                let result = tokio::time::timeout(Duration::from_secs(3), Self::read_loaded_inventory(rpc)).await
                    .context("Native inventory timed out").and_then(|v|v);
                (id, connection_id, revision, result)
            });
        }
        let mut failure = None;
        while let Some((id, connection_id, revision, result)) = reads.next().await {
            let mut state = self.state.lock().await;
            let loaded = match result {
                Ok(v)=>v,
                // An agent's adapter that does not answer holds back that agent's own conversations, not Codex's.
                Err(_) if self.agents.runtime(id)=>{
                    if let Some(runtime)=state.runtimes.get_mut(id).filter(|r|r.connection_id==*connection_id&&r.inventory_ready) {
                        runtime.inventory_ready=false;
                        self.save_ownership(&mut state)?;
                        let _ = self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
                    }
                    continue
                }
                Err(e)=>{failure=Some(e);continue}
            };
            if let Some(runtime) = state.runtimes.get_mut(id).filter(|r| r.connection_id == *connection_id) {
                if runtime.inventory_revision != revision {
                    failure=Some(anyhow::anyhow!("Native ownership changed while inventory was being read"));
                    continue;
                }
                let changed = !runtime.inventory_ready || runtime.loaded != loaded;
                runtime.subscribed.retain(|thread| loaded.contains(thread));
                runtime.begun.retain(|thread| loaded.contains(thread));
                runtime.loaded = loaded;
                runtime.inventory_ready = true;
                runtime.inventory_revision = uuid::Uuid::new_v4();
                self.save_ownership(&mut state)?;
                if changed {
                    let _ = self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
                }
            }
        }
        drop(reads);
        if let Some(error)=failure {return Err(error)}
        *self.inventory_read.lock().unwrap_or_else(|e| e.into_inner()) = Some(std::time::Instant::now());
        self.subscribe_loaded(&runtimes).await
    }
    async fn read_loaded_inventory(rpc: &Rpc) -> Result<BTreeSet<String>> {
            let mut loaded = BTreeSet::new();
            let mut cursor = Value::Null;
            let mut complete = false;
            for _ in 0..100 {
                let mut params = json!({"limit":100});
                if !cursor.is_null() {
                    params["cursor"] = cursor.clone();
                }
                let result = rpc.call("thread/loaded/list", params).await?;
                for thread in result["data"]
                    .as_array()
                    .context("Invalid native loaded-thread inventory")?
                {
                    let thread = thread
                        .as_str()
                        .filter(|s| !s.is_empty() && s.len() <= 4096)
                        .context("Invalid native loaded-thread ID")?;
                    loaded.insert(thread.to_owned());
                }
                cursor = result.get("nextCursor").cloned().unwrap_or(Value::Null);
                if cursor.is_null() {
                    complete = true;
                    break;
                }
                if cursor.as_str().is_none_or(str::is_empty) {
                    bail!("Invalid native inventory cursor");
                }
            }
            if !complete {
                bail!("Native loaded-thread inventory is incomplete");
            }
            Ok(loaded)
    }
    async fn subscribe_loaded(&self, runtimes: &[(String,String,Rpc)]) -> Result<()> {
        for (id, connection_id, rpc) in runtimes {
            let wanted = self.access.lock().await;
            let subscribe = {
                let state = self.state.lock().await;
                let directory = self.directory(&state)?;
                state
                    .runtimes
                    .get(id)
                    .filter(|r| {
                        // An adapter has one client, the Host: what it has loaded is already heard.
                        r.connection_id == *connection_id && r.source == "cli" && r.role.agent().is_none() && r.inventory_ready
                    })
                    .map(|r| {
                        r.loaded
                            .difference(&r.subscribed)
                            .filter(|thread| !r.begun.contains(*thread))
                            .filter(|thread| wanted.wants_subscription(&id, thread))
                            .filter(|thread| {
                                directory
                                    .resolve_write(&ThreadKey {
                                        computer_id: self.config.computer_id.clone(),
                                        config_store_id: r.store.clone(),
                                        native_thread_id: (*thread).clone(),
                                    })
                                    .is_ok_and(|owner| owner.runtime_id == *id)
                            })
                            .cloned()
                            .collect::<Vec<_>>()
                    })
                    .unwrap_or_default()
            };
            drop(wanted);
            for thread in subscribe {
                let params=json!({"threadId":thread,"excludeTurns":true});
                let observed=self.state.lock().await.runtimes.get_mut(id)
                    .filter(|r|r.connection_id==*connection_id)
                    .and_then(|r|r.settings.prepare("thread/resume",&params));
                if let Ok(result)=rpc.call("thread/resume",params).await
                    && result["thread"]["id"]==thread
                    && let Some(runtime) = self
                        .state
                        .lock()
                        .await
                        .runtimes
                        .get_mut(id)
                        .filter(|r| r.connection_id == *connection_id)
                {
                    if let Some(event)=observed.and_then(|o|runtime.settings.accepted(o,&result)) {
                        self.publish_settings(&id,runtime,event);
                    }
                    runtime.subscribed.insert(thread);
                }
            }
        }
        Ok(())
    }
    pub async fn receive_events(self: Arc<Self>, mut rx: mpsc::Receiver<NativeEvent>) {
        let mut contexts = crate::history_catalog::LiveContexts::default();
        while let Some(event) = rx.recv().await {
            let event = match event {
                NativeEvent::Message {
                    runtime_id,
                    connection_id,
                    value,
                } => {
                    if self
                        .state
                        .lock()
                        .await
                        .runtimes
                        .get(&runtime_id)
                        .is_none_or(|r| r.connection_id != connection_id)
                    {
                        continue;
                    }
                    let mut projected = if crate::media::live_pictures(&value) {
                        // The pictures of a message just sent, or one Codex has just looked at, are read from disk: off the event loop,
                        // under the roots this conversation's pages are read with.
                        let thread = value["params"]["threadId"].as_str().unwrap_or("").to_owned();
                        let known = self.media_histories.lock().ok().and_then(|cache| {
                            cache.metadata.get(&(runtime_id.clone(), connection_id.clone(), thread))
                                .map(|entry| entry.image_roots.clone())
                        });
                        let roots = known.filter(|roots| !roots.is_empty()).unwrap_or_else(|| {
                            image_roots(&self.state_dir).into_iter()
                                .filter_map(|root| crate::workspace::native_image_root(&root).ok()).collect()
                        });
                        let (media, runtime, connection) = (self.media.clone(), runtime_id.clone(), connection_id.clone());
                        tokio::task::spawn_blocking(move || media.project_live(&value, &runtime, &connection, roots))
                            .await.expect("live picture worker panicked")
                    } else {
                        self.media.project(&value, &runtime_id, &connection_id, "")
                    };
                    if contexts.project(&runtime_id, &connection_id, &mut projected) {
                        let home = self.state.lock().await.runtimes.get(&runtime_id)
                            .filter(|r| r.connection_id == connection_id).map(|r| r.config_home.clone());
                        if let Some(home) = home {
                            let thread = projected["params"]["threadId"].as_str().unwrap_or("").to_owned();
                            projected = tokio::task::spawn_blocking(move || {
                                crate::history_catalog::mark_internal_context(&home, &thread, &mut projected);
                                projected
                            }).await.expect("context projection worker panicked");
                        }
                    }
                    NativeEvent::Message {
                        runtime_id,
                        connection_id,
                        value: projected,
                    }
                }
                other => other,
            };
            let visibility = self.coordinator_visibility();
            let mut state = self.state.lock().await;
            match event {
                NativeEvent::PendingSnapshot {
                    runtime_id,
                    connection_id,
                    value,
                    reply,
                } => {
                    if state
                        .runtimes
                        .get(&runtime_id)
                        .is_none_or(|r| r.connection_id != connection_id || r.source != "desktop")
                    {
                        let _ = reply.send(Err(RpcFailure::Disconnected));
                        continue;
                    }
                    match self.restore_pending(&mut state, &runtime_id, &value) {
                        Ok(events) => {
                            for event in events {
                                if let Some(r) = state.runtimes.get_mut(&runtime_id) {
                                    let record = JournalEvent {
                                        native_thread_id: event["params"]["threadId"]
                                            .as_str()
                                            .map(str::to_owned),
                                        native_turn_id: None,
                                        native_item_id: None,
                                        payload: event.clone(),
                                    };
                                    if r.journal.append(record).is_ok()
                                        && visibility.as_ref().is_ok_and(|v| !v.event(&r.store, &event)) {
                                        let _=self.notifications.send(json!({"method":"codex/event","params":{"runtimeId":runtime_id,"cursor":cursor_value(&r.journal.cursor()),"event":event}}));
                                    }
                                }
                            }
                            let _ = reply.send(Ok(json!({})));
                        }
                        Err(_) => {
                            let _=reply.send(Err(RpcFailure::Native(json!({"message":"Pending approval snapshot could not be restored"}))));
                        }
                    }
                }
                NativeEvent::Snapshot {
                    runtime_id,
                    connection_id,
                    mut value,
                    reply,
                } => {
                    if state
                        .runtimes
                        .get(&runtime_id)
                        .is_none_or(|r| r.connection_id != connection_id)
                    {
                        let _ = reply.send(Err(RpcFailure::Disconnected));
                        continue;
                    }
                    if let Some(r) = state.runtimes.get(&runtime_id) {
                        value["pocketCursor"] = cursor_value(&r.journal.cursor());
                    }
                    self.observe_question_results(&mut state,&runtime_id,&value);
                    trim_history_outputs(&mut value);
                    let _ = reply.send(Ok(value));
                }
                NativeEvent::Disconnected {
                    runtime_id,
                    connection_id,
                } => {
                    if state
                        .runtimes
                        .get(&runtime_id)
                        .is_none_or(|r| r.connection_id != connection_id)
                    {
                        continue;
                    }
                    let keys: Vec<_> = state
                        .pending
                        .values()
                        .filter(|p| p.runtime == runtime_id)
                        .filter_map(|p| p.command.clone())
                        .collect();
                    for key in keys {
                        let _ = state.ledger.finish(&key, Status::Unknown, storage::now());
                    }
                    let _ = self.save_ledger(&state);
                    state.pending.retain(|_, p| p.runtime != runtime_id);
                    if let Some(r) = state.runtimes.get_mut(&runtime_id) {
                        r.inventory_ready = false;
                    }
                    let _ = self.save_ownership(&mut state);
                    let _=self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
                }
                NativeEvent::Message {
                    runtime_id,
                    connection_id,
                    mut value,
                } => {
                    if state
                        .runtimes
                        .get(&runtime_id)
                        .is_none_or(|r| r.connection_id != connection_id)
                    {
                        continue;
                    }
                    let method = value["method"].as_str().unwrap_or_default().to_owned();
                    if method == "pocket/runtimeStatus" {
                        if Self::apply_desktop_status(&mut state, &runtime_id, &connection_id, &value["params"]) {
                            let _ = self.notifications.send(json!({"method":"runtimes/changed","params":{"data":self.public_runtime_values(&state)}}));
                        }
                        continue;
                    }
                    if state.runtimes.get(&runtime_id).is_some_and(|r| r.role.is_auxiliary()) {
                        continue;
                    }
                    if let Some(link) = state.runtimes.get(&runtime_id).and_then(|r| self.collab.observe(&r.store, &value)) {
                        let _ = self.notifications.send(json!({"method":"collab/changed","params":{"link":link}}));
                    }
                    if let Some(observed) = state.runtimes.get(&runtime_id).and_then(|r| self.teams.observe(&r.store, &value)) {
                        let _ = self.notifications.send(json!({"method":"team/changed","params":{"room":observed.room}}));
                        // Whom an answer addressed is started off the event loop: it may take an agent's start.
                        tokio::spawn(self.clone().team_follow(observed));
                    }
                    // Resolutions may contain only a native request ID. Bind
                    // them before removing Pending so replay retains identity.
                    let event_thread = broker_assistant::CoordinatorVisibility::event_thread(&value)
                        .or_else(|| state.pending.values().find(|p| p.runtime == runtime_id
                            && p.native_id == value["params"]["requestId"])
                            .and_then(|p| broker_assistant::CoordinatorVisibility::event_thread(&p.event)))
                        .map(str::to_owned);
                    let public_event = visibility.as_ref().is_ok_and(|v| state.runtimes.get(&runtime_id)
                        .is_some_and(|r| !v.internal(&r.store, event_thread.as_deref())));
                    if method == "account/updated" {
                        drop(state);
                        if let Some(result) =
                            self.quota.account_changed(&runtime_id, &connection_id)
                        {
                            let _ = self
                                .notifications
                                .send(json!({"method":"quota/updated","params":result}));
                        }
                        continue;
                    }
                    if method == "account/rateLimits/updated" {
                        drop(state);
                        if let Some(result) =
                            self.quota
                                .update(&runtime_id, &connection_id, &value["params"])
                        {
                            let _ = self
                                .notifications
                                .send(json!({"method":"quota/updated","params":result}));
                        }
                        continue;
                    }
                    if push_event(&value)
                        && public_event
                        && !state.runtimes.get(&runtime_id).is_some_and(|r|r.role.assistant_private())
                        && self.push.configured()
                        && let Some(thread) = value["params"]["threadId"].as_str()
                    {
                        let runtime = runtime_id.clone();
                        let thread = thread.to_owned();
                        let broker = self.clone();
                        let agent = self.agents.runtime(&runtime_id);
                        // Bound concurrent delivery by dropping a redundant wake-up
                        // while another push is in flight. Sync remains authoritative.
                        if let Ok(guard) = self.push_delivery.clone().try_lock_owned() {
                            tokio::spawn(async move {
                                let _guard = guard;
                                let devices = broker
                                    .state
                                    .lock()
                                    .await
                                    .devices
                                    .devices
                                    .keys()
                                    .filter(|device| !agent || broker.agents.wakes(device))
                                    .cloned()
                                    .collect::<Vec<_>>();
                                let _ = broker.push.emit(&runtime, &thread, &devices).await;
                            });
                        }
                    }
                    self.observe_question_results(&mut state,&runtime_id,&value);
                    if matches!(
                        method.as_str(),
                        "serverRequest/resolved"
                            | "pocket/approvalSubmitted"
                            | "pocket/approvalResolved"
                    ) {
                        let matches: Vec<_> = state
                            .pending
                            .iter()
                            .filter(|(_, p)| {
                                p.runtime == runtime_id
                                    && p.native_id == value["params"]["requestId"]
                            })
                            .map(|(id, _)| id.clone())
                            .collect();
                        for id in matches {
                            if let Some(mut p) = state.pending.remove(&id) {
                                if let Some(key) = &p.command {
                                    let exact_winner = state
                                        .runtimes
                                        .get(&runtime_id)
                                        .is_some_and(|r| r.source == "desktop")
                                        && value["params"]["winner"] == "thisConnection"
                                        && value["params"]["threadId"]
                                            == p.event["params"]["threadId"]
                                        && p.response.as_ref().is_some_and(|response| {
                                            response == &value["params"]["response"]
                                        });
                                    let native_resolved = method == "pocket/approvalResolved"
                                        && value["params"]["nativeResolved"] == true;
                                    let submitted = exact_winner
                                        && !native_resolved
                                        && matches!(
                                            method.as_str(),
                                            "pocket/approvalSubmitted" | "pocket/approvalResolved"
                                        );
                                    let ui_only = method == "pocket/approvalResolved"
                                        && !native_resolved
                                        && value["params"].get("winner").is_none();
                                    if submitted || (p.winner_received && ui_only) {
                                        p.winner_received |= submitted;
                                        state.pending.insert(id.clone(), p);
                                    } else {
                                        // Native also resolves requests when a turn
                                        // transition cancels them without applying
                                        // this response. Current protocols provide
                                        // no explicit application acknowledgment.
                                        let _ = state.ledger.finish(
                                            key,
                                            Status::Unknown,
                                            storage::now(),
                                        );
                                        state.questions.unresolved(key);
                                        let _ = state.questions.save(&self.state_dir);
                                        let _ = self.save_ledger(&state);
                                    }
                                }
                                value["params"]["requestId"] = json!(id);
                            }
                        }
                        if let Some(params) = value["params"].as_object_mut() {
                            params.remove("winner");
                            params.remove("response");
                            params.remove("nativeResolved");
                        }
                        if method == "pocket/approvalSubmitted" {
                            value["method"] = json!("pocket/approvalResolved");
                        }
                    }
                    if value.get("id").is_some()
                        && !state.runtimes.get(&runtime_id).is_some_and(|r|r.role.assistant_private())
                        && matches!(
                            method.as_str(),
                            "item/commandExecution/requestApproval"
                                | "item/fileChange/requestApproval"
                                | "item/tool/requestUserInput"
                                | crate::mcp_consent::METHOD
                        )
                    {
                        let token = uuid::Uuid::new_v4().to_string();
                        let native_id = value["id"].clone();
                        value["id"] = json!(token);
                        if state.pending.len() < 256 {
                            state.pending.insert(
                                token,
                                Pending {
                                    runtime: runtime_id.clone(),
                                    native_id,
                                    event: value.clone(),
                                    command: None,
                                    response: None,
                                    winner_received: false,
                                },
                            );
                        } else {
                            continue;
                        }
                    }
                    if let Some(r) = state.runtimes.get_mut(&runtime_id) {
                        r.usage.event(&value);
                        if r.role.agent().is_none() {
                            self.native_usage.live(&r.store, &r.config_home, &value);
                        }
                        if method == "thread/settings/updated" {
                            let Some(thread) = value["params"]["threadId"]
                                .as_str()
                                .filter(|t| crate::settings::valid_thread(t))
                            else {
                                continue;
                            };
                            let settings =
                                crate::settings::canonical(&value["params"]["threadSettings"]);
                            if settings.as_object().is_none_or(|s| s.is_empty()) {
                                continue;
                            }
                            r.settings.event(&value);
                            value = crate::settings::notification(thread, settings);
                        } else {
                            r.settings.event(&value);
                        }
                        if method == "thread/started"
                            && let Some(id) = value["params"]["thread"]["id"].as_str()
                        {
                            // thread/start's reply may already have registered
                            // this owner. Its later notification must not fence
                            // an inventory read for the new thread's name.
                            if r.loaded.insert(id.to_owned()) {
                                r.inventory_revision = uuid::Uuid::new_v4();
                            }
                        }
                        if matches!(method.as_str(), "thread/closed" | "thread/unloaded")
                            && let Some(id) = value["params"]["threadId"].as_str()
                        {
                            r.loaded.remove(id);
                            r.inventory_revision = uuid::Uuid::new_v4();
                        }
                        let event = JournalEvent {
                            native_thread_id: event_thread,
                            native_turn_id: value["params"]["turnId"].as_str().map(str::to_owned),
                            native_item_id: value["params"]["itemId"].as_str().map(str::to_owned),
                            payload: value.clone(),
                        };
                        if r.journal.append(event).is_ok() && public_event {
                            let _=self.notifications.send(json!({"method":"codex/event","params":{"runtimeId":runtime_id,"cursor":cursor_value(&r.journal.cursor()),"event":value}}));
                        }
                    }
                    if matches!(
                        method.as_str(),
                        "thread/started" | "thread/closed" | "thread/unloaded"
                    ) {
                        let _ = self.save_ownership(&mut state);
                    }
                }
            }
        }
    }
    /// Pocket's own listeners: the local control port, the gateway, and wherever the LAN route is bound.
    fn preview_reserved(&self) -> Vec<u16> {
        let mut ports = vec![43821, 17892];
        if let Ok(bytes) = std::fs::read(self.state_dir.join("control.json"))
            && let Ok(control) = serde_json::from_slice::<Value>(bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes))
            && let Some(port) = control["port"].as_u64()
        {
            ports.push(port as u16);
        }
        let snapshot = crate::config::routes::snapshot(&self.config, &self.state_dir);
        for route in snapshot["routes"].as_array().into_iter().flatten() {
            if let Some(port) = route["url"].as_str().and_then(|url| url::Url::parse(url).ok())
                .filter(|url| matches!(url.scheme(), "tls" | "http")).and_then(|url| url.port())
            {
                ports.push(port);
            }
        }
        ports
    }
    pub async fn request(&self, device: &str, method: &str, p: Value) -> Result<Value> {
        self.request_as(device, method, p, false).await
    }
    /// `agents`: this connection declared `agents.v1`, so it is told of other agents' runtimes.
    pub async fn request_as(&self, device: &str, method: &str, p: Value, agents: bool) -> Result<Value> {
        let started = std::time::Instant::now();
        let name = match p["method"].as_str().filter(|_| method == "codex/request") {
            Some(native) => format!("codex:{native}"),
            None => method.to_owned(),
        };
        let result = self.answer(device, method, p, agents).await;
        self.request_times.lock().unwrap_or_else(|e| e.into_inner()).record(name, started.elapsed(), result.is_ok());
        result
    }
    async fn answer(&self, device: &str, method: &str, p: Value, agents: bool) -> Result<Value> {
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        self.agent_gate(method, &p, agents)?;
        if !method.starts_with("assistant/") && let Some(runtime) = p["runtimeId"].as_str() {
            let thread = if method == "codex/request" { p["params"]["threadId"].as_str() } else { p["threadId"].as_str() };
            self.reject_coordinator_access(runtime, thread).await?;
        }
        match method {
            "threads/settings/read" => return self.saved_session_settings(device, &p).await,
            "threads/catalog/read" => return self.session_catalog(device, &p).await,
            "threads/control/read" => {
                let mut found = self.desktop_control(&p).await?;
                if !agents && let Some(rows) = found["runtimes"].as_array_mut() {
                    rows.retain(|row| row.get("agent").is_none());
                }
                return Ok(found);
            }
            "agents/list" => return self.agents_list(&p).await,
            "agents/stop" => return self.agents_stop(&p).await,
            "agents/history/list" => return self.agents_history_list(&p).await,
            "agents/history/import" => return self.agents_history_import(&p).await,
            "collab/list" => return self.collab_list(&p),
            "collab/start" => return self.collab_start(device, &p).await,
            "team/list" => return self.team_list(&p),
            "team/models" => return self.team_models(Some(device), &p).await,
            "team/save" => return self.team_save(device, &p).await,
            "team/send" => return self.team_send(device, &p).await,
            "team/stop" => return self.team_stop(device, &p).await,
            "team/retry" => return self.team_retry(device, &p).await,
            "team/unqueue" => return self.team_unqueue(&p),
            "team/reset" => return self.team_reset(device, &p).await,
            "team/held" => return self.team_held(Some(device), &p).await,
            "team/proposal" => return self.team_proposal(Some(device), &p).await,
            "team/template/save" => return self.team_template_save(&p),
            "team/template/delete" => return self.team_template_delete(&p),
            "usage/read" | "usage/sources" | "usage/dashboard/read" | "usage/requests/read" => return self.usage_request(device, method, &p).await,
            "usage/v2/sources" | "usage/v2/read" | "usage/v2/requests/read" => return self.usage_v2_request(device, method, &p).await,
            "assistant/read" | "assistant/v2/read" => return self.assistant_read(&p).await,
            "assistant/v2/conversation/list" => {
                anyhow::ensure!(p.as_object().is_some_and(|o|o.is_empty()),"Invalid conversation list");
                let value=self.assistant_read(&p).await?;
                return Ok(json!({"data":value["conversations"],"conversationId":value["conversationId"]}));
            }
            "assistant/project/read" => return self.assistant_project_read(device, &p).await,
            stash_ai::CAPABILITY => return self.stash_ai(device, &p).await,
            preview_evaluate::METHOD => return self.preview_evaluate(device, &p).await,
            preview_evaluate::SUMMARY => return self.task_summary(device, &p).await,
            preview if preview.starts_with("preview/") => return self.preview.request(device, preview, &p, &self.preview_reserved()).await,
            "routes/list" => return Ok(crate::config::routes::snapshot(&self.config,&self.state_dir)),
            "session/preferences/read" => {
                session_access::validate(method, &p)?;
                return Ok(self.access_preferences().await);
            }
            "thread/access/read" => {
                session_access::validate(method, &p)?;
                return self.access_snapshot(&p).await;
            }
            "thread/context/read" => return self.read_context(device, &p).await,
            "thread/permissions/read" => {
                return self
                    .permission_data(device, &p)
                    .await
                    .map(|(value, _)| value);
            }
            "thread/settings/read" => return self.read_settings(device, &p).await,
            "thread/edit/prepare" => return self.prepare_edit(device, &p).await,
            "thread/edit/status" => return self.edit_status(device, &p).await,
            "thread/media/read" => return self.read_media(device, &p).await,
            "extensions/list" | "extensions/refresh" => {
                if !crate::extensions::validate(&p, false) {
                    return Err(classify(
                        anyhow::anyhow!("Invalid extensions read"),
                        Code::InvalidParams,
                    ));
                }
                return self
                    .extension_inventory(device, field(&p, "runtimeId")?)
                    .await;
            }
            "quota/sources" | "quota/read" => {
                crate::quota::validate(method, &p).map_err(|_| {
                    classify(
                        anyhow::anyhow!("Invalid quota request"),
                        Code::InvalidParams,
                    )
                })?;
                let runtime = field(&p, "runtimeId")?;
                // Clone native identity under the event lock; release it before all I/O.
                let (rpc, capabilities, generation) = {
                    let state = self.state.lock().await;
                    let r = state.runtimes.get(runtime).ok_or_else(|| {
                        classify(anyhow::anyhow!("Runtime unavailable"), Code::NotFound)
                    })?;
                    (
                        r.rpc.clone(),
                        r.capabilities.clone(),
                        r.connection_id.clone(),
                    )
                };
                let sources = self
                    .quota
                    .sources(runtime, &generation, rpc, capabilities)
                    .await;
                let result = if method == "quota/sources" {
                    Ok(sources)
                } else {
                    self.quota
                        .read(
                            runtime,
                            &generation,
                            field(&p, "sourceId")?,
                            p["refresh"].as_bool().unwrap_or(false),
                        )
                        .await
                        .map_err(|_| {
                            classify(anyhow::anyhow!("Unknown quota source"), Code::InvalidParams)
                        })
                };
                if !self.device_exists(device).await {
                    return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
                }
                if self
                    .state
                    .lock()
                    .await
                    .runtimes
                    .get(runtime)
                    .is_none_or(|r| r.connection_id != generation)
                {
                    return Err(classify(
                        anyhow::anyhow!("Runtime changed during quota request"),
                        Code::NotFound,
                    ));
                }
                return result;
            }
            "push/status" => {
                validate_push(method, &p)?;
                return Ok(json!({"configured":self.push.configured()}));
            }
            "push/presence" => {
                validate_push(method, &p)?;
                return Ok(self
                    .push
                    .presence(
                        device,
                        p["threadId"].as_str().map(str::to_owned),
                        p["foreground"].as_bool().unwrap(),
                    )
                    .await);
            }
            "push/resolve" => {
                validate_push(method, &p)?;
                return self.push.resolve(device, field(&p, "eventId")?).await;
            }
            "ping" => {
                return Ok(
                    json!({"ok":true,"serverTime":crate::connection::now(),"connection":self.connection.snapshot()}),
                );
            }
            "diagnostics" => {
                let mut found = self.diagnostics().await;
                if !agents && let Some(rows) = found["runtimes"].as_array_mut() {
                    rows.retain(|row| row.get("agent").is_none());
                }
                return Ok(found);
            }
            "workspace/list" | "workspace/read" | "workspace/image" | "references/list" => {
                return self.workspace_request(device, method, &p).await;
            }
            "runtimes/list" => {
                self.refresh_desktop_capabilities().await;
                return Ok(json!({"data":self.shown_runtime_values(&*self.state.lock().await, agents)}));
            }
            "devices/list" => {
                return Ok(self.devices().await);
            }
            "questions/list" => {
                if p.as_object().is_none_or(|o|o.keys().any(|k|k!="threadId")) {bail!("Invalid question selector")}
                return Ok(json!({"data":self.ordinary_questions(&*self.state.lock().await,device,p["threadId"].as_str())?}));
            }
            "commands/status" => {
                let key = CommandKey {
                    caller_id: device.into(),
                    command_id: field(&p, "commandId")?.into(),
                };
                self.reconcile_assistant_command(&key).await?;
                let (mut value,delivery)={
                    let state=self.state.lock().await;
                    (state.ledger.status(&key).map(status_value)
                        .ok_or_else(|| classify(anyhow::anyhow!("Command not found"), Code::NotFound))?,
                    state.questions.status(&key))
                };
                if value.get("result").is_some() {
                    value["result"]=self.replayed(value["result"].take()).await;
                }
                if let Some(delivery)=delivery {value["delivery"]=delivery;}
                return Ok(value);
            }
            "sync" => return self.sync_as(&p, agents).await,
            "threads/list" => return self.threads_from(&p, true, agents).await,
            "threads/history/read" => return self.persisted_history(device,&p).await,
            "threads/search" => return self.threads_search(device,&p,agents).await,
            "threads/takeover/status" => return self.migration_status(&p).await,
            "assistant/artifact/read" => return self.assistant_artifact_read(&p).await,
            _ => {}
        }
        let mutation = match method {
            "threads/takeover"=>{field(&p,"configStoreId")?;field(&p,"threadId")?;true},
            method if method.starts_with("assistant/") => {Self::validate_assistant(method,&p)?;true},
            "session/preferences/update" | "runtime/ensure" | "thread/access/update" | "thread/access/cancel" => {
                session_access::validate(method, &p)?;
                true
            }
            "thread/edit/revert" => {
                if !crate::message_edit::validate(&p, true) {
                    return Err(classify(
                        anyhow::anyhow!("Invalid edit revert"),
                        Code::InvalidParams,
                    ));
                }
                true
            }
            "extensions/update" => {
                if !crate::extensions::validate(&p, true) {
                    return Err(classify(
                        anyhow::anyhow!("Invalid extension update"),
                        Code::InvalidParams,
                    ));
                }
                true
            }
            "thread/permissions/update" => {
                if !crate::permissions::validate(&p, true) {
                    return Err(classify(
                        anyhow::anyhow!("Invalid permission update"),
                        Code::InvalidParams,
                    ));
                }
                true
            }
            "codex/request" => access::validate(field(&p, "method")?, &p["params"])
                .map_err(access::AccessError::into_request_error)?,
            "push/register" | "push/unregister" => {
                validate_push(method, &p)?;
                true
            }
            "approvals/respond" | "attachment/upload" | "devices/revoke" => true,
            _ => {
                return Err(classify(
                    anyhow::anyhow!("Unsupported operation"),
                    Code::Unsupported,
                ));
            }
        };
        if !mutation {
            return self.native_request(device, &p).await;
        }
        let _delivery = if matches!(
            method,
            "devices/revoke" | "push/register" | "push/unregister"
        ) {
            Some(self.push_delivery.lock().await)
        } else {
            None
        };
        let _write = self.writes.lock().await;
        self.check_write_fence()?;
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        let command = field(&p, "commandId")?;
        if command.len() > 128 {
            return Err(classify(
                anyhow::anyhow!("Invalid command ID"),
                Code::InvalidParams,
            ));
        }
        let key = CommandKey {
            caller_id: device.into(),
            command_id: command.into(),
        };
        {
            let mut s = self.state.lock().await;
            match s
                .ledger
                .begin(
                    key.clone(),
                    &serde_json::to_vec(&json!({"method":method,"params":p}))?,
                    storage::now(),
                )
                .map_err(|e| {
                    classify(
                        anyhow::anyhow!("Command cannot execute: {e:?}"),
                        if e == LedgerError::BodyConflict {
                            Code::Unknown
                        } else {
                            Code::Rejected
                        },
                    )
                })? {
                Begin::Existing(Status::Accepted { native_result }) => {
                    drop(s);
                    return Ok(self.replayed(native_result).await);
                }
                Begin::Existing(Status::Rejected { reason }) => {
                    return Err(classify(anyhow::anyhow!(reason), Code::Rejected));
                }
                Begin::Existing(other) => {
                    return Err(classify(
                        anyhow::anyhow!(
                            "Command result is {}; reconcile history before sending a new command",
                            status_value(&other)["status"]
                        ),
                        Code::Unknown,
                    ));
                }
                Begin::Execute => self
                    .save_ledger(&s)
                    .map_err(|e| classify(e, Code::Rejected))?,
            }
        }
        let result = match method {
            "threads/takeover"=>self.begin_history_migration(device,&p).await,
            method if method.starts_with("assistant/") => self.assistant_write(device,method,&p).await,
            "session/preferences/update" => self.update_access_preferences(&p).await,
            "runtime/ensure" if p.get("agent").is_some() => self.ensure_agent(field(&p, "agent")?).await,
            "runtime/ensure" => self.ensure_runtime(&p).await,
            "thread/access/update" => self.update_access(device, &p).await,
            "thread/access/cancel" => self.cancel_access(device, &p).await,
            "thread/edit/revert" => self.revert_edit(device, &p).await,
            "extensions/update" => self.update_extension(device, &p).await,
            "thread/permissions/update" => self.update_permissions(device, &p).await,
            "push/register" => self
                .push
                .register_provider(device, field(&p, "token")?, p["provider"].as_str(), p["environment"].as_str())
                .await
                .map_err(|e| classify(e, Code::Unknown)),
            "push/unregister" => self
                .push
                .unregister(device)
                .await
                .map_err(|e| classify(e, Code::Unknown)),
            "codex/request" => self.native_request(device, &p).await,
            "approvals/respond" => self.approve(&p, &key).await,
            "attachment/upload" => {
                let mut s = self.state.lock().await;
                let result = attachments::upload(
                    &self.state_dir.join("attachments"),
                    device,
                    &p,
                    &mut s.attachments,
                );
                match result {
                    Ok(id) => match self.save_attachments(&s) {
                        Ok(()) => Ok(json!({"attachmentId":id})),
                        Err(error) => {
                            if let Some(attachment) = s.attachments.remove(&id) {
                                let _ = std::fs::remove_file(attachment.path);
                            }
                            Err(error)
                        }
                    },
                    Err(error) => Err(error),
                }
            }
            "devices/revoke" => {
                let mut s = self.state.lock().await;
                let id = field(&p, "deviceId")?;
                let result = self.revoke_locked(&mut s, id);
                drop(s);
                if result.is_ok() {
                    let _ = self.push.unregister(id).await;
                }
                result
            }
            _ => unreachable!(),
        };
        let mut s = self.state.lock().await;
        // Neither enqueue nor generic native resolution proves that an approval
        // response was applied. Its separate lifecycle stays conservative.
        if method == "approvals/respond" && result.is_ok() {
            return result;
        }
        let status = match &result {
            Ok(value) => Status::Accepted {
                native_result: retained(value),
            },
            Err(e)
                if matches!(
                    e.downcast_ref::<RpcFailure>(),
                    Some(RpcFailure::Disconnected | RpcFailure::Timeout)
                ) || crate::error::classification(e) == Some(Code::Unknown) =>
            {
                Status::Unknown
            }
            Err(_) => Status::Rejected {
                reason: Code::Rejected.message().into(),
            },
        };
        let failure_code = if matches!(status, Status::Unknown) {
            Code::Unknown
        } else {
            result.as_ref().err().and_then(crate::error::classification).unwrap_or(Code::Rejected)
        };
        s.ledger.finish(&key, status, storage::now()).map_err(|e| {
            classify(
                anyhow::anyhow!("Command finalization failed: {e:?}"),
                Code::Unknown,
            )
        })?;
        self.save_ledger(&s)
            .map_err(|e| classify(e, Code::Unknown))?;
        result.map_err(|e| classify(e, failure_code))
    }
    fn publish_settings(&self, runtime: &str, r: &mut Runtime, event: Value) {
        let record = JournalEvent {
            native_thread_id: event["params"]["threadId"].as_str().map(str::to_owned),
            native_turn_id: None,
            native_item_id: None,
            payload: event.clone(),
        };
        if r.journal.append(record).is_ok() {
            let _ = self.notifications.send(json!({"method":"codex/event","params":{"runtimeId":runtime,"cursor":cursor_value(&r.journal.cursor()),"event":event}}));
        }
    }
    async fn read_settings(&self, device: &str, p: &Value) -> Result<Value> {
        if !p.as_object().is_some_and(|p| {
            p.len() == 2
                && p.contains_key("runtimeId")
                && p.get("threadId")
                    .and_then(Value::as_str)
                    .is_some_and(crate::settings::valid_thread)
        }) {
            return Err(classify(
                anyhow::anyhow!("Settings read accepts only runtimeId and threadId"),
                Code::InvalidParams,
            ));
        }
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let (rpc, generation, desktop, metadata, revision) = {
            let mut s = self.state.lock().await;
            let r = s
                .runtimes
                .get_mut(runtime)
                .filter(|r| r.rpc.online())
                .ok_or_else(||classify(anyhow::anyhow!("Runtime offline"),Code::RuntimeOffline))?;
            (
                r.rpc.clone(),
                r.connection_id.clone(),
                r.source == "desktop",
                r.capabilities.supports(
                    "thread/read",
                    &json!({"threadId":thread,"includeTurns":false}),
                ),
                r.settings.checkpoint(),
            )
        };
        let mut cached = false;
        if desktop {
            match rpc
                .call("pocket/threadSettings", json!({"threadId":thread}))
                .await
            {
                Ok(value) => {
                    if value["threadId"] != thread || !value["known"].is_boolean() {
                        bail!("Native settings cache identity mismatch");
                    }
                    let mut s = self.state.lock().await;
                    let r = s
                        .runtimes
                        .get_mut(runtime)
                        .filter(|r| r.connection_id == generation && r.rpc.online())
                        .ok_or(RpcFailure::Disconnected)?;
                    if value["known"] == true {
                        if let Some(event) =
                            r.settings.snapshot(thread, &value["settings"], revision)
                        {
                            self.publish_settings(runtime, r, event);
                        }
                        cached = r.settings.read(thread)["known"] == true;
                    }
                }
                Err(RpcFailure::Native(_)) => {} // Older local bridge: try verified metadata.
                Err(error) => return Err(error.into()),
            }
        }
        if !cached && metadata {
            let observed = {
                let mut s = self.state.lock().await;
                let r = s
                    .runtimes
                    .get_mut(runtime)
                    .filter(|r| r.connection_id == generation && r.rpc.online())
                    .ok_or(RpcFailure::Disconnected)?;
                r.settings
                    .prepare("thread/read", &json!({"threadId":thread}))
                    .unwrap()
            };
            match rpc
                .call(
                    "thread/read",
                    json!({"threadId":thread,"includeTurns":false}),
                )
                .await
            {
                Ok(value) => {
                    if value["thread"]["id"] != thread {
                        bail!("Native thread metadata identity mismatch");
                    }
                    let mut s = self.state.lock().await;
                    let r = s
                        .runtimes
                        .get_mut(runtime)
                        .filter(|r| r.connection_id == generation && r.rpc.online())
                        .ok_or(RpcFailure::Disconnected)?;
                    if let Some(event) = r.settings.accepted(observed, &value) {
                        self.publish_settings(runtime, r, event);
                    }
                }
                Err(RpcFailure::Native(_)) => {} // No settings evidence available.
                Err(error) => return Err(error.into()),
            }
        }
        let s = self.state.lock().await;
        if !s.devices.devices.contains_key(device) {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        let r = s
            .runtimes
            .get(runtime)
            .filter(|r| r.connection_id == generation && r.rpc.online())
            .ok_or(RpcFailure::Disconnected)?;
        let mut value = r.settings.read(thread);
        value["runtimeId"] = json!(runtime);
        Ok(value)
    }
    async fn workspace_proof(
        &self,
        runtime: &str,
        thread: &str,
    ) -> Result<(
        crate::workspace::Workspace,
        Rpc,
        String,
        crate::capabilities::Capabilities,
    )> {
        let (rpc, generation, capabilities) = {
            let s = self.state.lock().await;
            let r = s
                .runtimes
                .get(runtime)
                .filter(|r| r.rpc.online())
                .ok_or_else(||classify(anyhow::anyhow!("Runtime offline"),Code::RuntimeOffline))?;
            if !r.capabilities.supports(
                "thread/read",
                &json!({"threadId":thread,"includeTurns":false}),
            ) {
                return Err(classify(
                    anyhow::anyhow!("Native thread proof unsupported"),
                    Code::Unsupported,
                ));
            }
            (
                r.rpc.clone(),
                r.connection_id.clone(),
                r.capabilities.clone(),
            )
        };
        let proof = rpc
            .call(
                "thread/read",
                json!({"threadId":thread,"includeTurns":false}),
            )
            .await?;
        if proof["thread"]["id"] != thread {
            bail!("Native thread identity mismatch");
        }
        let cwd = field(&proof["thread"], "cwd")?;
        let workspace = crate::workspace::Workspace::new(vec![PathBuf::from(cwd)])?;
        self.check_generation(runtime, &generation).await?;
        Ok((workspace, rpc, generation, capabilities))
    }
    async fn check_generation(&self, runtime: &str, generation: &str) -> Result<()> {
        if self
            .state
            .lock()
            .await
            .runtimes
            .get(runtime)
            .is_none_or(|r| r.connection_id != generation || !r.rpc.online())
        {
            return Err(RpcFailure::Disconnected.into());
        }
        Ok(())
    }
    async fn workspace_request(&self, device: &str, method: &str, p: &Value) -> Result<Value> {
        let allowed = if method == "references/list" {
            &["runtimeId", "threadId", "path", "query"][..]
        } else if method == "workspace/image" {
            &["runtimeId", "threadId", "path", "offset"][..]
        } else {
            &["runtimeId", "threadId", "path"][..]
        };
        if p.as_object()
            .is_none_or(|p| p.keys().any(|k| !allowed.contains(&k.as_str())))
            || p.get("path").is_some_and(|v| !v.is_string())
            || p.get("query")
                .is_some_and(|v| v.as_str().is_none_or(|s| s.len() > 256))
        {
            return Err(classify(
                anyhow::anyhow!("Invalid workspace request"),
                Code::InvalidParams,
            ));
        }
        let runtime = field(p, "runtimeId")?;
        let thread = field(p, "threadId")?;
        let (workspace, rpc, generation, capabilities) =
            self.workspace_proof(runtime, thread).await?;
        let result = match method {
            "workspace/read" => workspace.read(field(p, "path")?)?,
            "workspace/image" => {
                let offset = match p.get("offset") {
                    None => 0,
                    Some(v) => v.as_u64().ok_or_else(|| {
                        classify(anyhow::anyhow!("Invalid offset"), Code::InvalidParams)
                    })?,
                };
                workspace
                    .with_image_roots(image_roots(&self.state_dir))
                    .image(field(p, "path")?, offset)?
            }
            "workspace/list" => workspace.list(p["path"].as_str())?,
            _ => {
                self.references(
                    &workspace,
                    &rpc,
                    &capabilities,
                    p["path"].as_str(),
                    p["query"].as_str().unwrap_or(""),
                )
                .await?
            }
        };
        self.check_generation(runtime, &generation).await?;
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        Ok(result)
    }
    async fn references(
        &self,
        workspace: &crate::workspace::Workspace,
        rpc: &Rpc,
        capabilities: &crate::capabilities::Capabilities,
        path: Option<&str>,
        query: &str,
    ) -> Result<Value> {
        let listing = workspace.list(path)?;
        let mut data = listing["entries"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|v| v["kind"] == "file")
            .map(|v| json!({"type":"file","name":v["name"],"path":v["path"]}))
            .collect::<Vec<_>>();
        let mut unsupported = Vec::new();
        let params = json!({"cwds":workspace.roots()});
        if capabilities.supports("skills/list", &params) {
            match rpc.call("skills/list", params).await {
                Ok(result) => {
                    for entry in result["data"].as_array().into_iter().flatten() {
                        let matches_root = entry["cwd"].as_str().is_some_and(|cwd| {
                            workspace
                                .roots()
                                .iter()
                                .any(|r| r == std::path::Path::new(cwd))
                        });
                        if !matches_root {
                            continue;
                        }
                        for skill in entry["skills"].as_array().into_iter().flatten() {
                            if skill["enabled"] == true && valid_reference(skill) {
                                let mut reference = json!({"type":"skill","name":skill["name"],"path":skill["path"]});
                                if let Some(description) = skill
                                    .get("description")
                                    .filter(|v| v.as_str().is_some_and(|s| s.len() <= 4096))
                                {
                                    reference["description"] = description.clone();
                                }
                                data.push(reference);
                            }
                        }
                    }
                }
                Err(RpcFailure::Native(_)) => unsupported.push("skills/list"),
                Err(e) => return Err(e.into()),
            }
        } else {
            unsupported.push("skills/list");
        }
        // Catalog presence alone does not establish a mention URI. Only accept an
        // explicit native mention object from an installed, enabled catalog item.
        let params =
            json!({"cwds":workspace.roots(),"marketplaceKinds":["local"],"forceRefetch":false});
        if capabilities.supports("plugin/list", &params) {
            match rpc.call("plugin/list", params).await {
                Ok(result) => {
                    let mut mapped = false;
                    for marketplace in result["marketplaces"].as_array().into_iter().flatten() {
                        for plugin in marketplace["plugins"].as_array().into_iter().flatten() {
                            let mention = &plugin["mention"];
                            if plugin["enabled"] == true
                                && plugin["installed"] == true
                                && mention["type"] == "mention"
                                && valid_reference(mention)
                            {
                                mapped = true;
                                data.push(json!({"type":"mention","name":mention["name"],"path":mention["path"]}));
                            }
                        }
                    }
                    if !mapped {
                        unsupported.push("plugin/list");
                    }
                }
                Err(RpcFailure::Native(_)) => unsupported.push("plugin/list"),
                Err(e) => return Err(e.into()),
            }
        } else {
            unsupported.push("plugin/list");
        }
        let query = query.to_lowercase();
        data.retain(|v| {
            v["name"]
                .as_str()
                .unwrap_or("")
                .to_lowercase()
                .contains(&query)
                || v["path"]
                    .as_str()
                    .unwrap_or("")
                    .to_lowercase()
                    .contains(&query)
        });
        let truncated = listing["truncated"] == true || data.len() > 256;
        data.truncate(256);
        Ok(json!({"data":data,"truncated":truncated,"unsupported":unsupported}))
    }
    async fn validate_references(
        &self,
        device: &str,
        runtime: &str,
        thread: &str,
        input: &Value,
    ) -> Result<()> {
        let refs = self
            .workspace_request(
                device,
                "references/list",
                &json!({"runtimeId":runtime,"threadId":thread}),
            )
            .await?;
        for item in input
            .as_array()
            .into_iter()
            .flatten()
            .filter(|v| matches!(v["type"].as_str(), Some("skill" | "mention")))
        {
            if !refs["data"].as_array().unwrap().iter().any(|v| {
                ["type", "name", "path"]
                    .iter()
                    .all(|key| v[key] == item[key])
            }) {
                bail!("Reference was not enabled for this native thread");
            }
        }
        Ok(())
    }
    async fn native_request(&self, device: &str, p: &Value) -> Result<Value> {
        self.native_request_checked(device, p, None).await
    }
    async fn native_request_checked(
        &self,
        device: &str,
        p: &Value,
        permission_guard: Option<(&str, &BTreeMap<String, String>)>,
    ) -> Result<Value> {
        let runtime = field(p, "runtimeId")?;
        let method = field(p, "method")?;
        let mut params = p["params"].clone();
        self.reject_coordinator_access(runtime, params["threadId"].as_str()).await?;
        let mutation = if permission_guard.is_some() {
            if method != "thread/settings/update"
                || !crate::permission_policy::valid_update(&params)
            {
                bail!("Invalid internal permission update");
            }
            true
        } else {
            access::validate(method, &params).map_err(access::AccessError::into_request_error)?
        };
        if mutation && let Some(thread)=params["threadId"].as_str() {
            let store=self.state.lock().await.runtimes.get(runtime).map(|r|r.store.clone());
            if let Some(store)=store && self.migration_blocks_write(&store,thread).await {
                return Err(classify(anyhow::anyhow!("Conversation migration has not confirmed its saved execution settings"),Code::OperationInProgress));
            }
        }
        if method == "thread/start" {
            self.refresh_desktop_capabilities().await;
        }
        // Catalog and workspace proofs must remain bound to this connection,
        // including the interval before ownership refresh and native dispatch.
        let proof_generation = self
            .state
            .lock()
            .await
            .runtimes
            .get(runtime)
            .filter(|r| r.rpc.online())
            .map(|r| r.connection_id.clone())
            .ok_or_else(||classify(anyhow::anyhow!("Runtime offline"),Code::RuntimeOffline))?;
        let mut prepared_token = None;
        if p.get("preparedInput").is_some() {
            if method != "turn/start" {
                return Err(classify(
                    anyhow::anyhow!("Prepared input is only valid for turn/start"),
                    Code::InvalidParams,
                ));
            }
            let token = field(p, "preparedInput")?;
            let thread = field(&params, "threadId")?;
            let prepared = self
                .state
                .lock()
                .await
                .edits
                .get(
                    token,
                    device,
                    runtime,
                    &proof_generation,
                    thread,
                    storage::now(),
                )
                .map_err(|e| classify(e, Code::Rejected))?;
            let expected = prepared.reverted_version.as_ref().ok_or_else(|| {
                classify(
                    anyhow::anyhow!("Revert must be authoritatively verified before send"),
                    Code::Rejected,
                )
            })?;
            let rpc = self.edit_context(runtime).await?.0;
            let read = rpc
                .call(
                    "thread/read",
                    json!({"threadId":thread,"includeTurns":true}),
                )
                .await
                .map_err(|e| classify(e.into(), Code::Rejected))?;
            self.edit_idle(device, runtime, thread, &proof_generation)
                .await?;
            if crate::message_edit::version(&read["thread"]) != *expected
                || crate::message_edit::verify_reverted(
                    &read["thread"],
                    thread,
                    &prepared.proof["prefix"],
                )
                .is_err()
            {
                return Err(classify(
                    anyhow::anyhow!("Native history changed after edit revert"),
                    Code::Rejected,
                ));
            }
            params["input"] =
                crate::message_edit::edited_input(&prepared.proof["input"], &params["input"])
                    .map_err(|e| classify(e, Code::InvalidParams))?;
            for input in params["input"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|i| i["type"] == "localImage")
            {
                let workspace = crate::workspace::Workspace::new(vec![PathBuf::from(field(
                    &read["thread"],
                    "cwd",
                )?)])?
                .with_image_roots(image_roots(&self.state_dir));
                workspace
                    .image(field(input, "path")?, 0)
                    .map_err(|e| classify(e, Code::Rejected))?;
            }
            prepared_token = Some(token.to_owned());
        }
        if crate::capabilities::advanced(method) {
            let s = self.state.lock().await;
            if !s
                .runtimes
                .get(runtime)
                .is_some_and(|r| r.rpc.online() && r.capabilities.supports(method, &params))
            {
                return Err(classify(
                    anyhow::anyhow!("Native schema unavailable for operation"),
                    Code::Unsupported,
                ));
            }
        }
        if matches!(method, "skills/list" | "plugin/list") {
            return Err(classify(
                anyhow::anyhow!("Use scoped references/list"),
                Code::Unsupported,
            ));
        }
        if method == "thread/settings/update" && params["serviceTier"] == "fast" {
            self.verify_fast(runtime, field(&params, "threadId")?)
                .await?;
        }
        if params["input"].as_array().is_some_and(|items| {
            items
                .iter()
                .any(|i| matches!(i["type"].as_str(), Some("skill" | "mention")))
        }) {
            self.validate_references(
                device,
                runtime,
                field(&params, "threadId")?,
                &params["input"],
            )
            .await?;
        }
        if mutation {
            // Reject an unready target before sending any business inventory RPC.
            {
                let state = self.state.lock().await;
                let r = state
                    .runtimes
                    .get(runtime)
                    .filter(|r| r.rpc.online() && r.connection_id == proof_generation)
                    .ok_or_else(|| {
                        classify(anyhow::anyhow!("Runtime offline"), Code::RuntimeOffline)
                    })?;
                if r.source == "desktop"
                    && (r.desktop_initialized == Some(false)
                        || (method == "thread/start" && r.capabilities.0.is_empty()))
                {
                    return Err(classify(
                        anyhow::anyhow!("Native initialization or schema discovery is not ready"),
                        Code::RuntimeUnavailable,
                    ));
                }
            }
            self.refresh_loaded().await?;
        }
        let (rpc, connection_id, resume_probe) = {
            let s = self.state.lock().await;
            let r = s
                .runtimes
                .get(runtime)
                .filter(|r| r.rpc.online() && r.connection_id == proof_generation)
                .ok_or_else(||classify(anyhow::anyhow!("Runtime offline"),Code::RuntimeOffline))?;
            if method == "thread/start" && r.source == "desktop" && r.capabilities.0.is_empty() {
                return Err(classify(
                    anyhow::anyhow!("Native initialization or schema discovery is not ready"),
                    Code::RuntimeUnavailable,
                ));
            }
            let mut resume_probe = None;
            if mutation && let Some(thread) = params["threadId"].as_str() {
                let key = ThreadKey {
                    computer_id: self.config.computer_id.clone(),
                    config_store_id: r.store.clone(),
                    native_thread_id: thread.into(),
                };
                match self.directory(&s)?.resolve_write(&key) {
                    Ok(owner) if owner.runtime_id != runtime => {
                        return Err(classify(anyhow::anyhow!("Thread is owned by another runtime"), Code::ThreadOwnedElsewhere))
                    }
                    Err(ResolveError::AmbiguousOwners) => {
                        return Err(classify(anyhow::anyhow!("Thread is loaded by multiple runtimes; sending paused"), Code::ThreadOwnedElsewhere))
                    }
                    Err(ResolveError::NoOnlineOwner)
                        if matches!(
                            method,
                            "thread/resume"
                                | "thread/name/set"
                                | "thread/archive"
                                | "thread/unarchive"
                                | "thread/fork"
                        ) =>
                    {
                        resume_probe = Some(thread.to_owned());
                    }
                    Err(ResolveError::NoOnlineOwner) => {
                        bail!("Resume this inactive thread before sending")
                    }
                    Ok(_) => {}
                    Err(e) => bail!("Cannot establish thread ownership: {e:?}"),
                }
            }
            attachments::translate(&mut params, device, &s.attachments)?;
            if method == "thread/start" {
                crate::native_history_compat::prepare_creation(&mut params, &r.capabilities);
                // experimentalApi at initialize is necessary but insufficient:
                // Codex also requires this per-thread raw-response opt-in.
                if r.capabilities.supports(method, &json!({"experimentalRawEvents":true})) {
                    params["experimentalRawEvents"] = json!(true);
                }
            }
            if method == "thread/resume"
                && r.capabilities.supports("thread/resume", &json!({"threadId":"probe","excludeTurns":true}))
            {
                params["excludeTurns"] = json!(true);
            }
            (r.rpc.clone(), r.connection_id.clone(), resume_probe)
        };
        if let Some(thread) = resume_probe {
            // Inactive history may resume only after this native connection
            // proves the exact ID, and a fresh directory still permits it.
            let proof = rpc
                .call(
                    "thread/read",
                    json!({"threadId":thread,"includeTurns":false}),
                )
                .await?;
            if proof["thread"]["id"] != thread {
                bail!("Native runtime did not prove ownership of this thread");
            }
            self.refresh_loaded().await?;
            let s = self.state.lock().await;
            let r = s
                .runtimes
                .get(runtime)
                .filter(|r| r.connection_id == connection_id && r.rpc.online())
                .ok_or(RpcFailure::Disconnected)?;
            let key = ThreadKey {
                computer_id: self.config.computer_id.clone(),
                config_store_id: r.store.clone(),
                native_thread_id: thread,
            };
            match self.directory(&s)?.resolve_write(&key) {
                Ok(owner) if owner.runtime_id != runtime => {
                    return Err(classify(anyhow::anyhow!("Thread is owned by another runtime"), Code::ThreadOwnedElsewhere))
                }
                Ok(_) | Err(ResolveError::NoOnlineOwner) => {}
                Err(ResolveError::AmbiguousOwners) => {
                    return Err(classify(anyhow::anyhow!("Thread is loaded by multiple runtimes; sending paused"), Code::ThreadOwnedElsewhere))
                }
                Err(e) => bail!("Cannot establish thread ownership: {e:?}"),
            }
        }
        let (settings_observation, history_cursor) = {
            let mut s = self.state.lock().await;
            let r = s
                .runtimes
                .get_mut(runtime)
                .filter(|r| r.connection_id == connection_id && r.rpc.online())
                .ok_or(RpcFailure::Disconnected)?;
            if let Some((expected, custom)) = permission_guard {
                let thread = field(&params, "threadId")?;
                let current = crate::permissions::response(
                    runtime,
                    thread,
                    &r.connection_id,
                    &r.settings.read(thread)["settings"],
                    &r.capabilities,
                    custom,
                );
                if current["revision"] != expected {
                    return Err(classify(
                        anyhow::anyhow!("Permission revision changed before dispatch"),
                        Code::Rejected,
                    ));
                }
            }
            (r.settings.prepare(method, &params), cursor_value(&r.journal.cursor()))
        };
        if let Some(token) = &prepared_token {
            self.state.lock().await.edits.consume(token);
        }
        let watched_thread=params["threadId"].as_str().map(str::to_owned);
        if mutation {
            self.assistant_before_manual_write(runtime, method, &params, p["commandId"].as_str().unwrap_or("manual")).await?;
            self.check_generation(runtime, &connection_id).await?;
            if let Some(thread) = watched_thread.as_deref().filter(|_| !matches!(method, "thread/resume" | "thread/start" | "thread/fork")) {
                self.subscribe_before_write(runtime, &connection_id, &rpc, thread).await?;
            }
        }
        // Where a read's time goes is kept beside its total (`status.requestTimes`): Codex itself, then what
        // Pocket does to the answer before it leaves. Measure there before changing either.
        let staged = matches!(method, "thread/read" | "thread/turns/list" | "thread/items/list");
        let stage = |name: &str, started: std::time::Instant| {
            if staged {
                self.request_times.lock().unwrap_or_else(|e| e.into_inner()).record(format!("codex:{method}.{name}"), started.elapsed(), true);
            }
        };
        // A turn in a conversation that leads a team is told of its members and of what they said.
        if method == "turn/start" && let Some(thread) = watched_thread.as_deref() {
            self.team_lead_turn(runtime, thread, device, &mut params).await;
        }
        let native_started = std::time::Instant::now();
        let result = crate::native_history_compat::call(&rpc, method, params, &history_cursor).await
            .map_err(|error| self.agent_refusal(runtime, error))?;
        stage("native", native_started);
        if matches!(method,"thread/read"|"thread/resume"|"thread/turns/list") {
            if let Some(thread)=watched_thread.as_deref() { self.watch_cli(runtime,thread).await; }
        }
        if let Some(token) = &prepared_token {
            let turn = result["turn"]["id"]
                .as_str()
                .filter(|id| crate::message_edit::valid_id(id))
                .ok_or_else(|| {
                    classify(
                        anyhow::anyhow!("Edited send did not prove a native turn identity"),
                        Code::Unknown,
                    )
                })?;
            self.state.lock().await.edits.sent(token, Some(turn.into()));
        }
        let mut s = self.state.lock().await;
        let r = s
            .runtimes
            .get_mut(runtime)
            .filter(|r| r.connection_id == connection_id)
            .ok_or(RpcFailure::Disconnected)?;
        if let Some(event) =
            settings_observation.and_then(|observed| r.settings.accepted(observed, &result))
        {
            self.publish_settings(runtime, r, event);
        }
        if method == "thread/fork"
            && (result["thread"]["id"]
                .as_str()
                .is_none_or(|id| id.is_empty() || id.len() > 4096)
                || result["thread"]["id"] == p["params"]["threadId"])
        {
            return Err(classify(
                anyhow::anyhow!("Native fork did not return a distinct identity"),
                Code::Unknown,
            ));
        }
        if matches!(method, "turn/start" | "turn/steer" | "thread/queue/add")
            && let Some(thread) = p["params"]["threadId"].as_str()
        {
            self.collab.drove(&r.store, thread, device);
            // Something has been said in it now: it is a conversation like any other, held and given back as they are.
            if method == "turn/start" && r.begun.remove(thread) {
                r.subscribed.insert(thread.to_owned());
            }
        }
        if matches!(method, "thread/start" | "thread/resume" | "thread/fork")
            && let Some(id) = result["thread"]["id"].as_str()
        {
            r.loaded.insert(id.into());
            if matches!(method, "thread/start" | "thread/fork") {
                r.begun.insert(id.into());
            }
            r.inventory_revision = uuid::Uuid::new_v4();
            self.save_ownership(&mut s)
                .map_err(|e| classify(e, Code::Unknown))?;
        }
        drop(s);
        let mut bound = result;
        if matches!(method, "thread/list" | "thread/loaded/list") {
            let visibility = self.coordinator_visibility()?;
            let state = self.state.lock().await;
            let store = &state.runtimes.get(runtime).context("Runtime unavailable")?.store;
            if let Some(rows) = bound["data"].as_array_mut() {
                rows.retain(|r| !visibility.internal(store, r.as_str().or_else(|| r["id"].as_str())));
            }
        }
        if method == "thread/items/list" {
            if !bound.is_object() { bail!("Invalid native media page"); }
            for field in ["threadId", "turnId"] {
                if bound.get(field).is_some_and(|id| id != &p["params"][field]) {
                    bail!("Native media page identity mismatch");
                }
            }
            bound["threadId"] = p["params"]["threadId"].clone();
            bound["turnId"] = p["params"]["turnId"].clone();
        }
        // Receipt reconciliation consumes native evidence only; supplemental cards are display history.
        let question_evidence = if matches!(method,"thread/turns/list"|"thread/items/list") {
            let turns = if method == "thread/items/list" {
                json!([{"id":p["params"]["turnId"],"items":bound["data"]}])
            } else { bound["data"].clone() };
            Some(json!({"thread":{"id":p["params"]["threadId"],"turns":turns}}))
        } else { None };
        let project_started = std::time::Instant::now();
        let mut projected = self.project_native_media(bound, method, runtime, &connection_id,
            p["params"]["threadId"].as_str().unwrap_or(""),
            p["params"]["turnId"].as_str().unwrap_or(""), p["params"]["cursor"].as_str()).await?;
        stage("project", project_started);
        let evidence_started = std::time::Instant::now();
        self.check_generation(runtime, &connection_id).await?;
        if !self.device_exists(device).await {
            return Err(classify(anyhow::anyhow!("Device revoked"), Code::Revoked));
        }
        if let Some(evidence) = question_evidence {
            let mut state=self.state.lock().await;
            if state.runtimes.get(runtime).is_some_and(|r|r.connection_id==connection_id) {
                self.observe_question_results(&mut state,runtime,&evidence);
            }
        }
        if method == "thread/items/list" {
            projected.as_object_mut().unwrap().remove("threadId");
            projected.as_object_mut().unwrap().remove("turnId");
        }
        stage("evidence", evidence_started);
        Ok(projected)
    }
    async fn approve(&self, p: &Value, key: &CommandKey) -> Result<Value> {
        let runtime = field(p, "runtimeId")?;
        let id = field(p, "requestId")?;
        let visibility = self.coordinator_visibility()?;
        let (rpc, native_id) = {
            let mut s = self.state.lock().await;
            let pending = s
                .pending
                .get(id)
                .filter(|r| r.runtime == runtime && r.command.is_none())
                .context("Approval already resolved or stale")?;
            if visibility.pending(&s, pending) {
                return Err(classify(anyhow::anyhow!("Use the Assistant page to answer coordinator requests"), Code::Rejected));
            }
            validate_approval(&pending.event, &p["response"])?;
            let native_id = pending.native_id.clone();
            let event = pending.event.clone();
            let rpc = s
                .runtimes
                .get(runtime)
                .filter(|r| r.rpc.online())
                .context("Runtime offline")?
                .rpc
                .clone();
            let store = s.runtimes[runtime].store.clone();
            if s.questions.unresolved_request(&store,&event) {
                return Err(classify(anyhow::anyhow!("Question already has a delivery receipt; reconcile its original command"),Code::Unknown));
            }
            let before=s.questions.clone();
            s.questions.reserve(key.clone(),runtime,&store,&event,&p["response"])?;
            if let Err(error)=s.questions.save(&self.state_dir) {s.questions=before;return Err(error);}
            s.pending.get_mut(id).unwrap().command = Some(key.clone());
            s.pending.get_mut(id).unwrap().response = Some(p["response"].clone());
            (rpc, native_id)
        };
        rpc.respond(native_id, p["response"].clone()).await?;
        let mut state=self.state.lock().await;
        state.questions.forwarded(key);
        state.questions.save(&self.state_dir).map_err(|e|classify(e,Code::Unknown))?;
        Ok(json!({"status":"submitted"}))
    }
    const SYNC_REPLAY_BYTES: usize = 2 * 1024 * 1024;
    #[cfg(test)]
    async fn sync(&self, p: &Value) -> Result<Value> {
        self.sync_as(p, false).await
    }
    async fn sync_as(&self, p: &Value, agents: bool) -> Result<Value> {
        let visibility = self.coordinator_visibility()?;
        let s = self.state.lock().await;
        let mut events = vec![];
        let mut snapshots = vec![];
        let mut cursors = serde_json::Map::new();
        // A long offline gap can retain up to 16 MB per runtime. Past this budget a
        // runtime is resynchronized from a snapshot instead: delivering the replay
        // can outlast the phone's sync timeout and turn into a reconnect loop.
        let mut budget = Self::SYNC_REPLAY_BYTES;
        for (id, r) in s.runtimes.iter().filter(|(_, r)| agents || r.role.agent().is_none()) {
            let c = &p["cursors"][id];
            let parsed = c["epoch"]
                .as_str()
                .and_then(|v| uuid::Uuid::parse_str(v).ok())
                .zip(c["sequence"].as_u64());
            let replay = parsed.map(|(epoch, sequence)| {
                r.journal.replay_bounded(&Cursor {
                    runtime: RuntimeId {
                        computer_id: self.config.computer_id.clone(),
                        runtime_id: id.clone(),
                    },
                    epoch,
                    sequence,
                }, budget)
            });
            match replay {
                Some((Replay::Events(items), size)) => {
                    budget -= size;
                    for e in items {
                        if visibility.internal(&r.store, e.event.native_thread_id.as_deref())
                            || visibility.event(&r.store, &e.event.payload) { continue; }
                        events.push(json!({"runtimeId":id,"cursor":cursor_value(&e.cursor),"event":e.event.payload}));
                    }
                }
                _ => snapshots.push(id.clone()),
            }
            cursors.insert(id.clone(), cursor_value(&r.journal.cursor()));
        }
        let pending: Vec<_> = s
            .pending
            .values()
            .filter(|p| p.command.is_none() && !visibility.pending(&s, p) && (agents || !self.agents.runtime(&p.runtime)))
            .map(|p| {
                let unresolved=s.runtimes.get(&p.runtime).is_some_and(|r|s.questions.unresolved_request(&r.store,&p.event));
                json!({"runtimeId":p.runtime,"event":p.event,"deliveryPending":unresolved})
            })
            .collect();
        Ok(
            json!({"events":events,"snapshotRequired":snapshots,"cursors":cursors,"pendingRequests":pending}),
        )
    }
    async fn threads(&self, p: &Value) -> Result<Value> {
        self.threads_from(p, false, false).await
    }
    /// The scan reads every runtime's inventory every two seconds. A phone's list asked for
    /// in between is drawn from that, not made to wait for another read of every runtime.
    async fn threads_from(&self, p: &Value, recent: bool, agents: bool) -> Result<Value> {
        let fresh = recent && self.inventory_read.lock().unwrap_or_else(|e| e.into_inner())
            .is_some_and(|at| at.elapsed() < Duration::from_secs(3));
        if !fresh {
            let _ = self.refresh_loaded().await;
        }
        let (mut data,mut next,covered,mut errors)=self.persisted_directory(p).await?;
        let runtimes = {
            let s = self.state.lock().await;
            let mut stores = BTreeSet::new();
            let mut available: Vec<_> = s.runtimes.iter()
                .filter(|(_, r)| !r.role.is_auxiliary() && (agents || r.role.agent().is_none()))
                .collect();
            available.sort_by_key(|(_,r)| (r.source != "desktop", !r.version.contains("Codex Desktop")));
            available.into_iter()
                .filter(|(_, r)| r.rpc.online() && !covered.contains(&r.store) && stores.insert(r.store.clone()))
                .map(|(id, r)| (id.clone(), r.store.clone(), r.rpc.clone(), r.role.agent().map(str::to_owned)))
                .collect::<Vec<_>>()
        };
        let mut more = next.values().any(Value::is_string);
        for (id, store, rpc, agent) in runtimes {
            let previous = &p["cursor"][&store];
            if previous == false {
                next.insert(store, Value::Bool(false));
                continue;
            }
            let mut params = json!({"limit":p["limit"].as_u64().unwrap_or(30).clamp(1,100),"archived":p["archived"].as_bool().unwrap_or(false),"sourceKinds":["cli","vscode","appServer","unknown"],"modelProviders":[],"sortKey":"updated_at"});
            if previous.is_string() {
                params["cursor"] = previous.clone();
            }
            if let Some(search) = p["search"].as_str().filter(|s| !s.is_empty()) {
                params["searchTerm"] = json!(search);
            }
            if agent.is_some() && let Some(params) = params.as_object_mut() {
                // Codex's own filters: an agent has no source kinds or model providers to choose among.
                params.retain(|key, _| !matches!(key.as_str(), "sourceKinds" | "modelProviders" | "sortKey"));
            }
            let result = match rpc.call("thread/list", params).await {
                Ok(result) => result,
                // An adapter that does not answer leaves the rest of the list as it is.
                Err(_) if agent.is_some() => {
                    errors.push(json!({"configStoreId":store,"code":"runtime_unavailable","agent":agent}));
                    next.insert(store, Value::Bool(false));
                    continue;
                }
                Err(error) => return Err(error.into()),
            };
            let visibility = self.coordinator_visibility()?;
            if result["nextCursor"].is_string() {
                next.insert(store.clone(), result["nextCursor"].clone());
                more = true;
            } else {
                next.insert(store.clone(), Value::Bool(false));
            }
            let access = self.access.lock().await;
            let s = self.state.lock().await;
            let directory = self.directory(&s)?;
            for thread in result["data"].as_array().into_iter().flatten() {
                let Some(thread_id) = thread["id"].as_str() else {
                    continue;
                };
                if visibility.internal(&store, Some(thread_id)) { continue; }
                let owner = directory.resolve_write(&ThreadKey {
                    computer_id: self.config.computer_id.clone(),
                    config_store_id: store.clone(),
                    native_thread_id: thread_id.into(),
                });
                let selected = owner.as_ref().map(|o| o.runtime_id.as_str()).unwrap_or(&id);
                let source = s
                    .runtimes
                    .get(selected)
                    .map(|r| r.source.as_str())
                    .unwrap_or("cli");
                let mut row = json!({"id":thread_id,"runtimeId":selected,"ownerRuntimeId":owner.as_ref().ok().map(|o|o.runtime_id.as_str()),"nativeSource":thread["source"],"preferredMode":access.default_mode,"configStoreId":store,"source":source,"name":thread["name"],"preview":thread["preview"],"cwd":thread["cwd"],"updatedAt":thread["updatedAt"],"status":thread["status"],"conflict":matches!(owner,Err(ResolveError::AmbiguousOwners|ResolveError::UncertainOwner)),"ownershipReason":session_access::ownership_reason(&owner)});
                row.as_object_mut().unwrap().extend(
                    crate::permissions::thread_metadata(thread)
                        .as_object()
                        .unwrap()
                        .clone(),
                );
                if let Some(agent) = &agent {
                    row["agent"] = json!(agent);
                    row["preferredMode"] = json!("cli");
                    // Brought in from a session the agent kept of a conversation begun elsewhere.
                    if thread["imported"] == true {
                        row["imported"] = json!(true);
                    }
                }
                data.push(row);
            }
        }
        data.sort_by(|a, b| b["updatedAt"].as_i64().cmp(&a["updatedAt"].as_i64()));
        let state = self.state.lock().await;
        let internal = self.coordinator_visibility()?.metadata(&state, None);
        Ok(json!({"data":data,"errors":errors,"nextCursor":if more{Value::Object(next)}else{Value::Null},"assistantInternalThreads":internal,
            "hiddenThreads":internal["hiddenThreads"],"hiddenThreadsAuthoritative":internal["authoritative"]}))
    }
}

fn validate_approval(event: &Value, response: &Value) -> Result<()> {
    let object = response
        .as_object()
        .context("Approval response must be an object")?;
    match event["method"].as_str() {
        Some("item/commandExecution/requestApproval" | "item/fileChange/requestApproval") => {
            if object.len() != 1
                || !matches!(
                    response["decision"].as_str(),
                    Some("accept" | "acceptForSession" | "decline" | "cancel")
                )
            {
                bail!("Unsupported approval decision")
            }
            if let Some(available) = event["params"]["availableDecisions"].as_array()
                && !available.contains(&response["decision"])
            {
                bail!("Decision is not offered by native runtime")
            }
        }
        Some("item/tool/requestUserInput") => {
            if object.len() != 1 {
                bail!("Unsupported question response")
            };
            let answers = response["answers"].as_object().context("Missing answers")?;
            let questions = event["params"]["questions"]
                .as_array()
                .context("Native questions unavailable")?;
            if answers.len() != questions.len() {
                bail!("Answer every native question")
            }
            for q in questions {
                let id = field(q, "id")?;
                let answer = &answers[id];
                if answer.as_object().is_none_or(|a| a.len() != 1) {
                    bail!("Invalid question answer")
                };
                let texts = answer["answers"].as_array().context("Invalid answers")?;
                if texts.is_empty()
                    || texts.len() > 32
                    || texts
                        .iter()
                        .any(|v| v.as_str().is_none_or(|t| t.len() > 65536))
                {
                    bail!("Invalid answer text")
                }
            }
        }
        Some(crate::mcp_consent::METHOD) => crate::mcp_consent::validate(&event["params"], response)?,
        _ => bail!("Complete this interaction on desktop"),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #[tokio::test]
    async fn reattached_question_token_cannot_replay_unconfirmed_answer() {
        let (dir,b)=fixture().await;
        b.save_devices(&*b.state.lock().await).unwrap();
        let mut native=peer(&b,"old","cli").await;
        let mut events=b.subscribe();
        let question=json!({"id":7,"method":"item/tool/requestUserInput","params":{
            "threadId":"t","turnId":"u","itemId":"i","questions":[{"id":"q"}]
        }});
        native.send(question.clone()).await;events.recv().await.unwrap();
        let token=b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
        b.request("phone","approvals/respond",json!({"commandId":"original","runtimeId":"old","requestId":token,"response":{"answers":{"q":{"answers":["chosen"]}}}})).await.unwrap();
        native.recv().await;
        let (restored,rx)=Broker::open(b.config.clone(),dir.path().into()).unwrap();
        tokio::spawn(restored.clone().receive_events(rx));
        let mut reattached=peer(&restored,"new","cli").await;
        let mut restored_events=restored.subscribe();
        reattached.send(question).await;restored_events.recv().await.unwrap();
        let pending=restored.sync(&json!({})).await.unwrap()["pendingRequests"][0].clone();
        assert_eq!(pending["deliveryPending"],true);
        assert_ne!(pending["event"]["id"],token);
        let duplicate=restored.request("phone","approvals/respond",json!({"commandId":"duplicate","runtimeId":"new","requestId":pending["event"]["id"],"response":{"answers":{"q":{"answers":["chosen"]}}}})).await.unwrap_err();
        assert_eq!(crate::error::code(&duplicate),Code::Unknown);
        reattached.assert_idle().await;
    }
    #[tokio::test]
    async fn question_receipt_requires_native_answer_and_survives_restart_without_replay() {
        for (native_answers, expected_status, expected_phase) in [
            (json!({"q":{"answers":["phone choice"]}}), "accepted", "confirmed"),
            (json!({"q":{"answers":["desktop choice"]}}), "rejected", "answered_elsewhere"),
            (json!({}), "rejected", "cancelled"),
        ] {
            let (dir, b) = fixture().await;
            b.save_devices(&*b.state.lock().await).unwrap();
            let mut native = peer(&b, "a", "desktop").await;
            let mut events = b.subscribe();
            native.send(json!({"id":7,"method":"item/tool/requestUserInput","params":{
                "threadId":"t","turnId":"u","itemId":"i","questions":[{"id":"q","question":"Choose","isSecret":false}]
            }})).await;
            events.recv().await.unwrap();
            let token=b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
            let response=json!({"answers":{"q":{"answers":["phone choice"]}}});
            let params=json!({"commandId":"answer","runtimeId":"a","requestId":token,"response":response});
            assert_eq!(b.request("phone","approvals/respond",params.clone()).await.unwrap()["status"],"submitted");
            assert_eq!(native.recv().await["result"],response);
            native.send(json!({"method":"serverRequest/resolved","params":{"threadId":"t","requestId":7}})).await;
            events.recv().await.unwrap();
            let pending=b.request("phone","commands/status",json!({"commandId":"answer"})).await.unwrap();
            assert_eq!(pending["status"],"unknown");
            assert_eq!(pending["delivery"]["phase"],"awaiting_confirmation");
            native.send(json!({"method":"item/completed","params":{"threadId":"t","turnId":"u","item":{
                "id":"i","type":"dynamicToolCall","tool":"functions.request_user_input","status":"completed","success":true,
                "contentItems":[{"type":"inputText","text":json!({"answers":native_answers}).to_string()}]
            }}})).await;
            tokio::time::timeout(Duration::from_secs(2), async {
                loop {
                    let event=events.recv().await.unwrap();
                    if event["params"]["event"]["method"]=="item/completed" {break;}
                }
            }).await.unwrap();
            let result=b.request("phone","commands/status",json!({"commandId":"answer"})).await.unwrap();
            assert_eq!(result["status"],expected_status,"fixture receipt: {result}");
            assert_eq!(result["delivery"]["phase"],expected_phase);
            let (restored, _)=Broker::open(b.config.clone(),dir.path().into()).unwrap();
            assert_eq!(restored.request("phone","commands/status",json!({"commandId":"answer"})).await.unwrap()["status"],expected_status);
            let _=b.request("phone","approvals/respond",params).await;
            native.assert_idle().await;
        }
    }
    #[tokio::test]
    async fn settings_replacement_rejects_old_response_and_wrong_thread_metadata() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "r", "cli").await;
        let old_task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request(
                    "phone",
                    "thread/settings/read",
                    json!({"runtimeId":"r","threadId":"t"}),
                )
                .await
            }
        });
        let old_read = old.recv().await;
        old.offline();
        let mut current = peer(&b, "r", "cli").await;
        old.reply(&old_read, json!({"thread":{"id":"t","model":"old"}}))
            .await;
        assert!(finish(old_task).await.is_err());
        let task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request(
                    "phone",
                    "thread/settings/read",
                    json!({"runtimeId":"r","threadId":"t"}),
                )
                .await
            }
        });
        let read = current.recv().await;
        current
            .reply(&read, json!({"thread":{"id":"other","model":"wrong"}}))
            .await;
        assert!(finish(task).await.is_err());
        let s = b.state.lock().await;
        assert_eq!(s.runtimes["r"].settings.read("t")["known"], false);
        assert_eq!(s.runtimes["r"].settings.read("other")["known"], false);
    }
    #[tokio::test]
    async fn settings_helper_reads_historical_metadata_without_loading_thread() {
        for source in ["cli", "desktop"] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "r", source).await;
            let task = tokio::spawn({
                let b = b.clone();
                async move {
                    b.request(
                        "phone",
                        "thread/settings/read",
                        json!({"runtimeId":"r","threadId":"history"}),
                    )
                    .await
                }
            });
            if source == "desktop" {
                let request = native.recv().await;
                assert_eq!(request["method"], "pocket/threadSettings");
                assert_eq!(request["params"], json!({"threadId":"history"}));
                native
                    .reply(
                        &request,
                        json!({"threadId":"history","known":false,"settings":{}}),
                    )
                    .await;
            }
            let request = native.recv().await;
            assert_eq!(request["method"], "thread/read");
            assert_eq!(
                request["params"],
                json!({"threadId":"history","includeTurns":false})
            );
            native.reply(&request, json!({"thread":{"id":"history","model":"persisted","reasoningEffort":null,"cwd":"private","turns":[{"model":"content"}]},"config":{"apiKey":"private"}})).await;
            assert_eq!(
                finish(task).await.unwrap(),
                json!({"runtimeId":"r","threadId":"history","known":true,"settings":{"model":"persisted","effort":null}})
            );
            assert!(
                !b.state.lock().await.runtimes["r"]
                    .loaded
                    .contains("history")
            );
        }
    }
    #[tokio::test]
    async fn settings_late_read_cannot_replace_new_event_or_another_runtime() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "a", "cli").await;
        let _other = peer(&b, "b", "cli").await;
        let task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request(
                    "phone",
                    "thread/settings/read",
                    json!({"runtimeId":"a","threadId":"t"}),
                )
                .await
            }
        });
        let read = native.recv().await;
        native.send(json!({"method":"thread/settings/updated","params":{"threadId":"t","threadSettings":{"model":"new","effort":"ultra","collaborationMode":{"mode":"plan","settings":{"model":"new","reasoning_effort":"ultra","developer_instructions":"private"}},"permissions":"all","cwd":"private"}}})).await;
        native
            .reply(
                &read,
                json!({"thread":{"id":"t","model":"old","reasoningEffort":"low"}}),
            )
            .await;
        let value = finish(task).await.unwrap();
        assert_eq!(
            value["settings"],
            json!({"model":"new","effort":"ultra","collaborationMode":{"mode":"plan","settings":{"model":"new","reasoning_effort":"ultra"}}})
        );
        let s = b.state.lock().await;
        assert_eq!(s.runtimes["b"].settings.read("t")["known"], false);
        assert_eq!(s.runtimes["a"].settings.read("other")["known"], false);
        let cursor = s.runtimes["a"].journal.cursor();
        if let Replay::Events(events) = s.runtimes["a"].journal.replay(&Cursor {
            sequence: 0,
            ..cursor
        }) {
            assert_eq!(events.len(), 1);
            assert_eq!(events[0].event.native_thread_id.as_deref(), Some("t"));
            assert_eq!(
                events[0].event.payload["params"]["threadSettings"],
                value["settings"]
            );
        } else {
            panic!("retained settings notification");
        }
    }
    #[tokio::test]
    async fn settings_bridge_cache_recovers_plan_on_reconnect() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "r", "desktop").await;
        for effort in ["high", "ultra"] {
            let task = tokio::spawn({
                let b = b.clone();
                async move {
                    b.request(
                        "phone",
                        "thread/settings/read",
                        json!({"runtimeId":"r","threadId":"t"}),
                    )
                    .await
                }
            });
            let read = native.recv().await;
            assert_eq!(read["method"], "pocket/threadSettings");
            native.reply(&read, json!({"threadId":"t","known":true,"settings":{"model":"model","effort":effort,"collaborationMode":{"mode":"plan","settings":{"model":"model","reasoning_effort":effort,"developer_instructions":"private"}},"sandboxPolicy":{"type":"dangerFullAccess"}}})).await;
            let result = finish(task).await.unwrap();
            assert_eq!(
                result["settings"],
                json!({"model":"model","effort":effort,"collaborationMode":{"mode":"plan","settings":{"model":"model","reasoning_effort":effort}},"sandboxPolicy":{"type":"dangerFullAccess","hasAdditionalWritableRoots":false}})
            );
        }
    }
    #[tokio::test]
    async fn settings_helper_without_evidence_is_unknown_and_never_starts_native_work() {
        let (_dir, b) = fixture().await;
        let _peer = peer(&b, "runtime", "cli").await;
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("runtime")
            .unwrap()
            .capabilities = Default::default();
        let result = b
            .request(
                "phone",
                "thread/settings/read",
                json!({"runtimeId":"runtime","threadId":"history"}),
            )
            .await
            .unwrap();
        assert_eq!(
            result,
            json!({"runtimeId":"runtime","threadId":"history","settings":{},"known":false})
        );
        assert!(
            b.request(
                "absent",
                "thread/settings/read",
                json!({"runtimeId":"runtime","threadId":"history"})
            )
            .await
            .is_err()
        );
        assert!(
            b.request(
                "phone",
                "thread/settings/read",
                json!({"runtimeId":"runtime","threadId":"history","permissions":"all"})
            )
            .await
            .is_err()
        );
    }
    use super::*;
    use crate::native::test_peer::{self, Peer};
    #[test]
    fn history_snapshots_keep_only_the_tail_of_long_command_output() {
        let long = format!("{}中文结尾", "x".repeat(HISTORY_OUTPUT_TAIL * 3));
        let item = |output: &str| json!({"type":"commandExecution","id":"c","command":"make","aggregatedOutput":output});
        let mut page = json!({"data":[{"items":[item(&long), item("short"), {"type":"agentMessage","text":long}]}]});
        let mut read = json!({"thread":{"turns":[{"items":[item(&long)]}]}});
        trim_history_outputs(&mut page);
        trim_history_outputs(&mut read);
        let first = &page["data"][0]["items"][0];
        let kept = first["aggregatedOutput"].as_str().unwrap();
        assert_eq!(kept.chars().count(), HISTORY_OUTPUT_TAIL);
        assert!(kept.ends_with("中文结尾"));
        assert_eq!(first["pocketOutputTruncated"], true);
        assert_eq!(first["command"], "make");
        assert_eq!(page["data"][0]["items"][1]["aggregatedOutput"], "short");
        assert!(
            page["data"][0]["items"][1]
                .get("pocketOutputTruncated")
                .is_none()
        );
        // Only command output is shortened; prose is never cut.
        assert_eq!(
            page["data"][0]["items"][2]["text"].as_str().unwrap().len(),
            long.len()
        );
        assert_eq!(
            read["thread"]["turns"][0]["items"][0]["pocketOutputTruncated"],
            true
        );
    }
    #[tokio::test]
    async fn v02_ping_and_diagnostics_are_authenticated() {
        let (_dir, b) = fixture().await;
        assert!(b.request("absent", "ping", json!({})).await.is_err());
        let ping = b.request("phone", "ping", json!({})).await.unwrap();
        assert_eq!(ping["ok"], true);
        assert_eq!(ping["connection"]["connected"], false);
        let status = b.request("phone", "diagnostics", json!({})).await.unwrap();
        assert_eq!(status["protocol"], 1);
        assert!(status["discoveryErrors"].is_array());
    }
    #[tokio::test]
    async fn v02_push_rpc_uses_authenticated_identity_and_durable_registration() {
        let (_dir, b) = fixture().await;
        let status = b.request("phone", "push/status", json!({})).await.unwrap();
        assert!(status["configured"].is_boolean());
        assert!(
            b.hello().await["capabilities"]
                .as_array()
                .unwrap()
                .contains(&json!("push/resolve"))
        );
        assert_eq!(
            b.request(
                "phone",
                "push/presence",
                json!({"foreground":true,"threadId":"t"})
            )
            .await
            .unwrap()["ok"],
            true
        );
        for method in [
            "push/register",
            "push/presence",
            "push/resolve",
            "push/unregister",
        ] {
            assert!(b.request("other", method, json!({})).await.is_err());
            assert!(
                b.request(
                    "phone",
                    method,
                    json!({"deviceId":"other","token":"token","commandId":"id"})
                )
                .await
                .is_err()
            );
        }
        assert!(
            b.request("phone", "push/register", json!({"token":"token"}))
                .await
                .is_err()
        );
    }
    #[test]
    fn v02_push_registration_validates_provider_before_dispatch() {
        assert!(validate_push("push/register", &json!({"token":"legacy","commandId":"once"})).is_ok());
        assert!(validate_push("push/register", &json!({"token":"ab".repeat(32),"commandId":"once","provider":"apns","environment":"production"})).is_ok());
        for extra in [json!({"provider":null}),json!({"provider":"apns"}),json!({"provider":"apns","environment":"development"}),json!({"provider":"huawei","environment":"sandbox"}),json!({"provider":4}),json!({"environment":false})] {
            let mut request=json!({"token":"ab".repeat(32),"commandId":"once"});
            request.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            assert!(validate_push("push/register", &request).is_err());
        }
    }
    #[tokio::test]
    async fn v02_references_filter_disabled_and_foreign_catalog_entries() {
        let (dir, b) = fixture().await;
        let root = dir.path().join("workspace");
        std::fs::create_dir(&root).unwrap();
        std::fs::write(root.join("file.txt"), "text").unwrap();
        let mut native = peer(&b, "a", "desktop").await;
        let task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request(
                    "phone",
                    "references/list",
                    json!({"runtimeId":"a","threadId":"t"}),
                )
                .await
            }
        });
        let proof = native.recv().await;
        native
            .reply(&proof, json!({"thread":{"id":"t","cwd":root}}))
            .await;
        let skills = native.recv().await;
        assert_eq!(skills["method"], "skills/list");
        let root = dunce::canonicalize(root).unwrap();
        assert_eq!(skills["params"]["cwds"], json!([root]));
        native.reply(&skills,json!({"data":[{"cwd":root,"skills":[{"name":"review","path":"C:/skills/review/SKILL.md","description":"Review source changes","enabled":true},{"name":"disabled","path":"secret","enabled":false}]},{"cwd":"C:/foreign","skills":[{"name":"foreign","path":"private","enabled":true}]}]})).await;
        let plugins = native.recv().await;
        assert_eq!(plugins["method"], "plugin/list");
        assert_eq!(plugins["params"]["forceRefetch"], false);
        native.reply(&plugins,json!({"marketplaces":[{"plugins":[{"id":"installed","installed":true,"enabled":true,"name":"Plugin"}]}]})).await;
        let result = finish(task).await.unwrap();
        assert_eq!(result["data"].as_array().unwrap().len(), 2);
        assert_eq!(result["data"][0]["type"], "file");
        assert_eq!(result["data"][1]["name"], "review");
        assert_eq!(result["data"][1]["description"], "Review source changes");
        assert!(
            result["unsupported"]
                .as_array()
                .unwrap()
                .contains(&json!("plugin/list"))
        );
        let hello = b.hello().await;
        for name in ["workspace/list", "workspace/read", "references/list"] {
            assert!(
                hello["runtimes"][0]["capabilities"]
                    .as_array()
                    .unwrap()
                    .contains(&json!(name))
            );
        }
    }
    #[tokio::test]
    async fn v02_queue_disconnect_and_invalid_fork_remain_unknown_without_replay() {
        for method in ["thread/queue/start", "thread/fork"] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "a", "desktop").await;
            let params = json!({"runtimeId":"a","method":method,"params":{"threadId":"t"},"commandId":"uncertain"});
            let task = tokio::spawn({
                let b = b.clone();
                let p = params.clone();
                async move { b.request("phone", "codex/request", p).await }
            });
            loaded(&mut native, &["t"]).await;
            let sent = native.recv().await;
            assert_eq!(sent["method"], method);
            if method == "thread/fork" {
                native.reply(&sent, json!({"thread":{"id":"t"}})).await;
            } else {
                native.offline();
                drop(native);
            }
            assert_eq!(
                crate::session::reply(json!("x"), finish(task).await)["error"]["code"],
                "unknown"
            );
            assert_eq!(
                b.request("phone", "commands/status", json!({"commandId":"uncertain"}))
                    .await
                    .unwrap()["status"],
                "unknown"
            );
            assert_eq!(
                crate::session::reply(
                    json!("x"),
                    b.request("phone", "codex/request", params).await
                )["error"]["code"],
                "unknown"
            );
        }
    }
    #[tokio::test]
    async fn v02_unverified_advanced_method_never_dispatches() {
        let (_dir, b) = fixture().await;
        let _native = peer(&b, "a", "desktop").await;
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("a")
            .unwrap()
            .capabilities = Default::default();
        let result=b.request("phone","codex/request",json!({"runtimeId":"a","method":"thread/queue/start","params":{"threadId":"t"},"commandId":"blocked"})).await;
        assert!(result.is_err());
        let hello = b.hello().await;
        assert!(
            !hello["runtimes"][0]["capabilities"]
                .as_array()
                .unwrap()
                .contains(&json!("thread/queue/start"))
        );
        assert!(
            !hello["runtimes"][0]["capabilities"]
                .as_array()
                .unwrap()
                .contains(&json!("workspace/read"))
        );
    }
    #[tokio::test]
    async fn v02_fast_requires_selected_threads_model_catalog_tier() {
        for supported in [true, false] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "a", "desktop").await;
            let task = tokio::spawn({
                let b = b.clone();
                async move {
                    b.request("phone","codex/request",json!({"runtimeId":"a","commandId":"fast","method":"thread/settings/update","params":{"threadId":"t","serviceTier":"fast"}})).await
                }
            });
            let read = native.recv().await;
            assert_eq!(read["method"], "thread/read");
            native
                .reply(&read, json!({"thread":{"id":"t","model":"selected"}}))
                .await;
            let models = native.recv().await;
            assert_eq!(models["method"], "model/list");
            native.reply(&models,json!({"data":[{"model":"different","serviceTiers":[{"id":"fast"}]},{"model":"selected","serviceTiers":if supported{json!([{"id":"fast"}])}else{json!([])}}],"nextCursor":null})).await;
            if supported {
                loaded(&mut native, &["t"]).await;
                let sent = native.recv().await;
                assert_eq!(sent["method"], "thread/settings/update");
                native.reply(&sent, json!({})).await;
            }
            assert_eq!(finish(task).await.is_ok(), supported);
        }
    }
    #[tokio::test]
    async fn v02_native_mutations_keep_ids_and_fork_ownership() {
        for (method, params) in [
            (
                "thread/queue/add",
                json!({"threadId":"t","clientUserMessageId":"m","input":[]}),
            ),
            (
                "thread/queue/update",
                json!({"threadId":"t","queuedSubmissionId":"q","input":[]}),
            ),
            (
                "thread/queue/delete",
                json!({"threadId":"t","queuedSubmissionId":"q"}),
            ),
            (
                "thread/queue/reorder",
                json!({"threadId":"t","queuedSubmissionIds":["q2","q"]}),
            ),
            (
                "thread/queue/start",
                json!({"threadId":"t","queuedSubmissionId":"q"}),
            ),
            (
                "thread/goal/set",
                json!({"threadId":"t","objective":"work","origin":"user"}),
            ),
            ("thread/goal/clear", json!({"threadId":"t","origin":"user"})),
            ("thread/compact/start", json!({"threadId":"t"})),
            (
                "thread/settings/update",
                json!({"threadId":"t","serviceTier":null}),
            ),
            (
                "thread/fork",
                json!({"threadId":"t","attachToSource":true,"beforeTurnId":"turn"}),
            ),
        ] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "a", "desktop").await;
            let request =
                json!({"runtimeId":"a","commandId":"once","method":method,"params":params});
            let task = tokio::spawn({
                let b = b.clone();
                let request = request.clone();
                async move { b.request("phone", "codex/request", request).await }
            });
            loaded(&mut native, &["t"]).await;
            let sent = native.recv().await;
            assert_eq!(sent["method"], method);
            assert_eq!(sent["params"], params);
            let result = if method == "thread/fork" {
                json!({"thread":{"id":"fork-new"}})
            } else {
                json!({"native":true})
            };
            native.reply(&sent, result.clone()).await;
            assert_eq!(finish(task).await.unwrap(), result);
            assert_eq!(
                b.request("phone", "codex/request", request).await.unwrap(),
                result
            );
            if method == "thread/fork" {
                assert!(
                    b.state.lock().await.runtimes["a"]
                        .loaded
                        .contains("fork-new")
                );
            }
        }
    }
    #[tokio::test]
    async fn v02_workspace_requires_exact_native_thread_and_rejects_client_roots() {
        let (dir, b) = fixture().await;
        let root = dir.path().join("workspace");
        std::fs::create_dir(&root).unwrap();
        std::fs::write(root.join("file.txt"), "bounded text").unwrap();
        let mut native = peer(&b, "a", "desktop").await;
        for mismatch in [false, true] {
            let task = tokio::spawn({
                let b = b.clone();
                async move {
                    b.request(
                        "phone",
                        "workspace/read",
                        json!({"runtimeId":"a","threadId":"t","path":"file.txt"}),
                    )
                    .await
                }
            });
            let proof = native.recv().await;
            assert_eq!(proof["method"], "thread/read");
            assert_eq!(
                proof["params"],
                json!({"threadId":"t","includeTurns":false})
            );
            native
                .reply(
                    &proof,
                    json!({"thread":{"id":if mismatch{"other"}else{"t"},"cwd":root}}),
                )
                .await;
            let result = finish(task).await;
            if mismatch {
                assert!(result.is_err());
            } else {
                assert_eq!(result.unwrap()["text"], "bounded text");
            }
        }
        assert!(
            b.request(
                "phone",
                "workspace/list",
                json!({"runtimeId":"a","threadId":"t","roots":[dir.path()]})
            )
            .await
            .is_err()
        );
    }
    #[tokio::test]
    async fn quota_is_authenticated_gated_and_does_not_hold_the_event_lock() {
        let (_dir, b) = fixture().await;
        assert_eq!(
            crate::error::code(
                &b.request("stranger", "quota/sources", json!({"runtimeId":"a"}))
                    .await
                    .unwrap_err()
            ),
            Code::Revoked
        );
        let mut peer = peer(&b, "a", "cli").await;
        {
            let mut state = b.state.lock().await;
            let c = &mut state.runtimes.get_mut("a").unwrap().capabilities;
            c.0.insert("account/rateLimits/read".into(), Default::default());
            c.0.remove("config/read");
        }
        let list = b
            .request("phone", "quota/sources", json!({"runtimeId":"a"}))
            .await
            .unwrap();
        let id = list["sources"][0]["id"].clone();
        let hello = b.hello().await;
        for method in ["quota/sources", "quota/read"] {
            assert!(
                hello["capabilities"]
                    .as_array()
                    .unwrap()
                    .contains(&json!(method))
            );
            assert!(
                hello["runtimes"][0]["capabilities"]
                    .as_array()
                    .unwrap()
                    .contains(&json!(method))
            );
        }
        let reading = tokio::spawn({
            let b = b.clone();
            let id = id.clone();
            async move {
                b.request(
                    "phone",
                    "quota/read",
                    json!({"runtimeId":"a","sourceId":id,"refresh":true}),
                )
                .await
            }
        });
        let req = peer.recv().await;
        assert_eq!(req["method"], "account/rateLimits/read");
        assert_eq!(
            tokio::time::timeout(
                Duration::from_millis(100),
                b.request("phone", "ping", json!({}))
            )
            .await
            .unwrap()
            .unwrap()["ok"],
            true
        );
        let connection = b.state.lock().await.runtimes["a"].connection_id.clone();
        let mut notifications = b.subscribe();
        b.native_events.send(NativeEvent::Message{runtime_id:"a".into(),connection_id:connection.clone(),value:json!({"method":"account/rateLimits/updated","params":{"rateLimits":{"primary":{"usedPercent":17,"resetsAt":1794000000}}}})}).await.unwrap();
        let event = tokio::time::timeout(Duration::from_millis(200), notifications.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(event["method"], "quota/updated");
        assert_eq!(event["params"]["items"][0]["usedPercent"], 17.0);
        peer.send(json!({"id":req["id"],"error":{"message":"must-not-escape"}}))
            .await;
        let response = reading.await.unwrap().unwrap();
        assert_eq!(response["status"], "ok");
        assert_eq!(response["items"][0]["usedPercent"], 17.0);
        for m in ["account/rateLimits/read", "config/read"] {
            assert!(
                b.request(
                    "phone",
                    "codex/request",
                    json!({"runtimeId":"a","method":m,"params":{}})
                )
                .await
                .is_err()
            );
        }
        assert!(
            b.request(
                "phone",
                "quota/read",
                json!({"runtimeId":"a","sourceId":id,"script":"bad"})
            )
            .await
            .is_err()
        );
        assert_eq!(
            b.request("phone", "ping", json!({})).await.unwrap()["ok"],
            true
        );
    }

    pub(super) async fn fixture() -> (tempfile::TempDir, Arc<Broker>) {
        let dir = tempfile::tempdir().unwrap();
        let mut config = Config::create("wss://example.org/pocket".into()).unwrap();
        config.codex_homes=vec![dir.path().to_owned()];
        config.runtime_directories=vec![dir.path().join("runtimes")];
        let (b, rx) = Broker::open(config, dir.path().into()).unwrap();
        b.state
            .lock()
            .await
            .devices
            .add("phone".into(), "Phone".into(), "secret", storage::now())
            .unwrap();
        tokio::spawn(b.clone().receive_events(rx));
        (dir, b)
    }
    pub(super) async fn peer(b: &Broker, id: &str, source: &str) -> Peer {
        peer_with_process(b, id, source, None).await
    }
    async fn peer_with_process(
        b: &Broker,
        id: &str,
        source: &str,
        process: Option<NativeProcess>,
    ) -> Peer {
        let (mut c, mut p) =
            test_peer::connect(id, source, &b.state_dir, b.native_events.clone()).await;
        c.native_process = process;
        if source == "desktop" {
            let register = b.add_runtime(c);
            let snapshot = async {
                let request = p.recv().await;
                assert_eq!(request["method"], "pocket/approvals/list");
                p.reply(&request, json!({"data":[]})).await;
            };
            let (result, _) = tokio::join!(register, snapshot);
            result.unwrap();
        } else {
            b.add_runtime(c).await.unwrap();
        }
        p
    }
    pub(super) async fn loaded(p: &mut Peer, ids: &[&str]) {
        let request = p.recv().await;
        assert_eq!(request["method"], "thread/loaded/list");
        p.reply(&request, json!({"data":ids,"nextCursor":null}))
            .await;
    }
    #[cfg(windows)]
    #[test]
    fn native_lifetime_child() {
        if std::env::var_os("POCKET_TEST_NATIVE_LIFETIME").is_some() {
            let _ = std::io::copy(&mut std::io::stdin(), &mut std::io::sink());
        }
    }
    #[cfg(windows)]
    #[tokio::test]
    async fn persisted_native_claim_blocks_live_engine_but_releases_after_verified_exit() {
        use pocket_core::native_process::NativeProcess;
        use std::{
            os::windows::process::CommandExt,
            process::{Child, Command, Stdio},
        };
        struct Disposable(Child);
        impl Drop for Disposable {
            fn drop(&mut self) {
                let _ = self.0.kill();
                let _ = self.0.wait();
            }
        }
        for source in ["desktop", "cli"] {
            let mut child = Disposable(
                Command::new(std::env::current_exe().unwrap())
                    .args(["--exact", "broker::tests::native_lifetime_child"])
                    .env("POCKET_TEST_NATIVE_LIFETIME", "1")
                    .stdin(Stdio::piped())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .creation_flags(0x08000000)
                    .spawn()
                    .unwrap(),
            );
            let identity = NativeProcess::capture(child.0.id()).unwrap();
            let (dir, original) = fixture().await;
            original
                .save_devices(&*original.state.lock().await)
                .unwrap();
            let mut old =
                peer_with_process(&original, "old-native-uuid", source, Some(identity.clone()))
                    .await;
            let mut observed = original.subscribe();
            old.send(json!({"method":"thread/started","params":{"thread":{"id":"history"}}}))
                .await;
            observed.recv().await.unwrap();
            let generation = original.state.lock().await.runtimes["old-native-uuid"]
                .connection_id
                .clone();
            old.offline();
            original
                .native_events
                .send(NativeEvent::Disconnected {
                    runtime_id: "old-native-uuid".into(),
                    connection_id: generation.clone(),
                })
                .await
                .unwrap();
            event_barrier(&original, "old-native-uuid", &generation).await;
            let claims: Value =
                serde_json::from_slice(&std::fs::read(dir.path().join("ownership.json")).unwrap())
                    .unwrap();
            assert_eq!(claims[0]["native_process"], json!(identity));
            let (b, rx) = Broker::open(original.config.clone(), dir.path().into()).unwrap();
            tokio::spawn(b.clone().receive_events(rx));
            let mut new = peer(&b, "a", source).await;
            let task = resume(b.clone());
            loaded(&mut new, &[]).await;
            let error = finish(task).await.unwrap_err();
            assert_eq!(crate::error::code(&error), Code::Rejected);
            assert!(
                child.0.try_wait().unwrap().is_none(),
                "old native is still alive despite helper restart"
            );
            child.0.kill().unwrap();
            child.0.wait().unwrap();
            let mut task = tokio::spawn({
                let b = b.clone();
                async move {
                    b.request("phone", "codex/request", json!({"commandId":"after-native-exit","runtimeId":"a","method":"thread/resume","params":{"threadId":"history","excludeTurns":true}})).await
                }
            });
            loaded(&mut new, &[]).await;
            let read = tokio::select! {
                result = &mut task => panic!("verified native exit must permit exact-ID history proof: {result:?}"),
                request = new.recv() => request,
            };
            assert_eq!(read["method"], "thread/read");
            assert_eq!(
                read["params"],
                json!({"threadId":"history","includeTurns":false})
            );
            new.reply(&read, json!({"thread":{"id":"history"}})).await;
            loaded(&mut new, &[]).await;
            let resumed = new.recv().await;
            assert_eq!(resumed["method"], "thread/resume");
            assert_eq!(
                resumed["params"],
                json!({"threadId":"history","excludeTurns":true})
            );
            new.reply(&resumed, json!({"thread":{"id":"history"}}))
                .await;
            assert!(finish(task).await.is_ok());
            let persisted: Value =
                serde_json::from_slice(&std::fs::read(dir.path().join("ownership.json")).unwrap())
                    .unwrap();
            assert!(
                persisted
                    .as_array()
                    .unwrap()
                    .iter()
                    .all(|claim| claim["id"]["runtime_id"] != "old-native-uuid")
            );
        }
    }
    fn resume(b: Arc<Broker>) -> tokio::task::JoinHandle<Result<Value>> {
        tokio::spawn(async move {
            b.request("phone", "codex/request", json!({"commandId":"resume","runtimeId":"a","method":"thread/resume","params":{"threadId":"history","excludeTurns":true}})).await
        })
    }
    pub(super) async fn finish(task: tokio::task::JoinHandle<Result<Value>>) -> Result<Value> {
        tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .expect("broker timeout")
            .unwrap()
    }
    async fn event_barrier(b: &Broker, runtime: &str, connection: &str) {
        let (reply, rx) = tokio::sync::oneshot::channel();
        b.native_events
            .send(NativeEvent::Snapshot {
                runtime_id: runtime.into(),
                connection_id: connection.into(),
                value: json!({}),
                reply,
            })
            .await
            .unwrap();
        rx.await.unwrap().unwrap();
    }

    #[tokio::test]
    async fn inactive_resume_proves_history_then_refreshes_owner_without_changing_native_id() {
        for source in ["desktop", "cli"] {
            let (_dir, b) = fixture().await;
            let mut a = peer(&b, "a", source).await;
            let task = resume(b.clone());
            loaded(&mut a, &[]).await;
            let read = a.recv().await;
            assert_eq!(read["method"], "thread/read");
            assert_eq!(
                read["params"],
                json!({"threadId":"history","includeTurns":false})
            );
            a.reply(&read, json!({"thread":{"id":"history"}})).await;
            loaded(&mut a, &[]).await;
            let request = a.recv().await;
            assert_eq!(request["method"], "thread/resume");
            assert_eq!(
                request["params"],
                json!({"threadId":"history","excludeTurns":true})
            );
            a.reply(&request, json!({"thread":{"id":"history"}})).await;
            assert_eq!(finish(task).await.unwrap()["thread"]["id"], "history");
        }
    }
    #[tokio::test]
    async fn managed_admission_refusal_is_rejected_in_durable_command_ledger() {
        let (dir, broker) = fixture().await;
        let mut native = peer(&broker, "managed", "cli").await;
        let params = json!({"commandId":"blocked-create","runtimeId":"managed","method":"thread/start","params":{"cwd":dir.path()}});
        let task = tokio::spawn({
            let broker = broker.clone();
            let params = params.clone();
            async move { broker.request("phone", "codex/request", params).await }
        });
        loaded(&mut native, &[]).await;
        let request = native.recv().await;
        assert_eq!(request["method"], "thread/start");
        assert_eq!(request["params"]["cwd"], json!(dir.path()));
        native.send(json!({"id":request["id"],"error":{
            "code":"reconciliation_required","notDispatched":true,
            "message":"Runtime scope requires reconciliation before dispatch"}})).await;
        let response = crate::session::reply(json!(1), finish(task).await);
        assert_eq!(response["error"]["code"], "rejected");
        let status = broker.request("phone", "commands/status", json!({"commandId":"blocked-create"})).await.unwrap();
        assert_eq!(status["status"], "rejected");
        let disk: Value = serde_json::from_slice(&std::fs::read(dir.path().join("commands.json")).unwrap()).unwrap();
        let command = disk["entries"].as_array().unwrap().iter()
            .find(|entry| entry["key"]["command_id"] == "blocked-create").unwrap();
        assert!(command["status"].get("Rejected").is_some(), "{command}");
        assert_eq!(crate::session::reply(json!(2), broker.request("phone", "codex/request", params).await)["error"]["code"], "rejected");
        assert!(broker.state.lock().await.runtimes["managed"].rpc.online());
    }

    #[tokio::test]
    async fn dispatched_disconnect_is_unknown_and_native_rejection_is_redacted() {
        for disconnect in [true, false] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "a", "desktop").await;
            let params =
                json!({"commandId":"write","runtimeId":"a","method":"thread/start","params":{}});
            let task = tokio::spawn({
                let b = b.clone();
                let params = params.clone();
                async move { b.request("phone", "codex/request", params).await }
            });
            loaded(&mut native, &[]).await;
            let request = native.recv().await;
            let disk: Value =
                serde_json::from_slice(&std::fs::read(b.state_dir.join("commands.json")).unwrap())
                    .unwrap();
            assert_eq!(disk["entries"][0]["status"], "Submitted");
            if disconnect {
                drop(native);
            } else {
                native
                    .send(json!({"id":request["id"],"error":{"message":"private-path-and-token"}}))
                    .await;
            }
            let response = crate::session::reply(json!(1), finish(task).await);
            assert_eq!(
                response["error"]["code"],
                if disconnect { "unknown" } else { "rejected" }
            );
            assert!(!response.to_string().contains("private-path-and-token"));
            let status = b
                .request("phone", "commands/status", json!({"commandId":"write"}))
                .await
                .unwrap();
            assert_eq!(
                status["status"],
                if disconnect { "unknown" } else { "rejected" }
            );
            assert!(!status.to_string().contains("private-path-and-token"));
            assert_eq!(
                crate::session::reply(json!(2), b.request("phone", "codex/request", params).await)
                    ["error"]["code"],
                response["error"]["code"]
            );
        }
    }
    #[tokio::test]
    async fn dispatched_timeout_stays_unknown_in_ledger_and_wire_reply() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "a", "desktop").await;
        let params =
            json!({"commandId":"timeout","runtimeId":"a","method":"thread/start","params":{}});
        let task = tokio::spawn({
            let b = b.clone();
            let params = params.clone();
            async move { b.request("phone", "codex/request", params).await }
        });
        loaded(&mut native, &[]).await;
        assert_eq!(native.recv().await["method"], "thread/start");
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(91)).await;
        tokio::time::resume();
        let result = crate::session::reply(json!(1), finish(task).await);
        assert_eq!(result["error"]["code"], "unknown");
        assert_eq!(
            b.request("phone", "commands/status", json!({"commandId":"timeout"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            crate::session::reply(json!(2), b.request("phone", "codex/request", params).await)["error"]
                ["code"],
            "unknown"
        );
    }
    #[tokio::test]
    async fn persistence_failures_distinguish_before_and_after_native_dispatch() {
        for dispatched in [false, true] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "a", "desktop").await;
            let params =
                json!({"commandId":"persist","runtimeId":"a","method":"thread/start","params":{}});
            let block_persist = || {
                std::fs::remove_file(b.state_dir.join("commands.json")).unwrap();
                std::fs::create_dir(b.state_dir.join("commands.json")).unwrap();
            };
            let result = if dispatched {
                let task = tokio::spawn({
                    let b = b.clone();
                    let params = params.clone();
                    async move { b.request("phone", "codex/request", params).await }
                });
                loaded(&mut native, &[]).await;
                let request = native.recv().await;
                block_persist();
                native
                    .reply(&request, json!({"thread":{"id":"created"}}))
                    .await;
                finish(task).await
            } else {
                block_persist();
                let result = b.request("phone", "codex/request", params).await;
                assert!(
                    tokio::time::timeout(Duration::from_millis(100), native.recv())
                        .await
                        .is_err()
                );
                result
            };
            assert_eq!(
                crate::session::reply(json!(1), result)["error"]["code"],
                if dispatched { "unknown" } else { "rejected" }
            );
        }
    }
    #[tokio::test]
    async fn terminated_writer_recovers_attachments_and_commands_after_clock_rollback() {
        use base64::{Engine, engine::general_purpose::STANDARD};
        let upload = json!({"commandId":"durable-upload","mime":"image/png","base64":STANDARD.encode(b"\x89PNG\r\n\x1a\nheader")});
        let pending =
            json!({"commandId":"pending","runtimeId":"absent","method":"thread/start","params":{}});
        if let Ok(stage) = std::env::var("POCKET_AGENT_RESTART_STAGE") {
            let root = PathBuf::from(std::env::var_os("POCKET_AGENT_RESTART_STATE").unwrap());
            let (b, _) = Broker::open(Config::load(&root).unwrap(), root.clone()).unwrap();
            if stage == "writer" {
                // Only this disposable process observes a future clock. The
                // reader starts with the real (lower) wall time and a fresh CLOCK.
                storage::observe(storage::now() + 3600);
                let accepted = b
                    .request("phone", "attachment/upload", upload)
                    .await
                    .unwrap();
                let mut s = b.state.lock().await;
                s.ledger
                    .begin(
                        CommandKey {
                            caller_id: "phone".into(),
                            command_id: "pending".into(),
                        },
                        &serde_json::to_vec(&json!({"method":"codex/request","params":pending}))
                            .unwrap(),
                        storage::now(),
                    )
                    .unwrap();
                b.save_ledger(&s).unwrap();
                std::fs::write(
                    root.join("writer-ready.json"),
                    serde_json::to_vec(&json!({"clock":storage::now(),"accepted":accepted}))
                        .unwrap(),
                )
                .unwrap();
                std::future::pending::<()>().await;
            } else {
                assert_eq!(stage, "reader");
                let marker: Value =
                    serde_json::from_slice(&std::fs::read(root.join("writer-ready.json")).unwrap())
                        .unwrap();
                assert!(storage::now() >= marker["clock"].as_u64().unwrap());
                assert_eq!(
                    b.request("phone", "attachment/upload", upload)
                        .await
                        .unwrap(),
                    marker["accepted"]
                );
                let mut input = json!({"input":[{"type":"pocketImage","attachmentId":marker["accepted"]["attachmentId"]}]});
                attachments::translate(&mut input, "phone", &b.state.lock().await.attachments)
                    .unwrap();
                assert_eq!(
                    std::fs::read(input["input"][0]["path"].as_str().unwrap()).unwrap(),
                    b"\x89PNG\r\n\x1a\nheader"
                );
                assert_eq!(
                    crate::session::reply(
                        json!(1),
                        b.request("phone", "codex/request", pending).await
                    )["error"]["code"],
                    "unknown"
                );
                assert_eq!(
                    std::fs::read_dir(root.join("attachments")).unwrap().count(),
                    1
                );
                let disk: Value =
                    serde_json::from_slice(&std::fs::read(root.join("commands.json")).unwrap())
                        .unwrap();
                let pending = disk["entries"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .find(|e| e["key"]["command_id"] == "pending")
                    .unwrap();
                assert_eq!(pending["status"], "Unknown");
            }
            return;
        }
        // Exercise the checkout's NTFS volume, not a different default target.
        let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        config.save(dir.path()).unwrap();
        let (b, _) = Broker::open(config, dir.path().into()).unwrap();
        {
            let mut s = b.state.lock().await;
            s.devices
                .add(
                    "phone".into(),
                    "Phone".into(),
                    "test-secret",
                    storage::now(),
                )
                .unwrap();
            b.save_devices(&s).unwrap();
        }
        drop(b);
        let child = |stage: &str| {
            let mut command = std::process::Command::new(std::env::current_exe().unwrap());
            command.args(["--exact","broker::tests::terminated_writer_recovers_attachments_and_commands_after_clock_rollback","--nocapture"])
                .env("POCKET_AGENT_RESTART_STAGE",stage).env("POCKET_AGENT_RESTART_STATE",dir.path());
            #[cfg(windows)]
            {
                use std::os::windows::process::CommandExt;
                command.creation_flags(0x08000000);
            }
            command
        };
        let mut writer = child("writer")
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
        let ready = dir.path().join("writer-ready.json");
        while !ready.exists()
            && tokio::time::Instant::now() < deadline
            && writer.try_wait().unwrap().is_none()
        {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let _ = writer.kill();
        writer.wait().unwrap();
        assert!(
            ready.exists(),
            "writer did not persist state before termination"
        );
        let reader = child("reader").output().unwrap();
        assert!(
            reader.status.success(),
            "fresh-process recovery failed: {}",
            String::from_utf8_lossy(&reader.stderr)
        );
    }
    #[tokio::test]
    async fn history_proof_cannot_override_a_new_foreign_owner() {
        let (_dir, b) = fixture().await;
        let mut a = peer(&b, "a", "desktop").await;
        let mut other = peer(&b, "z", "desktop").await;
        let task = resume(b.clone());
        loaded(&mut a, &[]).await;
        loaded(&mut other, &[]).await;
        let read = a.recv().await;
        a.reply(&read, json!({"thread":{"id":"history"}})).await;
        loaded(&mut a, &[]).await;
        loaded(&mut other, &["history"]).await;
        assert!(
            finish(task)
                .await
                .unwrap_err()
                .to_string()
                .contains("another runtime")
        );
    }
    #[tokio::test]
    async fn disconnected_owner_blocks_resume_even_with_shared_history() {
        let (_dir, b) = fixture().await;
        let mut target = peer(&b, "a", "cli").await;
        let mut previous = peer(&b, "z", "desktop").await;
        let generation = b.state.lock().await.runtimes["z"].connection_id.clone();
        let mut observed = b.subscribe();
        previous
            .send(json!({"method":"thread/started","params":{"thread":{"id":"history"}}}))
            .await;
        observed.recv().await.unwrap();
        event_barrier(&b, "z", &generation).await;
        previous.offline();
        b.native_events
            .send(NativeEvent::Disconnected {
                runtime_id: "z".into(),
                connection_id: generation.clone(),
            })
            .await
            .unwrap();
        event_barrier(&b, "z", &generation).await;
        let mut task = resume(b.clone());
        loaded(&mut target, &[]).await;
        tokio::select! {
            result=&mut task => { assert!(result.unwrap().is_err()); }
            read=target.recv() => {
                assert_eq!(read["method"],"thread/read");
                target.reply(&read,json!({"thread":{"id":"history"}})).await;
                loaded(&mut target,&[]).await;
                let request=target.recv().await;
                assert_ne!(request["method"],"thread/resume","a lost helper connection did not release the native thread");
            }
        }
    }
    #[tokio::test]
    async fn inactive_history_management_uses_exact_proof_without_loading_or_turns() {
        for source in ["desktop", "cli"] {
            for method in ["thread/name/set", "thread/archive", "thread/unarchive"] {
                let (_dir, b) = fixture().await;
                let mut native = peer(&b, "a", source).await;
                let mut params = json!({"threadId":"history"});
                if method == "thread/name/set" {
                    params["name"] = json!("renamed");
                }
                let mut task = tokio::spawn({
                    let b = b.clone();
                    let params = params.clone();
                    async move {
                        b.request("phone","codex/request",json!({"commandId":"manage","runtimeId":"a","method":method,"params":params})).await
                    }
                });
                loaded(&mut native, &[]).await;
                let proof = tokio::select! {
                    result=&mut task => panic!("inactive management rejected before proof: {:?}",result.unwrap()),
                    request=native.recv()=>request,
                };
                assert_eq!(proof["method"], "thread/read");
                assert_eq!(
                    proof["params"],
                    json!({"threadId":"history","includeTurns":false})
                );
                native
                    .reply(&proof, json!({"thread":{"id":"history"}}))
                    .await;
                loaded(&mut native, &[]).await;
                let request = native.recv().await;
                assert_eq!(request["method"], method);
                assert_eq!(request["params"], params);
                native.reply(&request, json!({})).await;
                finish(task).await.unwrap();
                assert!(b.state.lock().await.runtimes["a"].loaded.is_empty());
            }
        }
    }
    #[tokio::test]
    async fn history_management_rejects_foreign_ambiguous_and_uncertain_owners() {
        for method in ["thread/name/set", "thread/archive", "thread/unarchive"] {
            for kind in ["foreign", "ambiguous", "uncertain"] {
                for after_proof in [false, true] {
                    let (_dir, b) = fixture().await;
                    let mut target = peer(&b, "a", "desktop").await;
                    let mut other = peer(&b, "z", "desktop").await;
                    if !after_proof && kind == "uncertain" {
                        let mut observed = b.subscribe();
                        other.send(json!({"method":"thread/started","params":{"thread":{"id":"history"}}})).await;
                        observed.recv().await.unwrap();
                        other.offline();
                    }
                    let mut params = json!({"threadId":"history"});
                    if method == "thread/name/set" {
                        params["name"] = json!("Renamed history");
                    }
                    let task = tokio::spawn({
                        let b = b.clone();
                        async move {
                            b.request("phone","codex/request",json!({"commandId":"manage","runtimeId":"a","method":method,"params":params})).await
                        }
                    });
                    if after_proof {
                        loaded(&mut target, &[]).await;
                        loaded(&mut other, &[]).await;
                        let proof = target.recv().await;
                        assert_eq!(proof["method"], "thread/read");
                        if kind == "uncertain" {
                            let mut observed = b.subscribe();
                            other.send(json!({"method":"thread/started","params":{"thread":{"id":"history"}}})).await;
                            observed.recv().await.unwrap();
                            other.offline();
                        }
                        target
                            .reply(&proof, json!({"thread":{"id":"history"}}))
                            .await;
                    }
                    loaded(
                        &mut target,
                        if kind == "ambiguous" {
                            &["history"]
                        } else {
                            &[]
                        },
                    )
                    .await;
                    if kind != "uncertain" {
                        loaded(&mut other, &["history"]).await;
                    }
                    assert_eq!(
                        crate::error::code(&finish(task).await.unwrap_err()),
                        if kind == "uncertain" { Code::Rejected } else { Code::ThreadOwnedElsewhere }
                    );
                    assert!(
                        b.state.lock().await.runtimes["a"].loaded.is_empty() || kind == "ambiguous"
                    );
                }
            }
        }
    }
    #[tokio::test]
    async fn unoffered_decline_is_rejected_without_dispatch_and_offered_cancel_keeps_native_id() {
        for native_id in [json!(0), json!(9007199254740993_u64), json!("native/0007")] {
            let (_dir, b) = fixture().await;
            let mut native = peer(&b, "cli-test", "cli").await;
            let mut events = b.subscribe();
            native.send(json!({
                "id":native_id,"method":"item/commandExecution/requestApproval",
                "params":{"threadId":"synthetic-thread","availableDecisions":[
                    "accept",{"acceptWithExecpolicyAmendment":{"execpolicy_amendment":["synthetic"]}},"cancel"
                ]}
            })).await;
            events.recv().await.unwrap();
            let token =
                b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
            let rejected = json!({"commandId":"unoffered","runtimeId":"cli-test","requestId":token,"response":{"decision":"decline"}});
            for _ in 0..2 {
                let error = b
                    .request("phone", "approvals/respond", rejected.clone())
                    .await
                    .unwrap_err();
                assert_eq!(crate::error::code(&error), Code::Rejected);
            }
            assert_eq!(
                b.request("phone", "commands/status", json!({"commandId":"unoffered"}))
                    .await
                    .unwrap()["status"],
                "rejected"
            );
            let pending = b.sync(&json!({})).await.unwrap()["pendingRequests"].clone();
            assert_eq!(pending.as_array().unwrap().len(), 1);
            assert_eq!(pending[0]["event"]["id"], token);
            assert!(
                tokio::time::timeout(Duration::from_millis(30), native.recv())
                    .await
                    .is_err(),
                "a rejected decision must not reach native"
            );

            // A separate, explicitly chosen advertised decision can consume the
            // still-pending token. This is not a retry of the rejected command.
            let cancel = json!({"commandId":"offered","runtimeId":"cli-test","requestId":token,"response":{"decision":"cancel"}});
            assert_eq!(
                b.request("phone", "approvals/respond", cancel.clone())
                    .await
                    .unwrap(),
                json!({"status":"submitted"})
            );
            assert_eq!(
                native.recv().await,
                json!({"id":native_id,"result":{"decision":"cancel"}})
            );
            assert_eq!(
                b.request("phone", "commands/status", json!({"commandId":"offered"}))
                    .await
                    .unwrap()["status"],
                "submitted"
            );
            native.send(json!({"method":"serverRequest/resolved","params":{"threadId":"synthetic-thread","requestId":native_id}})).await;
            events.recv().await.unwrap();
            assert_eq!(
                b.request("phone", "commands/status", json!({"commandId":"offered"}))
                    .await
                    .unwrap()["status"],
                "unknown"
            );
            assert!(
                b.sync(&json!({})).await.unwrap()["pendingRequests"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
            assert_eq!(
                crate::error::code(
                    &b.request("phone", "approvals/respond", cancel)
                        .await
                        .unwrap_err()
                ),
                Code::Unknown
            );
            assert!(
                tokio::time::timeout(Duration::from_millis(30), native.recv())
                    .await
                    .is_err(),
                "an unknown response must not replay"
            );
        }
    }

    #[tokio::test]
    async fn approval_submission_without_native_handling_is_unknown_after_disconnect_and_restart() {
        let (dir, b) = fixture().await;
        b.save_devices(&*b.state.lock().await).unwrap();
        let mut native = peer(&b, "a", "desktop").await;
        let mut events = b.subscribe();
        native.send(json!({"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"t"}})).await;
        events.recv().await.unwrap();
        let token = b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
        let params = json!({"commandId":"withheld","runtimeId":"a","requestId":token,"response":{"decision":"decline"}});
        assert_eq!(
            b.request("phone", "approvals/respond", params.clone())
                .await
                .unwrap()["status"],
            "submitted"
        );
        assert_eq!(native.recv().await["result"], params["response"]);
        // The old wire shape is only an arbitration receipt, never native proof.
        native.send(json!({"method":"pocket/approvalResolved","params":{"requestId":7,"threadId":"t","winner":"thisConnection","response":{"decision":"decline"}}})).await;
        events.recv().await.unwrap();
        assert_eq!(
            b.request("phone", "commands/status", json!({"commandId":"withheld"}))
                .await
                .unwrap()["status"],
            "submitted"
        );
        native
            .send(
                json!({"method":"pocket/approvalResolved","params":{"requestId":7,"threadId":"t"}}),
            )
            .await;
        events.recv().await.unwrap();
        assert!(
            b.sync(&json!({})).await.unwrap()["pendingRequests"]
                .as_array()
                .unwrap()
                .is_empty()
        );
        let mut new_command = params.clone();
        new_command["commandId"] = json!("same-closed-token");
        assert_eq!(
            crate::error::code(
                &b.request("phone", "approvals/respond", new_command)
                    .await
                    .unwrap_err()
            ),
            Code::Rejected
        );
        // A helper crash before a native resolution also restores Submitted as Unknown.
        let (crashed, _) = Broker::open(b.config.clone(), dir.path().into()).unwrap();
        assert_eq!(
            crashed
                .request("phone", "commands/status", json!({"commandId":"withheld"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            crate::error::code(
                &crashed
                    .request("phone", "approvals/respond", params.clone())
                    .await
                    .unwrap_err()
            ),
            Code::Unknown
        );
        drop(crashed);
        // Close the real loopback socket without providing a native resolution.
        drop(native);
        let disconnected = tokio::time::timeout(Duration::from_secs(3), events.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(disconnected["method"], "runtimes/changed");
        assert_eq!(
            b.request("phone", "commands/status", json!({"commandId":"withheld"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            crate::error::code(
                &b.request("phone", "approvals/respond", params.clone())
                    .await
                    .unwrap_err()
            ),
            Code::Unknown
        );
        let (restored, _) = Broker::open(b.config.clone(), dir.path().into()).unwrap();
        assert_eq!(
            restored
                .request("phone", "commands/status", json!({"commandId":"withheld"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
        assert_eq!(
            crate::error::code(
                &restored
                    .request("phone", "approvals/respond", params)
                    .await
                    .unwrap_err()
            ),
            Code::Unknown
        );
    }
    #[tokio::test]
    async fn approval_native_cancel_resolution_remains_unknown_even_with_matching_winner() {
        for (source, receipt, correlated_resolution, matches_response, canceled) in [
            ("desktop", false, false, false, false),
            ("desktop", true, true, true, false),
            ("desktop", true, true, true, true),
            ("desktop", true, true, false, false),
            ("desktop", false, true, true, false),
            ("cli", true, true, true, false),
            ("cli", false, false, false, true),
        ] {
            let (dir, b) = fixture().await;
            b.save_devices(&*b.state.lock().await).unwrap();
            let mut native = peer(&b, "a", source).await;
            let mut events = b.subscribe();
            native.send(json!({"id":7,"method":"item/commandExecution/requestApproval","params":{"threadId":"t"}})).await;
            events.recv().await.unwrap();
            let token =
                b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
            let params = json!({"commandId":"decision","runtimeId":"a","requestId":token,"response":{"decision":"decline"}});
            if canceled {
                // Native clears its callback at turn interruption; an in-flight
                // phone response can still arrive before the resolution notice.
                native.send(json!({"method":"turn/completed","params":{"threadId":"t","turn":{"id":"u","status":"interrupted"}}})).await;
                events.recv().await.unwrap();
            }
            assert_eq!(
                b.request("phone", "approvals/respond", params.clone())
                    .await
                    .unwrap()["status"],
                "submitted"
            );
            assert_eq!(native.recv().await["result"], params["response"]);
            if receipt {
                native.send(json!({"method":"pocket/approvalSubmitted","params":{"requestId":7,"threadId":"t","winner":"thisConnection","response":{"decision":"decline"}}})).await;
                events.recv().await.unwrap();
                native.send(json!({"method":"pocket/approvalResolved","params":{"requestId":7,"threadId":"t"}})).await;
                events.recv().await.unwrap();
                assert_eq!(
                    b.request("phone", "commands/status", json!({"commandId":"decision"}))
                        .await
                        .unwrap()["status"],
                    if source == "desktop" {
                        "submitted"
                    } else {
                        "unknown"
                    }
                );
            }
            let mut event =
                json!({"method":"pocket/approvalResolved","params":{"requestId":7,"threadId":"t"}});
            if source == "cli" && !correlated_resolution {
                event["method"] = json!("serverRequest/resolved");
            }
            if correlated_resolution {
                event["params"]["nativeResolved"] = json!(true);
                event["params"]["winner"] = json!("thisConnection");
                event["params"]["response"] =
                    json!({"decision":if matches_response {"decline"}else{"accept"}});
            }
            native.send(event).await;
            events.recv().await.unwrap();
            // Native uses this same resolution when a turn transition clears
            // the request without applying the already-submitted phone reply.
            // Even matching arbitration plus resolution cannot prove application.
            let expected = "unknown";
            assert_eq!(
                b.request("phone", "commands/status", json!({"commandId":"decision"}))
                    .await
                    .unwrap()["status"],
                expected
            );
            assert!(
                b.sync(&json!({})).await.unwrap()["pendingRequests"]
                    .as_array()
                    .unwrap()
                    .is_empty()
            );
            let (restored, _) = Broker::open(b.config.clone(), dir.path().into()).unwrap();
            assert_eq!(
                restored
                    .request("phone", "commands/status", json!({"commandId":"decision"}))
                    .await
                    .unwrap()["status"],
                expected
            );
            assert_eq!(
                crate::error::code(
                    &restored
                        .request("phone", "approvals/respond", params.clone())
                        .await
                        .unwrap_err()
                ),
                Code::Unknown
            );
            assert_eq!(
                crate::session::reply(
                    json!(1),
                    b.request("phone", "approvals/respond", params).await
                )["error"]["code"],
                "unknown"
            );
        }
    }
    #[tokio::test]
    async fn reconnect_recovers_pending_snapshot_with_fresh_broker_token() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "a", "desktop").await;
        let mut events = b.subscribe();
        let pending = json!({"id":"original-native-alias","method":"item/commandExecution/requestApproval","params":{"threadId":"t","command":"test-only"}});
        old.send(pending.clone()).await;
        events.recv().await.unwrap();
        let old_token =
            b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
        old.offline();
        let (connection, mut replacement) =
            test_peer::connect("a", "desktop", &b.state_dir, b.native_events.clone()).await;
        let mut task = tokio::spawn({
            let b = b.clone();
            async move { b.add_runtime(connection).await }
        });
        let snapshot = tokio::select! {
            result=&mut task=>panic!("replacement did not request pending snapshot: {:?}",result.unwrap()),
            request=replacement.recv()=>request,
        };
        assert_eq!(snapshot["method"], "pocket/approvals/list");
        replacement
            .reply(&snapshot, json!({"data":[pending]}))
            .await;
        task.await.unwrap().unwrap();
        let sync = b.sync(&json!({})).await.unwrap();
        let requests = sync["pendingRequests"].as_array().unwrap();
        assert_eq!(requests.len(), 1);
        let token = requests[0]["event"]["id"].clone();
        assert_ne!(token, old_token);
        assert_eq!(requests[0]["event"]["params"], pending["params"]);
        assert!(b.request("phone","approvals/respond",json!({"commandId":"stale","runtimeId":"a","requestId":old_token,"response":{"decision":"decline"}})).await.is_err());
        b.request("phone","approvals/respond",json!({"commandId":"current","runtimeId":"a","requestId":token,"response":{"decision":"decline"}})).await.unwrap();
        assert_eq!(replacement.recv().await["id"], pending["id"]);
    }
    #[tokio::test]
    async fn ownership_claim_survives_broker_restart_and_malformed_inventory() {
        let (dir, b) = fixture().await;
        let mut old = peer(&b, "z", "desktop").await;
        let generation = b.state.lock().await.runtimes["z"].connection_id.clone();
        let mut observed = b.subscribe();
        old.send(json!({"method":"thread/started","params":{"thread":{"id":"history"}}}))
            .await;
        observed.recv().await.unwrap();
        event_barrier(&b, "z", &generation).await;
        let (restored, _) = Broker::open(b.config.clone(), dir.path().into()).unwrap();
        let key = ThreadKey {
            computer_id: b.config.computer_id.clone(),
            config_store_id: storage::config_store(dir.path()).unwrap(),
            native_thread_id: "history".into(),
        };
        assert_ne!(
            restored
                .directory(&*restored.state.lock().await)
                .unwrap()
                .resolve_write(&key),
            Err(ResolveError::NoOnlineOwner)
        );
        let task = tokio::spawn({
            let b = b.clone();
            async move { b.refresh_loaded().await }
        });
        let request = old.recv().await;
        old.reply(&request, json!({"data":"invalid","nextCursor":null}))
            .await;
        assert!(
            task.await.unwrap().is_err(),
            "malformed inventory must not release a known claim"
        );
        assert!(
            b.state.lock().await.runtimes["z"]
                .loaded
                .contains("history")
        );
    }
    #[tokio::test]
    async fn slow_runtime_does_not_hide_restarted_desktop_inventory() {
        let (_dir, b) = fixture().await;
        let mut slow = peer(&b, "a-slow", "desktop").await;
        let mut ready = peer(&b, "z-restarted", "desktop").await;
        let refresh = tokio::spawn({let b=b.clone();async move {b.refresh_loaded().await}});
        let held = slow.recv().await;
        let request = tokio::time::timeout(Duration::from_secs(1), ready.recv()).await
            .expect("a new desktop must be queried without waiting for another runtime");
        ready.reply(&request, json!({"data":["reopened"],"nextCursor":null})).await;
        tokio::time::timeout(Duration::from_secs(1), async {
            loop {
                if b.state.lock().await.runtimes["z-restarted"].loaded.contains("reopened") {break}
                tokio::task::yield_now().await;
            }
        }).await.expect("publish valid inventory while unrelated reads are still pending");
        slow.reply(&held, json!({"data":"invalid"})).await;
        assert!(refresh.await.unwrap().is_err());
        assert!(b.state.lock().await.runtimes["z-restarted"].inventory_ready);
    }
    #[tokio::test]
    async fn delayed_inventory_cannot_erase_a_new_native_ownership_event() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "a", "desktop").await;
        let mut events = b.subscribe();
        let refresh = tokio::spawn({
            let b = b.clone();
            async move { b.refresh_loaded().await }
        });
        let request = native.recv().await;
        native
            .send(json!({"method":"thread/started","params":{"thread":{"id":"newly-running"}}}))
            .await;
        events.recv().await.unwrap();
        native
            .reply(&request, json!({"data":[],"nextCursor":null}))
            .await;
        assert!(
            refresh.await.unwrap().is_err(),
            "a delayed pre-event inventory cannot prove release"
        );
        assert!(
            b.state.lock().await.runtimes["a"]
                .loaded
                .contains("newly-running")
        );
    }
    #[tokio::test]
    async fn mismatched_or_failed_history_proof_never_resumes() {
        for failure in [false, true] {
            let (_dir, b) = fixture().await;
            let mut a = peer(&b, "a", "desktop").await;
            let task = resume(b.clone());
            loaded(&mut a, &[]).await;
            let read = a.recv().await;
            assert_eq!(read["method"], "thread/read");
            if failure {
                a.send(json!({"id":read["id"],"error":{"code":-1,"message":"missing"}}))
                    .await;
            } else {
                a.reply(&read, json!({"thread":{"id":"different"}})).await;
            }
            assert!(finish(task).await.is_err());
        }
    }
    #[tokio::test]
    async fn stale_loaded_list_cannot_populate_replacement() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "a", "desktop").await;
        let task = tokio::spawn({
            let b = b.clone();
            async move { b.refresh_loaded().await }
        });
        let request = old.recv().await;
        old.offline();
        let _new = peer(&b, "a", "desktop").await;
        old.reply(&request, json!({"data":["stale"],"nextCursor":null}))
            .await;
        let _ = tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .unwrap()
            .unwrap();
        assert!(b.state.lock().await.runtimes["a"].loaded.is_empty());
    }
    #[tokio::test]
    async fn stale_events_leave_replacement_approval_and_journal_unchanged() {
        let (_dir, b) = fixture().await;
        let old = peer(&b, "a", "desktop").await;
        let stale = b.state.lock().await.runtimes["a"].connection_id.clone();
        old.offline();
        let mut current = peer(&b, "a", "desktop").await;
        let generation = b.state.lock().await.runtimes["a"].connection_id.clone();
        let mut notifications = b.subscribe();
        current.send(json!({"id":1,"method":"item/commandExecution/requestApproval","params":{"threadId":"current"}})).await;
        tokio::time::timeout(Duration::from_secs(3), notifications.recv())
            .await
            .unwrap()
            .unwrap();
        let snapshot = b.sync(&json!({})).await.unwrap();
        let token = snapshot["pendingRequests"][0]["event"]["id"].clone();
        b.request("phone","approvals/respond",json!({"commandId":"current-approval","runtimeId":"a","requestId":token,"response":{"decision":"accept"}})).await.unwrap();
        assert_eq!(current.recv().await["id"], 1);
        b.state
            .lock()
            .await
            .runtimes
            .get_mut("a")
            .unwrap()
            .loaded
            .insert("current".into());
        for value in [
            json!({"method":"thread/unloaded","params":{"threadId":"current"}}),
            json!({"method":"serverRequest/resolved","params":{"requestId":1}}),
            json!({"id":2,"method":"item/commandExecution/requestApproval","params":{"threadId":"stale"}}),
        ] {
            b.native_events
                .send(NativeEvent::Message {
                    runtime_id: "a".into(),
                    connection_id: stale.clone(),
                    value,
                })
                .await
                .unwrap();
        }
        b.native_events
            .send(NativeEvent::Disconnected {
                runtime_id: "a".into(),
                connection_id: stale.clone(),
            })
            .await
            .unwrap();
        let (reply, rx) = tokio::sync::oneshot::channel();
        b.native_events
            .send(NativeEvent::Snapshot {
                runtime_id: "a".into(),
                connection_id: stale,
                value: json!({"thread":{"id":"stale"}}),
                reply,
            })
            .await
            .unwrap();
        assert!(matches!(rx.await.unwrap(), Err(RpcFailure::Disconnected)));
        event_barrier(&b, "a", &generation).await;
        assert_eq!(
            b.sync(&json!({})).await.unwrap()["cursors"],
            snapshot["cursors"]
        );
        assert!(
            b.state.lock().await.runtimes["a"]
                .loaded
                .contains("current")
        );
        assert_eq!(
            b.request(
                "phone",
                "commands/status",
                json!({"commandId":"current-approval"})
            )
            .await
            .unwrap()["status"],
            "submitted"
        );
    }
    #[tokio::test]
    async fn stale_cli_subscription_cannot_authorize_replacement_before_inventory() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "a", "cli").await;
        b.watch_cli("a", "loaded").await;
        let task = tokio::spawn({
            let b = b.clone();
            async move { b.refresh_loaded().await }
        });
        loaded(&mut old, &["loaded"]).await;
        let request = old.recv().await;
        assert_eq!(request["method"], "thread/resume");
        assert_eq!(
            request["params"],
            json!({"threadId":"loaded","excludeTurns":true})
        );
        old.offline();
        let mut new = peer(&b, "a", "cli").await;
        old.reply(&request, json!({"thread":{"id":"loaded"}})).await;
        let _ = tokio::time::timeout(Duration::from_secs(3), task)
            .await
            .unwrap()
            .unwrap();
        let s = b.state.lock().await;
        assert_eq!(s.runtimes["a"].loaded, BTreeSet::from(["loaded".into()]));
        assert!(!s.runtimes["a"].inventory_ready);
        assert!(s.runtimes["a"].subscribed.is_empty());
        drop(s);
        let refreshed = tokio::spawn({
            let b = b.clone();
            async move { b.refresh_loaded().await }
        });
        loaded(&mut new, &[]).await;
        refreshed.await.unwrap().unwrap();
        assert!(b.state.lock().await.runtimes["a"].loaded.is_empty());
    }
    #[tokio::test]
    async fn stale_start_completion_is_unknown_and_does_not_load_replacement() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "a", "desktop").await;
        let task = tokio::spawn({
            let b = b.clone();
            async move {
                b.request("phone", "codex/request", json!({"commandId":"start","runtimeId":"a","method":"thread/start","params":{}})).await
            }
        });
        loaded(&mut old, &[]).await;
        let request = old.recv().await;
        assert_eq!(request["method"], "thread/start");
        old.offline();
        let _new = peer(&b, "a", "desktop").await;
        old.reply(&request, json!({"thread":{"id":"stale"}})).await;
        assert!(finish(task).await.is_err());
        assert!(b.state.lock().await.runtimes["a"].loaded.is_empty());
        assert_eq!(
            b.request("phone", "commands/status", json!({"commandId":"start"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
    }
    #[tokio::test]
    async fn replacement_retires_approval_tokens_and_persists_unknown_before_old_disconnect() {
        let (_dir, b) = fixture().await;
        let mut old = peer(&b, "a", "desktop").await;
        let old_generation = b.state.lock().await.runtimes["a"].connection_id.clone();
        let mut notifications = b.subscribe();
        for id in [1, 2] {
            old.send(json!({"id":id,"method":"item/commandExecution/requestApproval","params":{"threadId":"t"}})).await;
            tokio::time::timeout(Duration::from_secs(3), notifications.recv())
                .await
                .unwrap()
                .unwrap();
        }
        let sync = b.sync(&json!({})).await.unwrap();
        let token = sync["pendingRequests"][0]["event"]["id"].clone();
        let response = json!({"commandId":"approval","runtimeId":"a","requestId":token,"response":{"decision":"accept"}});
        b.request("phone", "approvals/respond", response.clone())
            .await
            .unwrap();
        let native = old.recv().await;
        let native_id = native["id"].clone();
        old.offline();
        let _new = peer(&b, "a", "desktop").await;
        assert!(
            b.sync(&json!({})).await.unwrap()["pendingRequests"]
                .as_array()
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            b.request("phone", "commands/status", json!({"commandId":"approval"}))
                .await
                .unwrap()["status"],
            "unknown"
        );
        let disk: Value =
            serde_json::from_slice(&std::fs::read(b.state_dir.join("commands.json")).unwrap())
                .unwrap();
        assert_eq!(disk["entries"][0]["status"], "Unknown");
        let generation = b.state.lock().await.runtimes["a"].connection_id.clone();
        for event in [
            NativeEvent::Disconnected {
                runtime_id: "a".into(),
                connection_id: old_generation.clone(),
            },
            NativeEvent::Message {
                runtime_id: "a".into(),
                connection_id: old_generation,
                value: json!({"method":"serverRequest/resolved","params":{"requestId":native_id}}),
            },
        ] {
            b.native_events.send(event).await.unwrap();
        }
        event_barrier(&b, "a", &generation).await;
        assert!(
            b.request("phone", "approvals/respond", response)
                .await
                .unwrap_err()
                .to_string()
                .contains("unknown")
        );
        assert_eq!(b.state.lock().await.runtimes["a"].connection_id, generation);
    }

    #[tokio::test]
    async fn invalid_restored_attachment_metadata_never_deletes_outside_files() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().join("state");
        let outside = dir.path().join("keep.png");
        std::fs::write(&outside, b"keep").unwrap();
        storage::private_directory(&root).unwrap();
        let absolute_id = uuid::Uuid::new_v4().to_string();
        let traversal_id = uuid::Uuid::new_v4().to_string();
        let metadata = json!({(absolute_id):{"owner":"phone","path":outside,"expires":0},(traversal_id):{"owner":"phone","path":root.join("attachments/../../keep.png"),"expires":storage::now()+60}});
        storage::atomic_write(
            &root.join("attachments.json"),
            &serde_json::to_vec(&metadata).unwrap(),
        )
        .unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        let (b, _) = Broker::open(config, root).unwrap();
        assert_eq!(std::fs::read(outside).unwrap(), b"keep");
        assert!(b.state.lock().await.attachments.is_empty());
    }

    #[tokio::test]
    async fn device_save_failure_keeps_pairing_tombstone_and_rolls_back_device() {
        let (dir, b) = fixture().await;
        storage::atomic_write(
            &dir.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("once"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        std::fs::create_dir(dir.path().join("devices.json")).unwrap();
        let p = json!({"pairingToken":"once","deviceId":"new","deviceName":"Phone"});
        assert!(b.pair(&p).await.is_err());
        assert!(!b.device_exists("new").await);
        let tombstone: Value =
            serde_json::from_slice(&std::fs::read(dir.path().join("pairing.json")).unwrap())
                .unwrap();
        assert_eq!(tombstone, json!({"used":true,"tokenHash":"","expiresAt":0}));
        assert!(b.pair(&p).await.is_err());
    }
    #[test]
    fn approval_response_does_not_consume_malformed_input() {
        let event = json!({"method":"item/commandExecution/requestApproval","params":{"availableDecisions":["accept","decline"]}});
        assert!(validate_approval(&event, &json!({"decision":"accept"})).is_ok());
        assert!(validate_approval(&event, &json!({"decision":"acceptForSession"})).is_err());
        assert!(validate_approval(&event, &json!({"decision":"accept","extra":true})).is_err());
    }
    #[tokio::test]
    async fn pairing_is_one_use_and_no_account_needed() {
        let d = tempfile::tempdir().unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        let (b, _) = Broker::open(config, d.path().into()).unwrap();
        storage::atomic_write(
            &d.path().join("pairing.json"),
            &serde_json::to_vec(
                &json!({"tokenHash":auth::hash("once"),"expiresAt":storage::now()+60}),
            )
            .unwrap(),
        )
        .unwrap();
        let p = json!({"pairingToken":"once","deviceId":"phone","deviceName":"Mate"});
        let result = b.pair(&p).await.unwrap();
        let tombstone: Value =
            serde_json::from_slice(&std::fs::read(d.path().join("pairing.json")).unwrap()).unwrap();
        assert_eq!(tombstone, json!({"used":true,"tokenHash":"","expiresAt":0}));
        assert!(b.pair(&p).await.is_err());
        assert_eq!(
            b.authenticate(
                &json!({"protocol":1,"deviceId":"phone","deviceSecret":result["deviceSecret"]})
            )
            .await
            .unwrap(),
            "phone"
        );
    }
    #[tokio::test]
    async fn accepted_command_survives_restart_and_rejects_changed_body() {
        use base64::{Engine, engine::general_purpose::STANDARD};
        let d = tempfile::tempdir().unwrap();
        let config = Config::create("wss://example.org/pocket".into()).unwrap();
        let (b, _) = Broker::open(config.clone(), d.path().into()).unwrap();
        {
            let mut s = b.state.lock().await;
            s.devices
                .add("phone".into(), "Mate".into(), "secret", storage::now())
                .unwrap();
            b.save_devices(&s).unwrap();
        }
        let p = json!({"commandId":"upload-1","name":"test.png","mime":"image/png","base64":STANDARD.encode(b"\x89PNG\r\n\x1a\nheader")});
        let first = b
            .request("phone", "attachment/upload", p.clone())
            .await
            .unwrap();
        drop(b);
        let (b, rx) = Broker::open(config, d.path().into()).unwrap();
        tokio::spawn(b.clone().receive_events(rx));
        assert_eq!(
            b.request("phone", "attachment/upload", p.clone())
                .await
                .unwrap(),
            first
        );
        let mut changed = p;
        changed["name"] = json!("different.png");
        assert!(
            b.request("phone", "attachment/upload", changed)
                .await
                .is_err()
        );
        assert_eq!(
            std::fs::read_dir(d.path().join("attachments"))
                .unwrap()
                .count(),
            1
        );
        let mut native = peer(&b, "a", "desktop").await;
        let input = json!({"commandId":"use-image","runtimeId":"a","method":"turn/start","params":{"threadId":"t","input":[{"type":"pocketImage","attachmentId":first["attachmentId"]}]}});
        let task = tokio::spawn({
            let b = b.clone();
            let input = input.clone();
            async move { b.request("phone", "codex/request", input).await }
        });
        loaded(&mut native, &["t"]).await;
        let request = native.recv().await;
        assert_eq!(request["method"], "turn/start");
        assert_eq!(request["params"]["threadId"], "t");
        assert_eq!(request["params"]["input"][0]["type"], "localImage");
        let path = PathBuf::from(request["params"]["input"][0]["path"].as_str().unwrap());
        assert!(path.starts_with(d.path().join("attachments")));
        assert_eq!(std::fs::read(path).unwrap(), b"\x89PNG\r\n\x1a\nheader");
        native
            .reply(&request, json!({"turn":{"id":"native-turn"}}))
            .await;
        assert_eq!(finish(task).await.unwrap()["turn"]["id"], "native-turn");
        assert_eq!(
            b.request("phone", "codex/request", input.clone())
                .await
                .unwrap()["turn"]["id"],
            "native-turn"
        );
        b.state
            .lock()
            .await
            .devices
            .add("other".into(), "Other".into(), "secret", storage::now())
            .unwrap();
        let task = tokio::spawn({
            let b = b.clone();
            async move { b.request("other", "codex/request", input).await }
        });
        loaded(&mut native, &["t"]).await;
        assert!(
            finish(task)
                .await
                .unwrap_err()
                .to_string()
                .contains("not available to this device")
        );
    }
}

#[cfg(test)]
mod media_recovery_tests {
    use super::tests::{fixture, peer};
    use super::*;
    use crate::native::test_peer::Peer;
    use std::{fs, io::Write, path::Path};

    fn user() -> Value {
        json!({"type":"userMessage","id":"i","content":[
            {"type":"text","text":"before"},{"type":"localImage","path":"C:/missing-one.png"},
            {"type":"text","text":"between"},{"type":"localImage","path":"C:/missing-two.png"}
        ]})
    }
    fn tool() -> Value {
        json!({"type":"dynamicToolCall","id":"tool","contentItems":[
            {"type":"image","url":"data:image/png;base64,iVBORw0KGgp4eA=="}
        ]})
    }
    fn write_history(path: &Path, session: &str) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut file = fs::File::create(path).unwrap();
        for record in [
            json!({"type":"session_meta","payload":{"id":session}}),
            json!({"type":"turn_context","payload":{"turn_id":"u"}}),
            json!({"type":"response_item","payload":{"type":"message","role":"user","id":"i","content":[
                {"type":"input_text","text":"markers"},{"type":"input_image","image_url":"data:image/png;base64,iVBORw0KGgp4eA=="},
                {"type":"input_text","text":"markers"},{"type":"input_text","text":"more"},
                {"type":"input_image","image_url":"data:image/png;base64,iVBORw0KGgp5eQ=="}
            ]}}),
        ] {
            serde_json::to_writer(&mut file, &record).unwrap();
            file.write_all(b"\n").unwrap();
        }
    }
    async fn reply(
        b: &Arc<Broker>,
        native: &mut Peer,
        method: &str,
        params: Value,
        result: Value,
    ) -> Result<Value> {
        let task = tokio::spawn({
            let b = b.clone();
            let method = method.to_owned();
            let params = params.clone();
            async move {
                b.request(
                    "phone",
                    "codex/request",
                    json!({"runtimeId":"r","method":method,"params":params}),
                )
                .await
            }
        });
        let request = native.recv().await;
        assert_eq!(request["method"], method);
        assert_eq!(request["params"], params);
        native.reply(&request, result).await;
        tokio::time::timeout(Duration::from_secs(5), task)
            .await
            .unwrap()
            .unwrap()
    }
    fn read_params(image: &Value, item: &str, offset: u64) -> Value {
        json!({"runtimeId":"r","threadId":"t","turnId":"u","itemId":item,
            "mediaId":image["mediaId"],"offset":offset,"maxBytes":8})
    }
    fn question_records(path: &Path) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        let mut file = fs::File::create(path).unwrap();
        for record in [
            json!({"type":"session_meta","payload":{"id":"t"}}),
            json!({"type":"turn_context","payload":{"turn_id":"u"}}),
            json!({"type":"response_item","payload":{"type":"function_call","id":"fc","call_id":"call-q","name":"functions.request_user_input","arguments":json!({"questions":[{"id":"q","header":"Choice","question":"Which?","options":[]}]}).to_string(),"internal_chat_message_metadata_passthrough":{"turn_id":"u"}}}),
            json!({"type":"retained_context","payload":{"type":"verified_answer","call_id":"call-q","turn_id":"u","questions":[{"question":"native formatted prompt","answer":"chosen"}]}}),
            json!({"type":"response_item","payload":{"type":"function_call_output","call_id":"call-q","output":json!({"answers":{"q":{"answers":["chosen"]}}}).to_string(),"internal_chat_message_metadata_passthrough":{"turn_id":"u"}}}),
        ] {
            serde_json::to_writer(&mut file, &record).unwrap();
            file.write_all(b"\n").unwrap();
        }
    }
    #[tokio::test]
    async fn all_history_shapes_redact_canonical_secret_answers_without_rollout_proof() {
        let (dir, b) = fixture().await;
        let secret = json!({"type":"dynamicToolCall","id":"secret-call","tool":"functions.request_user_input",
            "arguments":{"questions":[{"id":"q","question":"Password?","isSecret":true}]},
            "contentItems":[{"type":"inputText","text":"{\"answers\":{\"q\":{\"answers\":[\"SECRET-HISTORY-SENTINEL\"]}}}"}],
            "toolOutputBlocks":[{"type":"text","text":"SECRET-HISTORY-SENTINEL"}]});
        let store = storage::config_store(dir.path()).unwrap();
        for method in ["thread/read", "thread/resume", "thread/fork", "thread/turns/list", "thread/items/list"] {
            let turn = json!({"id":"u","items":[secret.clone()]});
            let history = match method {
                "thread/turns/list" => json!({"data":[turn]}),
                "thread/items/list" => json!({"data":[secret.clone()]}),
                _ => json!({"thread":{"id":if method == "thread/fork" {"forked"} else {"t"},"turns":[turn]}}),
            };
            let public = MediaHistoryCache::default().project(&b.media, &history, method, "r", "c", "t", "u", dir.path(), &store, &[], None).unwrap();
            assert!(!public.to_string().contains("SECRET-HISTORY-SENTINEL"), "secret exposed via {method}");
        }
    }
    #[tokio::test]
    async fn supplemental_questions_full_and_paged_history_are_completed_and_deduplicated() {
        let (dir, b) = fixture().await;
        let mut native = peer(&b, "r", "cli").await;
        let path = dir.path().join("sessions/questions.jsonl");
        question_records(&path);
        let full = reply(&b, &mut native, "thread/read", json!({"threadId":"t","includeTurns":true}),
            json!({"thread":{"id":"t","path":path,"turns":[{"id":"u","items":[]}]}})).await.unwrap();
        let card = &full["thread"]["turns"][0]["items"][0];
        assert_eq!(card["type"], "dynamicToolCall");
        assert_eq!(card["status"], "completed");
        assert_eq!(serde_json::from_str::<Value>(card["contentItems"][0]["text"].as_str().unwrap()).unwrap()["answers"]["q"]["answers"][0], "chosen");
        let page = reply(&b, &mut native, "thread/turns/list", json!({"threadId":"t","limit":1}),
            json!({"data":[{"id":"u","items":[]}],"nextCursor":"next"})).await.unwrap();
        assert_eq!(page["data"][0]["items"][0]["id"], card["id"]);
        assert_eq!(page["nextCursor"], "next");
        let items = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","limit":1}),
            json!({"data":[],"nextCursor":null})).await.unwrap();
        assert_eq!(items["data"][0]["id"], card["id"]);
        let canonical = json!({"type":"dynamicToolCall","id":"canonical-native-id","callId":"call-q","tool":"functions.request_user_input","arguments":card["arguments"],"status":"completed","success":true,"contentItems":card["contentItems"]});
        let duplicate = reply(&b, &mut native, "thread/turns/list", json!({"threadId":"t","limit":1}),
            json!({"data":[{"id":"u","items":[canonical]}]})).await.unwrap();
        assert_eq!(duplicate["data"][0]["items"].as_array().unwrap().len(), 1);
        // Independent snapshots must not inherit canonical IDs from an earlier response.
        let restored = reply(&b, &mut native, "thread/read", json!({"threadId":"t","includeTurns":true}),
            json!({"thread":{"id":"t","path":path,"turns":[{"id":"u","items":[]}]}})).await.unwrap();
        assert_eq!(restored["thread"]["turns"][0]["items"][0]["id"], card["id"]);
        let first = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","limit":1}),
            json!({"data":[canonical],"nextCursor":"second"})).await.unwrap();
        assert_eq!(first["data"].as_array().unwrap().len(), 1);
        let last = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","cursor":"second","limit":1}),
            json!({"data":[],"nextCursor":null})).await.unwrap();
        assert!(last["data"].as_array().unwrap().is_empty());
        let refreshed = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","limit":1}),
            json!({"data":[],"nextCursor":null})).await.unwrap();
        assert_eq!(refreshed["data"][0]["id"], card["id"]);
        // A continuation whose cache was evicted must not fabricate evidence
        // that earlier pages lacked the canonical item, including later pages.
        b.media_histories.lock().unwrap().metadata.values_mut().for_each(|entry| entry.question_pages.clear());
        let unproven = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","cursor":"evicted","limit":1}),
            json!({"data":[],"nextCursor":"after-eviction"})).await.unwrap();
        assert!(unproven["data"].as_array().unwrap().is_empty());
        let unproven_last = reply(&b, &mut native, "thread/items/list", json!({"threadId":"t","turnId":"u","cursor":"after-eviction","limit":1}),
            json!({"data":[],"nextCursor":null})).await.unwrap();
        assert!(unproven_last["data"].as_array().unwrap().is_empty());
        assert!(b.state.lock().await.pending.is_empty());
        native.assert_idle().await;
    }
    #[tokio::test]
    async fn native_local_images_with_different_raw_ids_survive_reconnect_and_source_removal() {
        let (dir, b) = fixture().await;
        let mut native = peer(&b, "r", "cli").await;
        let image_path = dir.path().join("native-paste.png");
        fs::write(&image_path, b"\x89PNG\r\n\x1a\nx").unwrap();
        let path = dir.path().join("sessions/native.jsonl");
        write_history(&path, "t"); // Raw item is `i`; source-native item is intentionally different.
        let source = json!({"thread":{"id":"t","path":path,"cwd":dir.path(),"turns":[{"id":"u","items":[{"type":"userMessage","id":"native-i","content":[{"type":"localImage","path":image_path}]}]}]}});
        let full = reply(&b, &mut native, "thread/read", json!({"threadId":"t","includeTurns":true}), source.clone()).await.unwrap();
        let first = &full["thread"]["turns"][0]["items"][0]["content"][0];
        assert_eq!(b.request("phone", "thread/media/read", read_params(first,"native-i",0)).await.unwrap()["status"], "ready");
        assert!(!full.to_string().contains("native-paste.png"));
        fs::remove_file(&image_path).unwrap();
        native.offline();
        let mut current = peer(&b, "r", "cli").await;
        let renewed = reply(&b, &mut current, "thread/read", json!({"threadId":"t","includeTurns":true}), source).await.unwrap();
        let image = &renewed["thread"]["turns"][0]["items"][0]["content"][0];
        assert_ne!(first["mediaId"], image["mediaId"]);
        assert_eq!(b.request("phone", "thread/media/read", read_params(image,"native-i",0)).await.unwrap()["status"], "ready");
        assert!(b.request("phone", "thread/media/read", read_params(first,"native-i",0)).await.is_err());
        current.assert_idle().await;
    }
    #[tokio::test]
    async fn an_mcp_tool_call_is_answered_from_the_phone_and_a_form_can_only_be_refused() {
        let (_dir, b) = fixture().await;
        let mut native = peer(&b, "a", "cli").await;
        let mut events = b.subscribe();
        let request = |id: u64, properties: Value| json!({"id":id,"method":"mcpServer/elicitation/request","params":{
            "threadId":"t","turnId":"u","serverName":"playwright","mode":"form",
            "_meta":{"codex_approval_kind":"mcp_tool_call","persist":["session","always"],"tool_name":"browser_navigate","tool_params":{"url":"about:blank"}},
            "message":"Allow the playwright MCP server to run tool \"browser_navigate\"?",
            "requestedSchema":{"type":"object","properties":properties}}});
        native.send(request(7, json!({}))).await;
        events.recv().await.unwrap();
        let pending = b.sync(&json!({})).await.unwrap()["pendingRequests"].clone();
        let token = pending[0]["event"]["id"].clone();
        assert!(token.is_string() && token != 7, "{pending}");
        assert_eq!(pending[0]["event"]["params"]["_meta"]["tool_name"], "browser_navigate");
        // "Always" is the computer's to give, and the native id is no handle for a phone.
        for (id, response) in [(token.clone(), json!({"action":"accept","content":{},"_meta":{"persist":"always"}})),
            (json!("7"), json!({"action":"accept","content":{}}))] {
            assert!(b.request("phone", "approvals/respond", json!({"commandId":format!("refused-{response}"),"runtimeId":"a","requestId":id,"response":response})).await.is_err());
        }
        let response = json!({"action":"accept","content":{},"_meta":{"persist":"session"}});
        assert_eq!(b.request("phone", "approvals/respond", json!({"commandId":"allow","runtimeId":"a","requestId":token,"response":response})).await.unwrap()["status"], "submitted");
        let answered = native.recv().await;
        assert_eq!(answered["id"], 7);
        assert_eq!(answered["result"], response);
        native.send(json!({"method":"serverRequest/resolved","params":{"threadId":"t","requestId":7}})).await;
        events.recv().await.unwrap();
        assert!(b.state.lock().await.pending.is_empty());

        native.send(request(8, json!({"password":{"type":"string"}}))).await;
        events.recv().await.unwrap();
        let token = b.sync(&json!({})).await.unwrap()["pendingRequests"][0]["event"]["id"].clone();
        assert!(b.request("phone", "approvals/respond", json!({"commandId":"fill","runtimeId":"a","requestId":token,"response":{"action":"accept","content":{}}})).await.is_err());
        assert_eq!(b.request("phone", "approvals/respond", json!({"commandId":"refuse","runtimeId":"a","requestId":token,"response":{"action":"decline"}})).await.unwrap()["status"], "submitted");
        let answered = native.recv().await;
        assert_eq!((answered["id"].clone(), answered["result"].clone()), (json!(8), json!({"action":"decline"})));
    }
    #[tokio::test]
    async fn a_picture_in_a_message_just_sent_is_readable_from_its_live_event() {
        let (dir, b) = fixture().await;
        let mut native = peer(&b, "r", "cli").await;
        let mut events = b.subscribe();
        let image_path = dir.path().join("attachments/sent.png");
        fs::create_dir_all(image_path.parent().unwrap()).unwrap();
        fs::write(&image_path, b"\x89PNG\r\n\x1a\nx").unwrap();
        let text_path = dir.path().join("attachments/notes.png");
        fs::write(&text_path, b"not a picture").unwrap();
        // The live item's id is the runtime's own; a page of history may name the same message otherwise.
        for method in ["item/started", "item/completed"] {
            native.send(json!({"method":method,"params":{"threadId":"t","turnId":"u","item":{"type":"userMessage","id":"live-item",
                "content":[{"type":"text","text":"look"},{"type":"localImage","path":image_path},
                    {"type":"localImage","path":dir.path().join("attachments/missing.png")},{"type":"localImage","path":text_path}]}}})).await;
            let event = loop {
                let event = events.recv().await.unwrap();
                if event.to_string().contains("live-item") { break event; }
            };
            assert!(!event.to_string().contains("sent.png") && !event.to_string().contains("attachments"), "{event}");
            let content = event["params"]["event"]["params"]["item"]["content"].as_array().unwrap().clone();
            assert_eq!(content[1]["status"], "ready", "{event}");
            assert_eq!(content[1]["contentPart"], 1);
            assert_eq!(b.request("phone", "thread/media/read", read_params(&content[1], "live-item", 0)).await.unwrap()["status"], "ready");
            // Another item of the same turn does not own it.
            assert!(b.request("phone", "thread/media/read", read_params(&content[1], "item-7", 0)).await.is_err());
            for slot in [2, 3] {
                assert_ne!(content[slot]["status"], "ready", "{event}");
                assert_eq!(content[slot]["mediaId"], "");
            }
        }
        native.assert_idle().await;
    }
    #[tokio::test]
    async fn v06_media_metadata_and_pages_register_lazy_owner_bound_refs_without_history_fetch() {
        for root_name in ["sessions", "archived_sessions"] {
            let (dir, b) = fixture().await;
            let mut native = peer(&b, "r", "cli").await;
            let generation = b.state.lock().await.runtimes["r"].connection_id.clone();
            let path = dir.path().join(root_name).join("2026/native.jsonl");
            write_history(&path, "t");
            // Invalid contents remain untouched during metadata/page projection.
            fs::write(&path, b"not readable history yet").unwrap();
            reply(
                &b,
                &mut native,
                "thread/read",
                json!({"threadId":"t","includeTurns":false}),
                json!({"thread":{"id":"t","path":path,"turns":[]}}),
            )
            .await
            .unwrap();
            let turns = reply(
                &b,
                &mut native,
                "thread/turns/list",
                json!({"threadId":"t","limit":1}),
                json!({"data":[{"id":"u","items":[user(),tool()]}],"nextCursor":"next"}),
            )
            .await
            .unwrap();
            let images = &turns["data"][0]["items"][0]["content"];
            assert_eq!(images[1]["status"], "recoverable");
            assert_eq!(images[3]["status"], "recoverable");
            assert_eq!(images[1]["connectionId"], generation);
            assert_eq!(images[1]["contentPart"], 1);
            assert_eq!(images[3]["contentPart"], 3);
            assert_ne!(images[1]["mediaId"], images[3]["mediaId"]);
            assert!(images[1].get("path").is_none());
            assert_eq!(
                turns["data"][0]["items"][1]["toolOutputBlocks"][0]["status"],
                "ready"
            );
            assert_eq!(turns["nextCursor"], "next");
            let items = reply(
                &b,
                &mut native,
                "thread/items/list",
                json!({"threadId":"t","turnId":"u","limit":2}),
                json!({"data":[user(),tool()],"nextCursor":null}),
            )
            .await
            .unwrap();
            assert_eq!(
                items["data"][0]["content"][1]["mediaId"],
                images[1]["mediaId"]
            );
            assert!(items.get("threadId").is_none());
            assert!(items.get("turnId").is_none());
            write_history(&path, "t");
            for (slot, tail) in [(1, "eHg="), (3, "eXk=")] {
                let first = b
                    .request(
                        "phone",
                        "thread/media/read",
                        read_params(&images[slot], "i", 0),
                    )
                    .await
                    .unwrap();
                assert_eq!(first["status"], "ready");
                assert_eq!(first["mediaId"], images[slot]["mediaId"]);
                assert_eq!(first["eof"], false);
                let last = b
                    .request(
                        "phone",
                        "thread/media/read",
                        read_params(&images[slot], "i", 8),
                    )
                    .await
                    .unwrap();
                assert_eq!(last["data"], tail);
                assert_eq!(last["eof"], true);
            }
            let tool_image = &turns["data"][0]["items"][1]["toolOutputBlocks"][0];
            assert_eq!(
                b.request(
                    "phone",
                    "thread/media/read",
                    read_params(tool_image, "tool", 0)
                )
                .await
                .unwrap()["status"],
                "ready"
            );
            native.assert_idle().await;
        }
    }
    #[tokio::test]
    async fn v06_media_paths_ids_and_connection_generation_are_isolated() {
        let (dir, b) = fixture().await;
        let mut native = peer(&b, "r", "cli").await;
        let outside = tempfile::tempdir().unwrap();
        let path = outside.path().join("sessions/native.jsonl");
        write_history(&path, "t");
        let view = reply(
            &b,
            &mut native,
            "thread/read",
            json!({"threadId":"t","includeTurns":true}),
            json!({"thread":{"id":"t","path":path,"turns":[{"id":"u","items":[user()]}]}}),
        )
        .await
        .unwrap();
        assert_ne!(
            view["thread"]["turns"][0]["items"][0]["content"][1]["status"],
            "recoverable"
        );
        assert!(
            reply(
                &b,
                &mut native,
                "thread/read",
                json!({"threadId":"t","includeTurns":false}),
                json!({"thread":{"id":"foreign","path":path,"turns":[]}})
            )
            .await
            .is_err()
        );
        let path = dir.path().join("sessions/native.jsonl");
        write_history(&path, "t");
        let view = reply(
            &b,
            &mut native,
            "thread/read",
            json!({"threadId":"t","includeTurns":true}),
            json!({"thread":{"id":"t","path":path,"turns":[{"id":"u","items":[user()]}]}}),
        )
        .await
        .unwrap();
        let image = &view["thread"]["turns"][0]["items"][0]["content"][1];
        assert_eq!(image["status"], "recoverable");
        let mut injected = read_params(image, "i", 0);
        injected["path"] = json!(path);
        assert!(
            b.request("phone", "thread/media/read", injected)
                .await
                .is_err()
        );
        native.offline();
        let mut current = peer(&b, "r", "cli").await;
        let page = reply(
            &b,
            &mut current,
            "thread/turns/list",
            json!({"threadId":"t","limit":1}),
            json!({"data":[{"id":"u","items":[user()]}]}),
        )
        .await
        .unwrap();
        assert_ne!(
            page["data"][0]["items"][0]["content"][1]["status"],
            "recoverable"
        );
        assert!(
            b.request("phone", "thread/media/read", read_params(image, "i", 0))
                .await
                .is_err()
        );
        current.assert_idle().await;
    }
    #[test]
    fn v06_media_read_keeps_heartbeat_responsive_and_rechecks_revocation_after_blocking() {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .max_blocking_threads(1)
            .build()
            .unwrap();
        runtime.block_on(async {
            let (_dir, b) = fixture().await;
            let _native = peer(&b, "r", "cli").await;
            let generation = b.state.lock().await.runtimes["r"].connection_id.clone();
            let view = b.media.project(
                &json!({"thread":{"id":"t","turns":[{"id":"u","items":[tool()]}]}}),
                "r",
                &generation,
                "t",
            );
            let image = &view["thread"]["turns"][0]["items"][0]["toolOutputBlocks"][0];
            let (release, hold) = std::sync::mpsc::channel::<()>();
            let (started, wait) = tokio::sync::oneshot::channel();
            let blocker = tokio::task::spawn_blocking(move || {
                let _ = started.send(());
                let _ = hold.recv();
            });
            wait.await.unwrap();
            let read = tokio::spawn({
                let b = b.clone();
                let params = read_params(image, "tool", 0);
                async move { b.read_media("phone", &params).await }
            });
            for _ in 0..16 {
                tokio::task::yield_now().await;
            }
            assert!(
                !read.is_finished(),
                "media read must run on the blocking pool"
            );
            assert_eq!(
                tokio::time::timeout(
                    Duration::from_millis(200),
                    b.request("phone", "ping", json!({}))
                )
                .await
                .unwrap()
                .unwrap()["ok"],
                true
            );
            b.state.lock().await.devices.devices.remove("phone");
            release.send(()).unwrap();
            blocker.await.unwrap();
            assert!(read.await.unwrap().is_err());
        });
    }
}
