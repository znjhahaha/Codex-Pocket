//! Product native protocol adapter for AssistantService. Host lifecycle and
//! transport stay behind RuntimeIo; only entrusted threads may be mutated.
use crate::assistant::*;
use anyhow::{Context, Result, ensure};
use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeMap,
    fs::{File, OpenOptions},
    path::{Path, PathBuf},
    time::Duration,
};
#[path = "assistant_executor/events.rs"]
mod events;
#[path = "assistant_executor/activity.rs"]
mod activity;
#[path = "assistant_executor/elicitation.rs"]
mod elicitation;
pub use activity::Activity;
#[path = "assistant_executor/permissions.rs"]
mod permissions;
#[path = "assistant_executor/protocol.rs"]
mod protocol;
#[path = "assistant_executor/shared.rs"]
mod shared;
#[path = "assistant_executor/answer_recovery.rs"]
mod answer_recovery;
#[path = "assistant_executor/generation.rs"]
mod generation;
#[path = "assistant_executor/naming.rs"]
mod naming;
pub(crate) use permissions::project_permission_reader;
pub use permissions::{
    ProjectPermissionProof, ProjectPermissionReader, register_project_permission_reader,
};
pub use protocol::dynamic_tools;
pub(crate) use protocol::normalize_input_answers;
pub use shared::SharedHostExecutor;
const TOOL_REVISION: u32 = 9;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RuntimeHealth {
    pub runtime_id: String,
    pub generation: String,
    pub online: bool,
    pub initialized: bool,
    pub protocol_verified: bool,
    pub reconciliation_required: bool,
    #[serde(default)]
    pub scoped_admission:bool,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RuntimeReceipt {
    pub generation: String,
    pub state: String,
    pub response: Option<Value>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RuntimeEvent {
    pub sequence: u64,
    pub message: Value,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct RuntimeEvents {
    pub generation: String,
    pub next_after: u64,
    pub snapshot_required: bool,
    pub events: Vec<RuntimeEvent>,
    pub pending_requests: Vec<Value>,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AccountReadiness {
    Ready,
    NeedsLogin,
    Unavailable,
}
impl AccountReadiness {
    pub fn from_native(value: &Value) -> Self {
        match value["requiresOpenaiAuth"].as_bool() {
            Some(false) => Self::Ready,
            Some(true) if value.get("account") == Some(&Value::Null) => Self::NeedsLogin,
            Some(true)
                if matches!(
                    value["account"]["type"].as_str(),
                    Some("apiKey" | "chatgpt")
                ) =>
            {
                Self::Ready
            }
            _ => Self::Unavailable,
        }
    }
    pub fn error(self) -> Option<&'static str> {
        match self {
            Self::Ready => None,
            Self::NeedsLogin => Some("assistant_needs_login"),
            Self::Unavailable => Some("assistant_account_unavailable"),
        }
    }
}
pub trait RuntimeIo {
    fn supports(&self, _method: &str, _parameters: &Value) -> bool {
        false
    }
    fn request(&mut self, stable_id: Value, method: &str, params: Value) -> Result<Value>;
    fn receipt(&mut self, stable_id: Value) -> Result<RuntimeReceipt>;
    /// Read retained evidence from its original generation; never dispatch an effect.
    fn historical_receipt(&mut self, _id: Value, _generation: &str) -> Result<RuntimeReceipt> {
        anyhow::bail!("Historical command receipt unavailable")
    }
    fn recovery(&mut self) -> Result<Value> {
        anyhow::bail!("Authoritative runtime recovery unavailable")
    }
    fn answer_evidence(&mut self, _offset: usize, _snapshot_digest: &str)
        -> Result<pocket_runtime_ipc::client::AnswerEvidencePage> {
        anyhow::bail!("Authoritative historical answer evidence unavailable")
    }
    /// Must use the native answer namespace. Legacy capability gaps are unknown,
    /// never command-missing evidence and never authorization to resend.
    fn answer_receipt(&mut self, _native_id: Value) -> Result<RuntimeReceipt> {
        anyhow::bail!("Authoritative answer receipt unavailable")
    }
    fn answer(&mut self, native_id: Value, result: Value) -> Result<()>;
    /// Called only after the exact Host write receipt and executor confirmation
    /// are durable. Adapters may then release their retained answer intent.
    fn confirm_answer_receipt(&mut self, _generation: &str, _native_id: &Value) -> Result<()> {
        Ok(())
    }
    fn events(&mut self, after: u64, limit: usize) -> Result<RuntimeEvents>;
    fn health(&mut self) -> Result<RuntimeHealth>;
    /// How long a live turn's status may be taken from the ordered event stream (or its last
    /// exact reading) before native history is read again. Zero reads on every inquiry.
    fn live_status_reuse(&self) -> std::time::Duration {
        std::time::Duration::ZERO
    }
    /// Fixed local account evidence; never expose credentials or infer auth from files.
    fn account(&mut self) -> Result<AccountReadiness> {
        Ok(AccountReadiness::Unavailable)
    }
    fn directory(&mut self, _request: project_directory::DirectoryRequest) -> Result<Value> {
        anyhow::bail!("Project/session directory unavailable")
    }
    fn artifact(&mut self, _id: &str, _version: &str, _offset: u64) -> Result<Value> {
        anyhow::bail!("Retained artifact content unavailable")
    }
    fn project_permissions(
        &mut self,
        _: &str,
        _: &str,
        _: &Path,
    ) -> Result<ProjectPermissionProof> {
        anyhow::bail!("Verified source project permissions unavailable")
    }
}
/// RuntimeIo emits this only before native dispatch when the complete params
/// fail the authenticated Capabilities check. Never infer it from error text.
#[derive(Clone, Debug)]
pub struct RuntimeUnsupported {
    pub method: String,
}
impl std::fmt::Display for RuntimeUnsupported {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Unsupported native assistant operation: {}", self.method)
    }
}
impl std::error::Error for RuntimeUnsupported {}
#[derive(Clone, Debug)]
pub struct DirectoryGrant {
    pub root: PathBuf,
    pub writable: bool,
}
#[derive(Clone, Debug)]
pub struct ExecutorPolicy {
    pub coordinator_directory: PathBuf,
    pub grants: Vec<DirectoryGrant>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct OperationRecord {
    pub operation_id: String,
    pub generation: String,
    pub role: Role,
    #[serde(default, skip_serializing_if = "crate::assistant::PermissionMode::is_ask")]
    pub permission_mode: crate::assistant::PermissionMode,
    pub directory: PathBuf,
    pub writes: bool,
    pub fingerprint: String,
    pub thread_rpc_id: Value,
    pub turn_rpc_id: Value,
    pub thread_submitted: bool,
    pub turn_submitted: bool,
    pub thread_id: Option<String>,
    pub mapping: Option<NativeMapping>,
    pub rejected: bool,
    #[serde(default)]
    pub tool_revision: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_error: Option<StartFailure>,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct ThreadOwner {
    role: Role,
    directory: PathBuf,
    writes: bool,
    generation: String,
    #[serde(default)]
    current_operation: Option<String>,
    #[serde(default)]
    tool_revision: u32,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Effect {
    fingerprint: String,
    accepted: bool,
    #[serde(default)]
    rejected: bool,
}
#[derive(Clone, Serialize, Deserialize)]
struct CleanGeneration {
    previous_generation: String,
    generation: String,
    previous_cursor: u64,
}
/// Positive evidence for a legacy service intent which never entered the
/// executor's write-ahead journal. This is a tombstone, never a retry permit.
#[derive(Clone, Serialize, Deserialize)]
struct MissingDispatchReceipts {
    previous_generation: String,
    /// Host generation that supplied the exact missing receipts.
    generation: String,
    /// Original Service intent; older proofs used `generation` for both.
    #[serde(default)]
    expected_generation: Option<String>,
    thread_rpc_id: Value,
    turn_rpc_id: Value,
}
#[derive(Clone, Default, Serialize, Deserialize)]
struct Durable {
    #[serde(default)]
    redacted_operations: std::collections::BTreeSet<String>,
    runtime_id: String,
    generation: String,
    cursor: u64,
    operations: BTreeMap<String, OperationRecord>,
    threads: BTreeMap<String, ThreadOwner>,
    effects: BTreeMap<String, Effect>,
    answers: BTreeMap<String, Effect>,
    #[serde(default)]
    thread_names: BTreeMap<String, naming::ThreadName>,
    #[serde(default)]
    streaming: BTreeMap<String, String>,
    #[serde(default)]
    streaming_order: BTreeMap<String, Vec<String>>,
    #[serde(default)]
    activity: BTreeMap<String, Vec<Activity>>,
    #[serde(default)]
    streaming_stopped: std::collections::BTreeSet<String>,
    #[serde(default)]
    streaming_gap: bool,
    #[serde(default)]
    clean_generation: Option<CleanGeneration>,
    #[serde(default)]
    not_dispatched: BTreeMap<String, MissingDispatchReceipts>,
    #[serde(default)]
    terminal_generations: Vec<Value>,
    #[serde(default)]
    scoped_generations: Vec<Value>,
}
/// Retained maintenance owns the existing executor lock; it never creates a
/// Host or performs RPC. All command and native ownership evidence is retained.
pub(crate) fn forget_retained_conversation_text(path:&Path,operations:&std::collections::BTreeSet<String>)->Result<()> {
    if !path.try_exists()? {return Ok(());}
    crate::assistant::conversation_storage::physical(path)?;
    let owner=OpenOptions::new().create(true).truncate(false).read(true).write(true).open(path.with_extension("executor-lock"))?;
    fs2::FileExt::try_lock_exclusive(&owner).context("HostExecutor already owned")?;
    let db=Connection::open_with_flags(path,rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    let raw:Option<String>=db.query_row("SELECT data FROM assistant_executor_state WHERE singleton=1",[],|r|r.get(0)).optional()?;
    let Some(raw)=raw else {return Ok(());};let mut state:Durable=serde_json::from_str(&raw)?;
    for id in operations {state.streaming.retain(|key,_|!key.starts_with(&format!("{id}:")));state.streaming_order.remove(id);state.activity.remove(id);state.redacted_operations.insert(id.clone());}
    db.execute("UPDATE assistant_executor_state SET data=?1 WHERE singleton=1",[serde_json::to_string(&state)?])?;
    Ok(())
}
impl Durable {
    fn empty_native_history(&self) -> bool {
        self.operations.is_empty()
            && self.threads.is_empty()
            && self.effects.is_empty()
            && self.answers.is_empty()
            && self.thread_names.is_empty()
            && self.streaming.is_empty()
            && self.streaming_order.is_empty()
            && self.activity.is_empty()
            && self.streaming_stopped.is_empty()
    }
}
#[derive(Clone, Debug)]
pub struct PendingRequest {
    pub operation_id: String,
    pub mapping: NativeMapping,
    pub native_id: Value,
    pub handle: String,
    pub method: String,
    pub params: Value,
    pub call_id: Option<String>,
}
#[derive(Clone, Debug)]
pub struct StatusObservation {
    pub operation_id: String,
    pub status: ExecutionStatus,
    pub event_id: String,
}
#[derive(Clone, Debug)]
pub struct PendingToolCall {
    pub operation_id: String,
    pub scope: NativeMapping,
    pub native_id: Value,
    pub call_id: String,
    pub call: Option<ToolCall>,
    pub error: Option<String>,
}
#[derive(Clone, Debug, Default)]
pub struct EventProjection {
    pub observations: Vec<StatusObservation>,
    pub tools: Vec<PendingToolCall>,
    /// Calls absent from a successfully read authoritative pending snapshot.
    pub resolved_tools: Vec<(NativeMapping, String)>,
    pub pending_snapshot: bool,
    pub streams: Vec<StreamObservation>,
    /// What a job is doing right now, for display only. Never command output.
    pub stages: Vec<StageObservation>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StageObservation {
    pub operation_id: String,
    /// thinking | command | file_change | web_search | tool | subagent
    pub kind: &'static str,
    /// The command line, path, query or tool name: at most 80 characters.
    pub label: String,
    pub active_subagents: u32,
}
#[derive(Clone, Debug)]
pub struct StreamObservation {
    pub operation_id: String,
    pub text: String,
    /// Public native items, in native order. IDs are shared by live and retained UI.
    pub messages: Vec<PublicMessage>,
}
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct PublicMessage {
    pub id: String,
    pub text: String,
}

pub struct HostExecutor<R: RuntimeIo> {
    runtime: R,
    policy: ExecutorPolicy,
    db: Connection,
    state: Durable,
    pending: BTreeMap<String, PendingRequest>,
    statuses: BTreeMap<String, ExecutionStatus>,
    /// When each live status was last borne out: by an event of its own turn, in order, or
    /// by reading the turn from native history.
    evidence: BTreeMap<String, std::time::Instant>,
    /// Native child agents seen per operation and whether each is still working.
    subagents: BTreeMap<String, BTreeMap<String, bool>>,
    /// Worker-validated job continuations, scoped to an already entrusted thread.
    /// Cleared with every project-grant refresh and never persisted as authority.
    continuations: BTreeMap<String, Option<(PathBuf,bool)>>,
    event_gap: bool,
    _owner: File,
}
impl<R: RuntimeIo> HostExecutor<R> {
    pub fn open(path: &Path, mut runtime: R, mut policy: ExecutorPolicy) -> Result<Self> {
        policy.coordinator_directory = canonical(&policy.coordinator_directory)?;
        ensure!(policy.grants.len() <= 64, "Too many directory grants");
        for grant in &mut policy.grants {
            grant.root = canonical(&grant.root)?;
        }
        let path = if path.exists() {
            dunce::canonicalize(path)?
        } else {
            dunce::canonicalize(path.parent().context("Database parent required")?)?
                .join(path.file_name().context("Database filename required")?)
        };
        let owner = OpenOptions::new()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(path.with_extension("executor-lock"))?;
        fs2::FileExt::try_lock_exclusive(&owner).context("HostExecutor already owned")?;
        let db = Connection::open(path)?;
        db.busy_timeout(Duration::from_secs(5))?;
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS assistant_executor_state (singleton INTEGER PRIMARY KEY CHECK(singleton=1),data TEXT NOT NULL)")?;
        let saved: Option<String> = db
            .query_row(
                "SELECT data FROM assistant_executor_state WHERE singleton=1",
                [],
                |r| r.get(0),
            )
            .optional()?;
        let mut state: Durable = saved
            .map(|v| serde_json::from_str(&v))
            .transpose()?
            .unwrap_or_default();
        let health = runtime.health()?;
        valid_health(&health)?;
        if state.runtime_id.is_empty() {
            ensure!(state.empty_native_history() && state.not_dispatched.is_empty(), "Unidentified executor history");
            state.runtime_id = health.runtime_id.clone();
            state.generation = health.generation.clone();
        }
        // Persisted ownership belongs to this exact Host, never another profile.
        ensure!(
            state.runtime_id == health.runtime_id,
            "Runtime profile identity mismatch"
        );
        if state.generation != health.generation
            && state.empty_native_history()
            && health.online && health.initialized && health.protocol_verified
            && !health.reconciliation_required
        {
            small(&state.generation)?;
            // Non-dispatch tombstones contain no native work. Retain them
            // across clean restarts so old IDs remain permanently fenced.
            state.clean_generation = Some(CleanGeneration {
                previous_generation: state.generation.clone(),
                generation: health.generation.clone(),
                previous_cursor: state.cursor,
            });
            state.generation = health.generation.clone();
            state.cursor = 0;
            state.streaming_gap = false;
        }
        // Legacy text caches did not retain native item order. Rebuild them
        // from a fenced native snapshot instead of inventing an order.
        if !state.streaming.is_empty() && state.streaming_order.is_empty() {
            state.streaming_gap = true;
        }
        let event_gap = state.streaming_gap;
        let instance = Self {
            runtime,
            policy,
            db,
            state,
            pending: BTreeMap::new(),
            statuses: BTreeMap::new(),
            evidence: BTreeMap::new(),
            subagents: BTreeMap::new(),
            continuations: BTreeMap::new(),
            event_gap,
            _owner: owner,
        };
        instance.save()?;
        Ok(instance)
    }
    pub fn operation_records(&self) -> Vec<OperationRecord> {
        self.state.operations.values().cloned().collect()
    }
    pub fn streaming_text(&self) -> Vec<StreamObservation> {
        self.retained_streams().into_iter()
            .filter(|s| !self.state.streaming_stopped.contains(&s.operation_id)).collect()
    }
    /// Includes terminal items until the product has committed them to its timeline.
    pub fn retained_streams(&self) -> Vec<StreamObservation> {
        if self.state.streaming_gap {
            return vec![];
        }
        self.state
            .operations
            .values()
            .filter_map(|op| {
                self.stream_observation(&op.operation_id)
            })
            .collect()
    }
    pub fn acknowledge_streams(&mut self, operations: &[String]) -> Result<()> {
        let mut changed = false;
        for id in operations {
            if self.state.streaming_stopped.contains(id) && self.state.streaming_order.contains_key(id) {
                self.clear_stream(id);
                changed = true;
            }
        }
        if changed { self.save()?; }
        Ok(())
    }
    fn stream_observation(&self, operation: &str) -> Option<StreamObservation> {
        let order = self.state.streaming_order.get(operation)?;
        let messages = order.iter().filter_map(|item| {
            self.state.streaming.get(&format!("{operation}:{item}"))
                .filter(|text| !text.trim().is_empty())
                .map(|text| PublicMessage { id: format!("assistant-item:{operation}:{item}"), text: text.clone() })
        }).collect();
        Some(StreamObservation { operation_id: operation.into(), text: self.stream_text(operation).unwrap_or_default(), messages })
    }
    fn stream_text(&self, operation: &str) -> Option<String> {
        let order = self.state.streaming_order.get(operation)?;
        let parts = order
            .iter()
            .filter_map(|item| {
                self.state
                    .streaming
                    .get(&format!("{operation}:{item}"))
                    .map(String::as_str)
            })
            .collect::<Vec<_>>();
        (!parts.is_empty()).then(|| clip_stream(&parts.join("\n\n"), 65536))
    }
    fn store_stream(&mut self, operation: &str, item: &str, text: &str, append: bool) {
        if self.state.redacted_operations.contains(operation) {return;}
        let key = format!("{operation}:{item}");
        let old = self.state.streaming.get(&key);
        if append && old.is_some_and(|text| text.ends_with(STREAM_TRUNCATED)) {
            return;
        }
        if old.is_none() && self.state.streaming.len() >= 512 {
            return;
        }
        let budget = (1024 * 1024usize)
            .saturating_sub(
                self.state
                    .streaming
                    .values()
                    .map(String::len)
                    .sum::<usize>()
                    - old.map_or(0, String::len),
            )
            .min(65536);
        if budget < STREAM_TRUNCATED.len() {
            return;
        }
        let next = if append {
            format!("{}{text}", old.map(String::as_str).unwrap_or(""))
        } else {
            text.to_owned()
        };
        let order = self
            .state
            .streaming_order
            .entry(operation.into())
            .or_default();
        if !order.iter().any(|id| id == item) {
            order.push(item.into());
        }
        self.state.streaming.insert(key, clip_stream(&next, budget));
    }
    fn clear_stream(&mut self, operation: &str) {
        let prefix = format!("{operation}:");
        self.state
            .streaming
            .retain(|key, _| !key.starts_with(&prefix));
        self.state.streaming_order.remove(operation);
    }
    pub(crate) fn forget_conversation_text(&mut self,operations:&std::collections::BTreeSet<String>)->Result<()> {
        ensure!(!self.pending.values().any(|p|operations.contains(&p.operation_id)),"Conversation has pending native requests");
        for id in operations {self.clear_stream(id);self.state.activity.remove(id);self.statuses.remove(id);self.state.redacted_operations.insert(id.clone());}
        self.save()
    }
    pub fn pending_requests(&self) -> Vec<PendingRequest> {
        self.pending.values().cloned().collect()
    }
    pub fn cursor(&self) -> u64 {
        self.state.cursor
    }
    pub fn runtime_mut(&mut self) -> &mut R {
        &mut self.runtime
    }
    /// Trusted controller only: root must come from an authorized native thread
    /// cwd read, never phone path JSON. writable=true is explicit current-user
    /// write authorization. Grants are local to this worker lifetime.
    pub fn authorize_directory(&mut self, root: &Path, writable: bool) -> Result<()> {
        let root = canonical(root)?;
        if let Some(grant) = self
            .policy
            .grants
            .iter_mut()
            .find(|grant| within(&root, &grant.root) && within(&grant.root, &root))
        {
            if writable {
                grant.writable = true;
            }
            return Ok(());
        }
        ensure!(
            self.policy.grants.len() < 64,
            "Directory authorization limit reached"
        );
        self.policy.grants.push(DirectoryGrant { root, writable });
        Ok(())
    }
    /// Replace locally verified grants after project authority is re-read.
    /// Unlike additions, this can revoke a previous write grant.
    pub fn replace_directory_grants(&mut self, grants: Vec<DirectoryGrant>) -> Result<()> {
        ensure!(grants.len() <= 64, "Directory authorization limit reached");
        let mut verified: Vec<DirectoryGrant> = vec![];
        for grant in grants {
            let root = canonical(&grant.root)?;
            if let Some(old) = verified.iter_mut().find(|g| g.root == root) {
                old.writable |= grant.writable;
            } else {
                verified.push(DirectoryGrant {
                    root,
                    writable: grant.writable,
                });
            }
        }
        self.policy.grants = verified;
        self.continuations.clear();
        Ok(())
    }
    pub(crate) fn authorize_job_continuation(&mut self,thread:&str,directory:&Path,writes:bool,source_authorized:bool)->Result<()> {
        // A denied continuation must not fall through to the general grant for
        // Pocket-owned worktrees or a new native thread in the same tick.
        self.continuations.insert(thread.into(),None);
        ensure!(source_authorized,"Original job project authorization unavailable or revoked");
        let directory=canonical(directory)?;
        self.verify_job_continuation(thread,&directory,writes)?;
        self.continuations.insert(thread.into(),Some((directory,writes)));
        Ok(())
    }
    fn verify_job_continuation(&mut self,thread:&str,directory:&Path,writes:bool)->Result<()> {
        let generation=self.state.generation.clone();
        self.healthy(&generation,true)?;
        let owner=self.state.threads.get(thread).context("Job native owner unavailable")?;
        ensure!(owner.role==Role::Execution && owner.directory==directory && owner.writes==writes,
            "Job continuation cannot change directory or writes");
        let original=self.state.operations.get(owner.current_operation.as_deref().context("Job owner operation unavailable")?)
            .context("Job original operation unavailable")?.clone();
        let mapping=original.mapping.as_ref().context("Job original native mapping unavailable")?;
        ensure!(mapping.thread_id==thread && original.role==Role::Execution && original.directory==directory
            && original.writes==writes && !original.rejected,"Job original scope mismatch");
        ensure!(matches!(self.read_exact_status(&original.operation_id,mapping)?,
            ExecutionStatus::Completed(..)|ExecutionStatus::Failed(..)|ExecutionStatus::Interrupted(..)),"Job original turn not terminal");
        ensure!(!self.pending.values().any(|p|p.mapping.thread_id==thread),"Job still has pending input");
        self.require_idle_thread(thread)?;
        // Broker proof requires the exact current loaded owner/process and fresh
        // native settings. Retained cwd or a readable history alone cannot grant it.
        let proof=self.runtime.project_permissions(&self.state.runtime_id.clone(),thread,directory)?;
        ensure!(proof.runtime_id==self.state.runtime_id && proof.thread_id==thread
            && !proof.generation.is_empty() && !proof.revision.is_empty() && canonical(&proof.cwd)?==directory,
            "Job current permission identity changed");
        let settings=crate::settings::canonical(&proof.settings);
        ensure!(settings["activePermissionProfile"]["id"].is_null()
            && matches!(settings["sandboxPolicy"]["type"].as_str(),Some("readOnly"|"workspaceWrite"|"dangerFullAccess"))
            && (!writes || crate::assistant_product::project_writable(&settings)),"Job current permissions no longer allow original scope");
        self.healthy(&generation,true)?;
        Ok(())
    }
    fn continuation_authorized(&mut self,thread:&str,directory:&Path,writes:bool)->Result<bool> {
        let Some(scope)=self.continuations.get(thread) else {return Ok(false)};
        ensure!(scope.as_ref().is_some_and(|(root,allowed)|root==directory && *allowed==writes),
            "Original job continuation scope is not authorized");
        self.verify_job_continuation(thread,directory,writes)?;
        Ok(true)
    }
    /// Main may reject a validation error only before any native answer attempt.
    pub fn has_tool_answer_attempt(&self, scope: &NativeMapping, call_id: &str) -> Result<bool> {
        let Some(p) = self
            .pending
            .values()
            .find(|p| p.mapping == *scope && p.call_id.as_deref() == Some(call_id))
        else {
            return Ok(true);
        };
        Ok(self
            .state
            .answers
            .contains_key(&hash(&(&p.mapping, &p.native_id))?))
    }
    fn save(&self) -> Result<()> {
        self.db.execute("INSERT INTO assistant_executor_state(singleton,data) VALUES(1,?1) ON CONFLICT(singleton) DO UPDATE SET data=excluded.data", [serde_json::to_string(&self.state)?])?;
        Ok(())
    }
    fn healthy(&mut self, expected: &str, writing: bool) -> Result<RuntimeHealth> {
        let h = self.runtime.health()?;
        valid_health(&h)?;
        ensure!(
            h.runtime_id == self.state.runtime_id
                && h.generation == expected
                && h.generation == self.state.generation,
            "Host generation/profile mismatch"
        );
        ensure!(
            h.online && h.initialized && h.protocol_verified,
            "Host offline, uninitialized or protocol unverified"
        );
        if writing {
            ensure!(
                (!h.reconciliation_required || h.scoped_admission) && !self.event_gap,
                "Host/event stream requires reconciliation before new effects"
            );
        }
        Ok(h)
    }
    fn effect(&mut self, id: Value, method: &str, params: Value) -> Result<Value> {
        let key = native_key(&id)?;
        let hash = hash(&(method, &params))?;
        if let Some(previous) = self.state.effects.get(&key) {
            ensure!(
                previous.fingerprint == hash,
                "Stable native ID reused with different request"
            );
            return self
                .completed_receipt(&id)?
                .context("Native effect unresolved; never resend");
        }
        self.state.effects.insert(
            key.clone(),
            Effect {
                fingerprint: hash,
                accepted: false,
                rejected: false,
            },
        );
        self.save()?;
        let result = match self.runtime.request(id.clone(), method, params) {
            Ok(value) => value,
            Err(error) => {
                if error.downcast_ref::<RuntimeUnsupported>().is_some()
                    || error.downcast_ref::<pocket_runtime_ipc::client::AdmissionRejected>().is_some() {
                    self.state.effects.get_mut(&key).unwrap().rejected = true;
                    for op in self.state.operations.values_mut().filter(|op| {
                        op.mapping.is_none() && (op.thread_rpc_id == id || op.turn_rpc_id == id)
                    }) {
                        op.rejected = true;
                    }
                    self.save()?;
                }
                return Err(error);
            }
        };
        bounded_json(&result)?;
        self.state.effects.get_mut(&key).unwrap().accepted = true;
        self.save()?;
        Ok(result)
    }
    fn query(&mut self, method: &str, params: Value) -> Result<Value> {
        let id = json!(format!("assistant-read:{}", uuid::Uuid::new_v4()));
        let value = self.runtime.request(id, method, params)?;
        bounded_json(&value)?;
        Ok(value)
    }
    fn completed_receipt(&mut self, id: &Value) -> Result<Option<Value>> {
        let Some(response) = self.completed_envelope(id)? else {
            return Ok(None);
        };
        if let Some(error) = response.get("error") {
            anyhow::bail!("Native rejected request: {error}");
        }
        Ok(response.get("result").cloned())
    }

    fn completed_envelope(&mut self, id: &Value) -> Result<Option<Value>> {
        let receipt = self.runtime.receipt(id.clone())?;
        ensure!(
            receipt.generation == self.state.generation,
            "Receipt generation mismatch"
        );
        ensure!(
            matches!(
                receipt.state.as_str(),
                "missing" | "submitted" | "unknown" | "completed"
            ),
            "Invalid receipt state"
        );
        ensure!(
            receipt.response.is_none() || receipt.state == "completed",
            "Receipt payload without completion"
        );
        if receipt.state != "completed" {
            return Ok(None);
        }
        let Some(response) = receipt.response else {
            return Ok(None);
        };
        bounded_json(&response)?;
        ensure!(response["id"] == *id, "Receipt native ID mismatch");
        ensure!(
            response.is_object()
                && (response.get("result").is_some() ^ response.get("error").is_some()),
            "Invalid receipt envelope"
        );
        Ok(Some(response))
    }
    fn dispatch(&mut self, req: StartRequest, resume: bool, stage: &mut StartFailure) -> Result<NativeMapping> {
        small(&req.operation_id)?;
        small(&req.host_generation)?;
        ensure!(!self.state.not_dispatched.contains_key(&req.operation_id), "Original operation proven not dispatched; explicit new intent required");
        bounded_text(&req.prompt, 65536)?;
        crate::assistant::inputs::validate_inputs(&req.inputs)?;
        bounded_text(&req.instructions, 131072)?;
        req.settings.validate()?;
        *stage=StartFailure::HostReadiness;
        self.healthy(&req.host_generation, true)?;
        ensure!(
            req.thread_id.is_some() == resume,
            "Start/resume thread mismatch"
        );
        *stage=StartFailure::DirectoryAuthorization;
        let directory = match req.role {
            Role::Coordinator => {
                ensure!(
                    !req.writes && req.directory.is_none(),
                    "Coordinator must retain its personal workspace and delegate project writes"
                );
                self.policy.coordinator_directory.clone()
            }
            Role::Execution => {
                let directory = canonical(
                    req.directory
                        .as_ref()
                        .context("Execution directory required")?,
                )?;
                let continuation=match req.thread_id.as_deref() {
                    Some(thread) if self.state.operations.contains_key(&req.operation_id)=>self.continuations.get(thread).and_then(Option::as_ref)
                        .is_some_and(|(root,writes)|root==&directory && *writes==req.writes),
                    Some(thread)=>self.continuation_authorized(thread,&directory,req.writes)?,None=>false,
                };
                ensure!(
                    self.policy
                        .grants
                        .iter()
                        .any(|g| within(&directory, &g.root)
                            && (!req.writes || g.writable)
                            && canonical(&g.root).is_ok_and(|actual| actual == g.root)) || continuation,
                    "Execution directory/write not authorized"
                );
                directory
            }
        };
        let fingerprint = request_hash(&req)?;
        *stage=StartFailure::OriginalOperation;
        if let Some(saved) = self.state.operations.get(&req.operation_id) {
            ensure!(
                saved.fingerprint == fingerprint,
                "Service operation ID reused with different input"
            );
            ensure!(!saved.rejected, "Original preflight rejected; explicit new intent required");
            if let Some(mapping) = &saved.mapping {
                return Ok(mapping.clone());
            }
            return self
                .recover_mapping(&req.operation_id)?
                .context("Original start unresolved; do not resubmit");
        }
        if let Some(thread) = &req.thread_id {
            *stage=StartFailure::ThreadOwnership;
            let owner = self
                .state
                .threads
                .get(thread)
                .context("Unmanaged thread is observation-only")?;
            ensure!(
                    (owner.generation == req.host_generation || self.continuations.get(thread).and_then(Option::as_ref)
                        .is_some_and(|(root,writes)|req.role==Role::Execution && root==&directory && *writes==req.writes))
                    && owner.role == req.role
                    && owner.directory == directory
                    && owner.writes == req.writes,
                "Thread role/directory/permission changed"
            );
            if let Some(previous) = owner.current_operation.clone() {
                *stage=StartFailure::PreviousTurnUnverified;
                let mapping = self.state.operations[&previous]
                    .mapping
                    .clone()
                    .context("Previous turn mapping unresolved")?;
                let status = self.read_exact_status(&previous, &mapping)?;
                ensure!(
                    matches!(
                        status,
                        ExecutionStatus::Completed(..)
                            | ExecutionStatus::Failed(..)
                            | ExecutionStatus::Interrupted(..)
                    ),
                    "Previous turn is not proven stopped; resume could steer it"
                );
            }
            *stage=StartFailure::ThreadStateRead;
            self.require_idle_thread(thread)?;
        }
        // None deliberately inherits the native profile's model/provider. The
        // public directory may omit custom provider models and is not a default.
        *stage=StartFailure::ModelSelection;
        let model = if let Some(effort) = req.settings.effort.as_deref() {
            Some(crate::assistant::model_capabilities::verify_native_effort(
                req.settings.model.as_deref(), effort, |method, params| self.query(method, params),
            )?)
        } else {
            req.settings.model.as_deref().map(|m| self.select_model(Some(m))).transpose()?
        };
        let thread_rpc_id = rpc_id(&req.operation_id, "thread");
        let turn_rpc_id = rpc_id(&req.operation_id, "turn");
        let tool_revision = req.thread_id.as_ref().map_or(TOOL_REVISION, |thread| {
            self.state.threads[thread].tool_revision
        });
        let op = OperationRecord {
            operation_id: req.operation_id.clone(),
            generation: req.host_generation.clone(),
            role: req.role,
            permission_mode: req.settings.permission_mode,
            directory: directory.clone(),
            writes: req.writes,
            fingerprint,
            thread_rpc_id: thread_rpc_id.clone(),
            turn_rpc_id: turn_rpc_id.clone(),
            thread_submitted: false,
            turn_submitted: false,
            thread_id: req.thread_id.clone(),
            mapping: None,
            rejected: false,
            tool_revision,
            last_error: None,
        };
        self.state.operations.insert(req.operation_id.clone(), op);
        *stage=StartFailure::IntentPersistence;
        self.save()?;
        self.state
            .operations
            .get_mut(&req.operation_id)
            .unwrap()
            .thread_submitted = true;
        self.save()?;
        let thread_params = protocol::thread_params(&req, &directory, model.as_deref(), resume);
        *stage=StartFailure::NativeThreadRequest;
        let result = self.effect(
            thread_rpc_id,
            if resume {
                "thread/resume"
            } else {
                "thread/start"
            },
            thread_params,
        )?;
        *stage=StartFailure::NativeThreadReadback;
        // A new thread must start on the verified model. A loaded thread answers a resume with
        // the model of its last turn; the user may have chosen another since, and the turn names
        // the verified one itself.
        ensure!(
            resume || model
                .as_ref()
                .is_none_or(|model| result["model"].as_str() == Some(model.as_str())),
            "Native changed the verified model"
        );
        // A thread that is still loaded answers a resume with the policy of its last turn, not
        // the one asked for. When the user has since allowed more (full access), that answer is
        // the stricter of the two and the turn itself carries the selected policy; at worst the
        // turn is held to less than was allowed. The other way round nothing here proves the turn
        // will be held to less, so it is refused: the service continues in a fresh thread instead.
        let widened = resume && !req.settings.permission_mode.is_ask()
            && matches!(result["approvalPolicy"].as_str(), Some("on-request" | "never"))
            && matches!(result["sandbox"]["type"].as_str(), Some("readOnly" | "workspaceWrite" | "dangerFullAccess"));
        ensure!(
            (widened || result["approvalPolicy"] == protocol::approval_policy(&req)) && result["approvalsReviewer"] == "user",
            "Native did not retain the selected approval policy"
        );
        ensure!(
            widened || result["sandbox"]["type"] == protocol::sandbox_type(&req),
            "Native did not retain assistant sandbox mode"
        );
        let native_cwd = PathBuf::from(
            result["cwd"]
                .as_str()
                .context("Native thread cwd missing")?,
        );
        ensure!(
            canonical(&native_cwd)? == directory,
            "Native thread cwd changed"
        );
        let thread = result["thread"]["id"]
            .as_str()
            .context("thread/start/resume missing actual native id")?
            .to_owned();
        small(&thread)?;
        if let Some(expected) = &req.thread_id {
            ensure!(*expected == thread, "Resumed another native thread");
        }
        if let Some(existing) = self.state.threads.get(&thread) {
            ensure!(
                resume && existing.role == req.role,
                "thread/start returned already owned thread"
            );
        }
        self.state.threads.insert(
            thread.clone(),
            ThreadOwner {
                role: req.role,
                directory: directory.clone(),
                writes: req.writes,
                generation: req.host_generation.clone(),
                current_operation: None,
                tool_revision,
            },
        );
        self.state
            .operations
            .get_mut(&req.operation_id)
            .unwrap()
            .thread_id = Some(thread.clone());
        self.save()?;
        *stage=StartFailure::HostReadiness;
        self.healthy(&req.host_generation, true)?;
        *stage=StartFailure::DirectoryAuthorization;
        ensure!(
            canonical(&directory)? == directory,
            "Directory changed before native turn"
        );
        if resume {
            *stage=StartFailure::ThreadStateRead;
            self.require_idle_thread(&thread)?;
        }
        *stage=StartFailure::IntentPersistence;
        self.state
            .operations
            .get_mut(&req.operation_id)
            .unwrap()
            .turn_submitted = true;
        self.save()?;
        *stage=StartFailure::NativeTurnRequest;
        let result = self.effect(
            turn_rpc_id,
            "turn/start",
            protocol::turn_params(&req, &thread, &directory, model.as_deref()),
        )?;
        *stage=StartFailure::NativeTurnReadback;
        let turn = result["turn"]["id"]
            .as_str()
            .context("turn/start missing actual native id")?
            .to_owned();
        small(&turn)?;
        let mapping = NativeMapping {
            host_generation: req.host_generation,
            thread_id: thread,
            turn_id: turn,
        };
        self.accept_mapping(&req.operation_id, mapping.clone())?;
        Ok(mapping)
    }
    fn accept_mapping(&mut self, id: &str, mapping: NativeMapping) -> Result<()> {
        let op = self.state.operations.get(id).context("Unowned operation")?;
        ensure!(
            mapping.host_generation == op.generation
                && op.thread_id.as_deref() == Some(&mapping.thread_id),
            "Mapping identity mismatch"
        );
        ensure!(
            !self
                .state
                .operations
                .values()
                .any(|o| o.operation_id != id && o.mapping.as_ref() == Some(&mapping)),
            "Native turn already mapped"
        );
        self.state.operations.get_mut(id).unwrap().mapping = Some(mapping.clone());
        if let Some(owner) = self.state.threads.get_mut(&mapping.thread_id) {
            owner.current_operation = Some(id.into());
        }
        self.statuses
            .insert(id.into(), ExecutionStatus::Running(mapping));
        self.evidence.insert(id.into(), std::time::Instant::now());
        self.save()
    }
    /// A turn that is running, or waiting for its user, with recent evidence. Its end arrives
    /// through the same ordered, gap-checked stream, so native history (a whole page of turns
    /// with every item, read from a rollout that may be large) is not read again on every
    /// beat: that reading took over a second on a real thread and held up every other request.
    fn live_status(&self, id: &str) -> Option<ExecutionStatus> {
        let window = self.runtime.live_status_reuse();
        let status = self.statuses.get(id)?;
        (matches!(status, ExecutionStatus::Running(..) | ExecutionStatus::Waiting(..))
            && !self.event_gap
            && self.evidence.get(id).is_some_and(|at| at.elapsed() < window))
        .then(|| status.clone())
    }
    fn recover_mapping(&mut self, id: &str) -> Result<Option<NativeMapping>> {
        let mut op = self
            .state
            .operations
            .get(id)
            .cloned()
            .context("Unowned operation")?;
        if let Some(mapping) = op.mapping {
            return Ok(Some(mapping));
        }
        if op.thread_id.is_none() && op.thread_submitted {
            if let Some(value) = self.completed_receipt(&op.thread_rpc_id)? {
                let thread = value["thread"]["id"]
                    .as_str()
                    .context("Missing thread id in receipt")?
                    .to_owned();
                small(&thread)?;
                op.thread_id = Some(thread.clone());
                self.state.threads.insert(
                    thread,
                    ThreadOwner {
                        role: op.role,
                        directory: op.directory.clone(),
                        writes: op.writes,
                        generation: op.generation.clone(),
                        current_operation: None,
                        tool_revision: op.tool_revision,
                    },
                );
                self.state.operations.insert(id.into(), op.clone());
                self.save()?;
            }
        }
        if op.turn_submitted {
            if let Some(value) = self.completed_receipt(&op.turn_rpc_id)? {
                let turn = value["turn"]["id"]
                    .as_str()
                    .context("Missing turn id in receipt")?
                    .to_owned();
                small(&turn)?;
                let mapping = NativeMapping {
                    host_generation: op.generation,
                    thread_id: op
                        .thread_id
                        .context("Turn receipt without thread evidence")?,
                    turn_id: turn,
                };
                self.accept_mapping(id, mapping.clone())?;
                return Ok(Some(mapping));
            }
        }
        Ok(None)
    }
    fn select_model(&mut self, requested: Option<&str>) -> Result<String> {
        // Catalogs need not enumerate private provider models. A fixed local
        // read of this Host's effective config is authoritative for its current
        // model, without reading or rewriting credentials/provider files.
        if let Some(requested) = requested {
            if self
                .query("config/read", json!({"includeLayers":false}))
                .ok()
                .is_some_and(|config| config["config"]["model"].as_str() == Some(requested))
            {
                small(requested)?;
                return Ok(requested.into());
            }
        }
        let mut cursor: Option<String> = None;
        let mut seen = std::collections::BTreeSet::new();
        let mut default = None;
        for _ in 0..8 {
            let page = self.query(
                "model/list",
                json!({"cursor":cursor,"limit":100,"includeHidden":false}),
            )?;
            let entries = page["data"]
                .as_array()
                .context("Invalid native model directory")?;
            ensure!(entries.len() <= 100, "Oversize native model page");
            for entry in entries {
                if entry["hidden"].as_bool() != Some(false) {
                    continue;
                }
                let model = entry["model"]
                    .as_str()
                    .context("Native model name missing")?;
                small(model)?;
                if requested == Some(model)
                    || requested.is_some_and(|s| entry["id"].as_str() == Some(s))
                {
                    return Ok(model.into());
                }
                if entry["isDefault"].as_bool() == Some(true) {
                    default = Some(model.to_owned());
                }
            }
            cursor = page["nextCursor"].as_str().map(str::to_owned);
            if cursor.is_none() {
                break;
            }
            ensure!(
                seen.insert(cursor.clone()),
                "Native model pagination repeats"
            );
        }
        ensure!(
            requested.is_none(),
            "Requested model not in native directory"
        );
        default.context("No verified native default model")
    }
    fn answer_pending(&mut self, pending: PendingRequest, result: Value) -> Result<()> {
        self.healthy(&pending.mapping.host_generation, false)?;
        ensure!(
            self.state
                .threads
                .get(&pending.mapping.thread_id)
                .and_then(|owner| owner.current_operation.as_deref())
                == Some(pending.operation_id.as_str()),
            "Native answer targets an old turn"
        );
        let key = hash(&(&pending.mapping, &pending.native_id))?;
        let fingerprint = hash(&result)?;
        if let Some(old) = self.state.answers.get(&key) {
            ensure!(
                old.fingerprint == fingerprint,
                "Native answer reused with different content"
            );
            ensure!(old.accepted, "Native answer unresolved; never resend");
            return self.runtime.confirm_answer_receipt(&pending.mapping.host_generation, &pending.native_id);
        }
        self.state.answers.insert(
            key.clone(),
            Effect {
                fingerprint,
                accepted: false,
                rejected: false,
            },
        );
        self.save()?;
        self.runtime.answer(pending.native_id.clone(), result)?;
        self.mark_answer_accepted(&key)?;
        self.runtime.confirm_answer_receipt(&pending.mapping.host_generation, &pending.native_id)
    }
    fn attempt(&mut self, req: StartRequest, resume: bool) -> Result<NativeMapping> {
        let existing=self.state.operations.contains_key(&req.operation_id);
        let mut stage=StartFailure::RequestValidation;
        let result=self.dispatch(req.clone(),resume,&mut stage).map_err(|error| {
            if error.downcast_ref::<StartFailure>().is_some() {error} else {error.context(stage)}
        });
        // A locally rejected preflight that made no native effect has positive
        // evidence of non-dispatch, rather than leaking an unreconcilable lease.
        if result.is_err()
            && !self.state.operations.contains_key(&req.operation_id)
            && !self.state.not_dispatched.contains_key(&req.operation_id)
            && small(&req.operation_id).is_ok()
            && small(&req.host_generation).is_ok()
            && ["thread", "turn"].iter().all(|phase| {
                native_key(&rpc_id(&req.operation_id, phase))
                    .is_ok_and(|id| !self.state.effects.contains_key(&id))
            })
            && !self.state.threads.values().any(|owner| {
                owner.current_operation.as_deref() == Some(req.operation_id.as_str())
            })
        {
            self.state.operations.insert(
                req.operation_id.clone(),
                OperationRecord {
                    operation_id: req.operation_id.clone(),
                    generation: req.host_generation.clone(),
                    role: req.role,
                    permission_mode: req.settings.permission_mode,
                    directory: req
                        .directory
                        .clone()
                        .unwrap_or(self.policy.coordinator_directory.clone()),
                    writes: req.writes,
                    fingerprint: request_hash(&req)?,
                    thread_rpc_id: rpc_id(&req.operation_id, "thread"),
                    turn_rpc_id: rpc_id(&req.operation_id, "turn"),
                    thread_submitted: false,
                    turn_submitted: false,
                    thread_id: None,
                    mapping: None,
                    rejected: true,
                    tool_revision: TOOL_REVISION,
                    last_error: result.as_ref().err().and_then(|e|e.downcast_ref::<StartFailure>()).copied(),
                },
            );
            if let Err(error) = self.save() {
                self.state.operations.remove(&req.operation_id);
                return Err(error);
            }
        }
        if !existing && let Err(error)=&result
            && let Some(record)=self.state.operations.get_mut(&req.operation_id)
            && record.last_error.is_none()
        {
            record.last_error=error.downcast_ref::<StartFailure>().copied();
            self.save()?;
        }
        result
    }

    fn legacy_non_dispatch(&mut self, req: &StatusRequest) -> Result<ExecutionStatus> {
        small(&req.operation_id)?;
        small(&req.host_generation)?;
        if req.mapping.is_some() {
            return Ok(ExecutionStatus::Unknown);
        }
        let thread_rpc_id = rpc_id(&req.operation_id, "thread");
        let turn_rpc_id = rpc_id(&req.operation_id, "turn");
        if let Some(proof) = self.state.not_dispatched.get(&req.operation_id) {
            // A saved proof remains valid after later clean transitions or
            // new work. Its intent identity must never follow the live Host.
            return Ok(if proof.expected_generation.as_deref().unwrap_or(&proof.generation) == req.host_generation
                && proof.previous_generation != proof.generation
                && proof.thread_rpc_id == thread_rpc_id && proof.turn_rpc_id == turn_rpc_id
            { ExecutionStatus::NotDispatched } else { ExecutionStatus::Unknown });
        }
        let Some(transition) = self.state.clean_generation.clone() else {
            return Ok(ExecutionStatus::Unknown);
        };
        if transition.generation != self.state.generation
            || transition.previous_generation == transition.generation
        {
            return Ok(ExecutionStatus::Unknown);
        }
        // Missing receipts alone never prove non-dispatch. The persisted clean
        // transition and still-empty write-ahead journal are both required:
        // every native write reserves durable history first, and that history
        // is never pruned. Thus an intent from an intervening, now absent Host
        // may be checked against the current Host without rewriting its ID.
        // Service calls status only for its already durable operation intents.
        if !self.state.empty_native_history() || self.state.not_dispatched.len() >= 256
            || self.healthy(&transition.generation, true).is_err()
        {
            return Ok(ExecutionStatus::Unknown);
        }
        for id in [&thread_rpc_id, &turn_rpc_id] {
            let receipt = self.runtime.receipt(id.clone())?;
            if receipt.generation != transition.generation
                || receipt.state != "missing" || receipt.response.is_some()
            {
                return Ok(ExecutionStatus::Unknown);
            }
        }
        self.healthy(&transition.generation, true)?;
        self.state.not_dispatched.insert(req.operation_id.clone(), MissingDispatchReceipts {
            previous_generation: transition.previous_generation,
            generation: transition.generation,
            expected_generation: Some(req.host_generation.clone()),
            thread_rpc_id,
            turn_rpc_id,
        });
        if let Err(error) = self.save() {
            self.state.not_dispatched.remove(&req.operation_id);
            return Err(error);
        }
        Ok(ExecutionStatus::NotDispatched)
    }
}
impl<R: RuntimeIo> Executor for HostExecutor<R> {
    fn name_thread_if_unnamed(&mut self, thread: &str, name: &str) -> Result<()> {
        self.name_execution_thread(thread, name)
    }
    fn validate_directory(&mut self, directory: &Path, writes: bool) -> Result<()> {
        self.healthy(&self.state.generation.clone(), true)?;
        let directory = canonical(directory)?;
        ensure!(
            self.policy.grants.iter().any(|grant| {
                (!writes || grant.writable)
                    && within(&directory, &grant.root)
                    && canonical(&grant.root).is_ok_and(|actual| actual == grant.root)
            }),
            "Project directory/write not authorized"
        );
        Ok(())
    }
    fn reconcile_tool_answer(&mut self, scope: &NativeMapping, call_id: &str) -> Result<bool> {
        self.healthy(&scope.host_generation, false)?;
        let Some(pending) = self
            .pending
            .values()
            .find(|p| p.mapping == *scope && p.call_id.as_deref() == Some(call_id))
        else {
            return Ok(true); // authoritative pending snapshot has retired it
        };
        let Some(answer) = self
            .state
            .answers
            .get(&hash(&(&pending.mapping, &pending.native_id))?)
        else {
            return Ok(false);
        };
        ensure!(answer.accepted, "Native answer unresolved; never resend");
        Ok(true)
    }
    fn needs_tool_upgrade(&self, thread: &str) -> Result<bool> {
        let owner = self
            .state
            .threads
            .get(thread)
            .context("Unmanaged thread")?;
        Ok(owner.generation != self.state.generation || owner.tool_revision < TOOL_REVISION)
    }
    fn append_status(
        &mut self,
        id: &str,
        mapping: &NativeMapping,
        message: &str,
    ) -> Result<AppendOutcome> {
        self.append_inputs_status(id,mapping,message,&[])
    }
    fn append_inputs_status(&mut self,id:&str,mapping:&NativeMapping,message:&str,inputs:&[AssistantInput])->Result<AppendOutcome> {
        self.healthy(&mapping.host_generation, false)?;
        let native_id = rpc_id(id, "append");
        let Some(effect) = self.state.effects.get(&native_key(&native_id)?) else {
            return Ok(AppendOutcome::Rejected);
        };
        let params = json!({"threadId":mapping.thread_id,"expectedTurnId":mapping.turn_id,"input":crate::assistant::inputs::native_input(message,inputs)});
        ensure!(
            effect.fingerprint == hash(&("turn/steer", &params))?,
            "Append identity reused with different content"
        );
        if effect.rejected {
            return Ok(AppendOutcome::Rejected);
        }
        let Some(envelope) = self.completed_envelope(&native_id)? else {
            return Ok(AppendOutcome::Uncertain);
        };
        if envelope.get("error").is_some() {
            return Ok(AppendOutcome::Rejected);
        }
        Ok(if envelope["result"]["turnId"] == mapping.turn_id {
            AppendOutcome::Delivered
        } else {
            AppendOutcome::Uncertain
        })
    }
    fn append(
        &mut self,
        id: &str,
        mapping: &NativeMapping,
        message: &str,
    ) -> Result<AppendOutcome> {
        self.append_inputs(id,mapping,message,&[])
    }
    fn append_inputs(&mut self,id:&str,mapping:&NativeMapping,message:&str,inputs:&[AssistantInput])->Result<AppendOutcome> {
        bounded_text(id, 512)?;
        bounded_text(message, 65536)?;
        self.healthy(&mapping.host_generation, true)?;
        let params = json!({"threadId":mapping.thread_id,"expectedTurnId":mapping.turn_id,"input":crate::assistant::inputs::native_input(message,inputs)});
        let native_id = rpc_id(id, "append");
        let key = native_key(&native_id)?;
        if self.state.effects.contains_key(&key) {
            return self.append_inputs_status(id, mapping, message,inputs);
        }
        crate::assistant::inputs::validate_inputs(inputs)?;
        if !self.runtime.supports("turn/steer", &params) {
            return Ok(AppendOutcome::Unsupported);
        }
        let operation = self
            .state
            .operations
            .values()
            .find(|op| op.mapping.as_ref() == Some(mapping))
            .cloned()
            .context("Append target is not managed")?;
        ensure!(
            self.state
                .threads
                .get(&mapping.thread_id)
                .and_then(|t| t.current_operation.as_ref())
                == Some(&operation.operation_id),
            "Append target is not the current turn"
        );
        ensure!(
            operation.role == Role::Execution,
            "Only execution tasks accept targeted input"
        );
        ensure!(
            self.policy
                .grants
                .iter()
                .any(|grant| within(&operation.directory, &grant.root)
                    && (!operation.writes || grant.writable)
                    && canonical(&grant.root).is_ok_and(|root| root == grant.root)),
            "Append directory/write authorization changed"
        );
        let value = match self.effect(native_id, "turn/steer", params) {
            Ok(value) => value,
            Err(error) if error.downcast_ref::<RuntimeUnsupported>().is_some() => {
                return Ok(AppendOutcome::Rejected);
            }
            Err(error) => return Err(error),
        };
        ensure!(
            value["turnId"] == mapping.turn_id,
            "Append receipt targets another turn"
        );
        Ok(AppendOutcome::Delivered)
    }
    fn can_resume(
        &mut self,
        thread: &str,
        role: Role,
        directory: Option<&Path>,
        writes: bool,
    ) -> Result<bool> {
        let Some(owner) = self.state.threads.get(thread).cloned() else {
            return Ok(false);
        };
        let Some(directory) = directory else {
            return Ok(false);
        };
        let continuation=role==Role::Execution && self.continuation_authorized(thread,&canonical(directory)?,writes)?;
        if (owner.generation != self.state.generation && !continuation)
            || owner.role != role
            || owner.directory != canonical(directory)?
            || owner.writes != writes
            || (role == Role::Coordinator && owner.tool_revision < TOOL_REVISION)
        {
            return Ok(false);
        }
        if let Some(id) = owner.current_operation {
            let Some(mapping) = self
                .state
                .operations
                .get(&id)
                .and_then(|o| o.mapping.clone())
            else {
                return Ok(false);
            };
            if !matches!(
                self.read_exact_status(&id, &mapping)?,
                ExecutionStatus::Completed(..)
                    | ExecutionStatus::Failed(..)
                    | ExecutionStatus::Interrupted(..)
            ) {
                return Ok(false);
            }
        }
        self.require_idle_thread(thread)?;
        Ok(true)
    }
    fn start(&mut self, req: StartRequest) -> Result<NativeMapping> {
        self.attempt(req, false)
    }
    fn resume(&mut self, req: StartRequest) -> Result<NativeMapping> {
        self.attempt(req, true)
    }
    fn read(&mut self, req: ReadRequest) -> Result<Vec<SessionView>> {
        let generation = self.state.generation.clone();
        self.healthy(&generation, false)?;
        match req {
            ReadRequest::Sessions { limit } => {
                ensure!((1..=100).contains(&limit), "Invalid read limit");
                let value = self.query("thread/list", json!({"limit":limit,"archived":false}))?;
                value["data"]
                    .as_array()
                    .context("Invalid thread list")?
                    .iter()
                    .take(limit)
                    .map(protocol::session_view)
                    .collect()
            }
            ReadRequest::Thread { thread_id, limit } => {
                small(&thread_id)?;
                ensure!((1..=100).contains(&limit), "Invalid read limit");
                let meta = self.query(
                    "thread/read",
                    json!({"threadId":thread_id,"includeTurns":false}),
                )?;
                let mut view = protocol::session_view(&meta["thread"])?;
                ensure!(view.thread_id == thread_id, "Read thread identity mismatch");
                let turns=self.query("thread/turns/list",json!({"threadId":thread_id,"limit":limit,"sortDirection":"desc","itemsView":"full"}))?;
                let text = protocol::turn_summaries(&turns)?;
                if !text.is_empty() {
                    view.summary = text;
                }
                Ok(vec![view])
            }
        }
    }
    fn directory(&mut self, request: project_directory::DirectoryRequest) -> Result<Value> {
        request.validate()?;
        let value = self.runtime.directory(request)?;
        bounded_json(&value)?;
        Ok(value)
    }
    fn artifact(&mut self, id: &str, version: &str, offset: u64) -> Result<Value> {
        let value = self.runtime.artifact(id, version, offset)?;
        bounded_json(&value)?;
        Ok(value)
    }
    fn status(&mut self, req: StatusRequest) -> Result<ExecutionStatus> {
        let Some(op) = self.state.operations.get(&req.operation_id).cloned() else {
            return self.legacy_non_dispatch(&req);
        };
        if op.generation != req.host_generation {
            return Ok(ExecutionStatus::Unknown);
        };
        if let Some(supplied) = &req.mapping {
            ensure!(
                op.mapping.as_ref() == Some(supplied),
                "Supplied mapping not verified by executor"
            );
        }
        if op.rejected && op.mapping.is_none() {
            // This local proof does not need a reachable Host. A failed save
            // must never let optimistic rejection state clear Service Unknown.
            self.save()?;
            return Ok(ExecutionStatus::NotDispatched);
        }
        if self.healthy(&op.generation, false).is_err() || self.event_gap {
            return Ok(ExecutionStatus::Unknown);
        }
        let recovered = self.recover_mapping(&req.operation_id);
        let mapping = match recovered {
            Ok(Some(m)) => m,
            Ok(None) => {
                if !op.turn_submitted && (op.thread_id.is_some() || !op.thread_submitted) {
                    return Ok(ExecutionStatus::NotDispatched);
                }
                return Ok(ExecutionStatus::Unknown);
            }
            Err(_) => return Ok(ExecutionStatus::Unknown),
        };
        if let Some(status) = self.statuses.get(&req.operation_id) {
            if matches!(
                status,
                ExecutionStatus::Completed(..)
                    | ExecutionStatus::Failed(..)
                    | ExecutionStatus::Interrupted(..)
            ) {
                return Ok(status.clone());
            }
        }
        if let Some(status) = self.live_status(&req.operation_id) {
            return Ok(status);
        }
        self.read_exact_status(&req.operation_id, &mapping)
    }
    fn validate_response(&mut self, req: &ResponseRequest) -> Result<()> {
        small(&req.command_id)?;
        let p = self
            .pending
            .get(&req.request_id)
            .cloned()
            .context("Native request is not currently pending")?;
        ensure!(
            p.operation_id == req.operation_id && p.mapping == req.mapping && p.call_id.is_none(),
            "Answer target mismatch"
        );
        if self.state.operations[&p.operation_id].role == Role::Coordinator
            && self.state.operations[&p.operation_id].permission_mode.is_ask()
            && matches!(req.response, HumanResponse::Approval { approved: true })
            && !(p.method == "mcpServer/elicitation/request"
                && protocol::is_simple_mcp_approval(&p.params))
        {
            anyhow::bail!(
                "Read-only coordinator cannot receive permission expansion; entrust an execution task"
            );
        }
        protocol::human_response(&p, &req.response)?;
        ensure!(
            self.state
                .threads
                .get(&p.mapping.thread_id)
                .and_then(|owner| owner.current_operation.as_deref())
                == Some(p.operation_id.as_str()),
            "Native answer targets an old turn"
        );
        Ok(())
    }
    fn validate_tools(&mut self, response: &ToolResponse) -> Result<()> {
        let pending = self
            .pending
            .values()
            .find(|p| {
                p.mapping == response.scope && p.call_id.as_deref() == Some(&response.call_id)
            })
            .context("Dynamic call is not pending for this turn")?;
        ensure!(
            self.state
                .threads
                .get(&pending.mapping.thread_id)
                .and_then(|owner| owner.current_operation.as_deref())
                == Some(pending.operation_id.as_str()),
            "Dynamic answer targets an old turn"
        );
        protocol::tool_response(&response.result, true)?;
        Ok(())
    }
    fn respond(&mut self, req: ResponseRequest) -> Result<()> {
        self.validate_response(&req)?;
        let p = self
            .pending
            .get(&req.request_id)
            .cloned()
            .context("Native request is not currently pending")?;
        let response = protocol::human_response(&p, &req.response)?;
        self.answer_pending(p, response)
    }
    fn interrupt(&mut self, mapping: NativeMapping) -> Result<()> {
        self.healthy(&mapping.host_generation, false)?;
        let op = self
            .state
            .operations
            .values()
            .find(|o| o.mapping.as_ref() == Some(&mapping))
            .cloned()
            .context("Unmanaged turn is observation-only")?;
        // What was known of this turn is about to change: read it afresh next time.
        self.evidence.remove(&op.operation_id);
        self.effect(
            rpc_id(&op.operation_id, "interrupt"),
            "turn/interrupt",
            json!({"threadId":mapping.thread_id,"turnId":mapping.turn_id}),
        )?;
        Ok(())
    }
    fn tools(&mut self, response: ToolResponse) -> Result<()> {
        let p = self
            .pending
            .values()
            .find(|p| {
                p.mapping == response.scope && p.call_id.as_deref() == Some(&response.call_id)
            })
            .cloned()
            .context("Dynamic call is not pending for this turn")?;
        self.answer_pending(p, protocol::tool_response(&response.result, true)?)
    }
}
fn small(s: &str) -> Result<()> {
    bounded_text(s, 256)
}
const STREAM_TRUNCATED: &str = "\n[stream truncated]";
fn clip_stream(text: &str, max: usize) -> String {
    if text.len() <= max {
        return text.to_owned();
    }
    let mut end = max.saturating_sub(STREAM_TRUNCATED.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}{}", &text[..end], STREAM_TRUNCATED)
}
fn bounded_text(s: &str, max: usize) -> Result<()> {
    ensure!(
        !s.is_empty() && s.len() <= max && !s.contains('\0'),
        "Invalid bounded text"
    );
    Ok(())
}
fn bounded_json(v: &Value) -> Result<()> {
    ensure!(
        serde_json::to_vec(v)?.len() <= 4 * 1024 * 1024,
        "Native payload too large"
    );
    Ok(())
}
fn hash<T: Serialize>(v: &T) -> Result<String> {
    Ok(format!("{:x}", Sha256::digest(serde_json::to_vec(v)?)))
}
fn request_hash(req: &StartRequest) -> Result<String> {
    let legacy=hash(&(
        &req.operation_id,
        &req.host_generation,
        req.role,
        &req.thread_id,
        &req.prompt,
        &req.directory,
        req.writes,
        &req.settings,
        &req.instructions,
    ))?;
    if req.inputs.is_empty() {Ok(legacy)} else {hash(&(legacy,&req.inputs))}
}
fn rpc_id(op: &str, phase: &str) -> Value {
    json!(format!(
        "assistant:{}:{phase}",
        format!("{:x}", Sha256::digest(op.as_bytes()))
    ))
}
fn native_key(v: &Value) -> Result<String> {
    match v {
        Value::String(s) => {
            small(s)?;
            Ok(format!("s:{s}"))
        }
        Value::Number(n) if n.is_i64() || n.is_u64() => Ok(format!("n:{n}")),
        _ => anyhow::bail!("Invalid native id"),
    }
}
fn canonical(p: &Path) -> Result<PathBuf> {
    ensure!(p.is_absolute(), "Path must be absolute");
    let p = dunce::canonicalize(p)?;
    ensure!(p.is_dir(), "Directory missing");
    Ok(p)
}
fn within(p: &Path, r: &Path) -> bool {
    #[cfg(windows)]
    {
        Path::new(&p.to_string_lossy().to_lowercase())
            .starts_with(Path::new(&r.to_string_lossy().to_lowercase()))
    }
    #[cfg(not(windows))]
    {
        p.starts_with(r)
    }
}
fn valid_health(h: &RuntimeHealth) -> Result<()> {
    small(&h.runtime_id)?;
    small(&h.generation)
}
#[cfg(test)]
#[path = "assistant_executor/tests.rs"]
mod tests;
