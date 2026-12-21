//! A conversation held on the CLI for a phone is given back when nobody is looking at it.
//!
//! Opening a conversation on a phone loads it in the shared CLI daemon, and a loaded
//! conversation has one writer: Codex Desktop then says "This is open in another app" for as
//! long as Pocket keeps its subscription. Pocket needs the conversation only while a phone has
//! it in front, a turn is running, something waits for an answer, or one of its terminals is
//! still alive. Otherwise the subscription is dropped; Codex unloads a conversation nobody is
//! subscribed to once it has been idle (60 s by default), and Desktop can open it. A phone that
//! comes back reads the conversation again, which subscribes again, or recovers it from history.
use super::*;
use anyhow::ensure;
use std::time::Instant;

/// How long nobody may have been looking before the conversation is given back.
pub(super) const UNSEEN: Duration = Duration::from_secs(12);
/// Candidates are looked over this often; the drive round itself turns every two seconds.
const LOOK: Duration = Duration::from_secs(4);

#[derive(Default)]
pub(super) struct Unseen {
    /// Runtime and thread, and since when no phone has had it in front.
    since: HashMap<(String, String), Instant>,
    looked: Option<Instant>,
}

struct Candidate {
    runtime: String,
    generation: String,
    store: String,
    rpc: Rpc,
    threads: Vec<String>,
}

impl Broker {
    pub(super) async fn yield_unseen_threads(&self) {
        self.yield_unseen_threads_after(UNSEEN).await
    }
    pub(super) async fn yield_unseen_threads_after(&self, unseen: Duration) {
        let now = Instant::now();
        {
            let mut memory = self.unseen.lock().unwrap_or_else(|e| e.into_inner());
            if memory.looked.is_some_and(|at| now.duration_since(at) < LOOK) && unseen == UNSEEN {
                return;
            }
            memory.looked = Some(now);
        }
        // A conversation recovered for a phone is this connection's from the moment it is resumed, whether or
        // not it has been read through the helper since. The access store before the state, as everywhere.
        let recovered = self.access.lock().await.migrations.values().filter(|m| m.phase == "ready")
            .filter_map(|m| m.runtime.clone().map(|runtime| (runtime, m.thread.clone()))).collect::<BTreeSet<_>>();
        let candidates = {
            let state = self.state.lock().await;
            state.runtimes.iter().filter(|(_, r)| r.rpc.online() && r.inventory_ready && r.source == "cli"
                && matches!(r.role, native::NativeRole::CliDaemon)
                && r.capabilities.supports("thread/unsubscribe", &json!({"threadId":"t"}))
                // Unloading a conversation ends the terminals it left running: without a way to
                // ask for them, nothing is given back.
                && r.capabilities.supports("thread/backgroundTerminals/list", &json!({"threadId":"t","limit":1})))
                .map(|(id, r)| Candidate { runtime: id.clone(), generation: r.connection_id.clone(), store: r.store.clone(), rpc: r.rpc.clone(),
                    threads: r.loaded.iter().filter(|thread| r.subscribed.contains(*thread) || recovered.contains(&(id.clone(), (*thread).clone())))
                        .filter(|thread| !state.pending.values().any(|p|
                        p.runtime == *id && p.event["params"]["threadId"] == **thread)).cloned().collect() })
                .collect::<Vec<_>>()
        };
        let viewed = self.push.viewed().await;
        let due = {
            let mut memory = self.unseen.lock().unwrap_or_else(|e| e.into_inner());
            let current = candidates.iter().flat_map(|c| c.threads.iter().map(|t| (c.runtime.clone(), t.clone())))
                .filter(|(_, thread)| !viewed.contains(thread)).collect::<BTreeSet<_>>();
            memory.since.retain(|key, _| current.contains(key));
            current.into_iter().filter(|key| {
                let since = *memory.since.entry(key.clone()).or_insert(now);
                now.duration_since(since) >= unseen
            }).collect::<BTreeSet<_>>()
        };
        for candidate in &candidates {
            for thread in candidate.threads.iter().filter(|t| due.contains(&(candidate.runtime.clone(), (*t).clone()))) {
                if !self.yield_thread(candidate, thread).await {
                    // Busy, or not ours to give: it is looked at afresh once it has been quiet again.
                    self.unseen.lock().unwrap_or_else(|e| e.into_inner()).since.remove(&(candidate.runtime.clone(), thread.clone()));
                }
            }
        }
    }

    /// True when the subscription was given up.
    async fn yield_thread(&self, candidate: &Candidate, thread: &str) -> bool {
        let Candidate { runtime, generation, store, rpc, .. } = candidate;
        if self.coordinator_visibility().map_or(true, |v| v.internal(store, Some(thread))) { return false }
        {
            let access = self.access.lock().await;
            let key = format!("{store}\0{thread}");
            if access.operation_pending(&key) || access.migrations.get(&key).is_some_and(|m| m.phase != "ready") { return false }
        }
        let call = |method: &'static str, params: Value| {
            let rpc = rpc.clone();
            async move { tokio::time::timeout(Duration::from_secs(8), rpc.call(method, params)).await.ok().and_then(Result::ok) }
        };
        let Some(read) = call("thread/read", json!({"threadId":thread,"includeTurns":false})).await else { return false };
        let status = &read["thread"]["status"];
        if read["thread"]["id"] != thread || status["type"].as_str().or(status.as_str()) != Some("idle") { return false }
        let Some(terminals) = call("thread/backgroundTerminals/list", json!({"threadId":thread,"limit":1})).await else { return false };
        if terminals["data"].as_array().is_none_or(|rows| !rows.is_empty()) { return false }
        // No phone write may be on its way to this conversation while its events are let go.
        let _write = self.writes.lock().await;
        if self.push.viewed().await.contains(thread) { return false }
        {
            let state = self.state.lock().await;
            let Some(r) = state.runtimes.get(runtime).filter(|r| r.rpc.online() && r.connection_id == *generation) else { return false };
            if !r.loaded.contains(thread) || state.pending.values().any(|p| p.runtime == *runtime && p.event["params"]["threadId"] == thread) {
                return false
            }
        }
        // A read in the next scan would otherwise subscribe again at once.
        self.access.lock().await.unwatch(runtime, thread);
        let result = tokio::time::timeout(Duration::from_secs(15), rpc.call("thread/unsubscribe", json!({"threadId":thread}))).await;
        let released = matches!(&result, Ok(Ok(v)) if matches!(v["status"].as_str(), Some("unsubscribed" | "notSubscribed" | "notLoaded")));
        let mut state = self.state.lock().await;
        if let Some(r) = state.runtimes.get_mut(runtime).filter(|r| r.connection_id == *generation) {
            // Unknown is treated as gone: the next write or read of the conversation subscribes again.
            r.subscribed.remove(thread);
        }
        released
    }

    /// A write to a conversation that is still loaded but whose events were given back takes
    /// them again first, so the turn it starts is seen.
    pub(super) async fn subscribe_before_write(&self, runtime: &str, generation: &str, rpc: &Rpc, thread: &str) -> Result<()> {
        let needed = self.state.lock().await.runtimes.get(runtime).is_some_and(|r| r.connection_id == generation && r.source == "cli"
            && matches!(r.role, native::NativeRole::CliDaemon) && r.loaded.contains(thread) && !r.subscribed.contains(thread)
            // One begun here is heard from already, and cannot be resumed until something has been said in it.
            && !r.begun.contains(thread)
            && r.capabilities.supports("thread/resume", &json!({"threadId":thread,"excludeTurns":true})));
        if !needed { return Ok(()) }
        let result = rpc.call("thread/resume", json!({"threadId":thread,"excludeTurns":true})).await?;
        ensure!(result["thread"]["id"] == thread, "Native runtime did not resume this thread");
        if let Some(r) = self.state.lock().await.runtimes.get_mut(runtime).filter(|r| r.connection_id == generation) {
            r.subscribed.insert(thread.to_owned());
        }
        self.watch_cli(runtime, thread).await;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use super::super::tests::{fixture, peer};

    async fn subscribed(b: &Arc<Broker>, thread: &str) {
        let mut state = b.state.lock().await;
        let r = state.runtimes.get_mut("cli").unwrap();
        r.loaded.insert(thread.into());
        r.subscribed.insert(thread.into());
        r.inventory_ready = true;
    }
    async fn answer(cli: &mut native::test_peer::Peer, method: &str, result: Value) -> Value {
        let request = cli.recv().await;
        assert_eq!(request["method"], method);
        cli.reply(&request, result).await;
        request
    }

    #[tokio::test]
    async fn a_conversation_nobody_is_looking_at_is_given_back_once_it_is_quiet() {
        let (_dir, b) = fixture().await;
        let mut cli = peer(&b, "cli", "cli").await;
        subscribed(&b, "t").await;
        b.watch_cli("cli", "t").await;
        // First look only notes that nobody has it in front.
        b.yield_unseen_threads_after(Duration::from_secs(3600)).await;
        cli.assert_idle().await;
        let task = tokio::spawn({ let b = b.clone(); async move { b.yield_unseen_threads_after(Duration::ZERO).await } });
        answer(&mut cli, "thread/read", json!({"thread":{"id":"t","status":{"type":"idle"}}})).await;
        answer(&mut cli, "thread/backgroundTerminals/list", json!({"data":[]})).await;
        let request = answer(&mut cli, "thread/unsubscribe", json!({"status":"unsubscribed"})).await;
        assert_eq!(request["params"], json!({"threadId":"t"}));
        task.await.unwrap();
        assert!(b.state.lock().await.runtimes["cli"].subscribed.is_empty());
        assert!(!b.access.lock().await.wants_subscription("cli", "t"));
    }

    #[tokio::test]
    async fn one_in_front_of_a_phone_or_still_at_work_is_kept() {
        let (_dir, b) = fixture().await;
        let mut cli = peer(&b, "cli", "cli").await;
        subscribed(&b, "seen").await;
        b.push.presence("phone", Some("seen".into()), true).await;
        b.yield_unseen_threads_after(Duration::ZERO).await;
        cli.assert_idle().await;
        // In the background the phone is not looking; a running turn still keeps the conversation.
        b.push.presence("phone", Some("seen".into()), false).await;
        let task = tokio::spawn({ let b = b.clone(); async move { b.yield_unseen_threads_after(Duration::ZERO).await } });
        answer(&mut cli, "thread/read", json!({"thread":{"id":"seen","status":{"type":"active","activeFlags":[]}}})).await;
        task.await.unwrap();
        cli.assert_idle().await;
        // So does a terminal it left running: unloading the conversation would end it.
        let task = tokio::spawn({ let b = b.clone(); async move { b.yield_unseen_threads_after(Duration::ZERO).await } });
        answer(&mut cli, "thread/read", json!({"thread":{"id":"seen","status":{"type":"idle"}}})).await;
        answer(&mut cli, "thread/backgroundTerminals/list", json!({"data":[{"processId":"7","itemId":"i"}]})).await;
        task.await.unwrap();
        cli.assert_idle().await;
        assert!(b.state.lock().await.runtimes["cli"].subscribed.contains("seen"));
    }

    #[tokio::test]
    async fn a_conversation_begun_here_is_written_to_without_being_resumed_and_is_not_given_back_while_nothing_is_said_in_it() {
        let (_dir, b) = fixture().await;
        let mut cli = peer(&b, "cli", "cli").await;
        {
            let mut state = b.state.lock().await;
            let r = state.runtimes.get_mut("cli").unwrap();
            r.loaded.insert("fresh".into());
            r.begun.insert("fresh".into());
            r.inventory_ready = true;
        }
        b.watch_cli("cli", "fresh").await;
        let (rpc, generation) = { let s = b.state.lock().await; (s.runtimes["cli"].rpc.clone(), s.runtimes["cli"].connection_id.clone()) };
        // Codex has nothing to resume it from yet, and this connection hears from it as it is.
        b.subscribe_before_write("cli", &generation, &rpc, "fresh").await.unwrap();
        cli.assert_idle().await;
        // Given back, it would be gone: nothing of it has been written down.
        b.yield_unseen_threads_after(Duration::from_secs(3600)).await;
        b.yield_unseen_threads_after(Duration::ZERO).await;
        cli.assert_idle().await;
        assert!(b.state.lock().await.runtimes["cli"].begun.contains("fresh"));
    }

    #[tokio::test]
    async fn a_write_to_a_conversation_given_back_but_still_loaded_takes_its_events_again() {
        let (_dir, b) = fixture().await;
        let mut cli = peer(&b, "cli", "cli").await;
        subscribed(&b, "t").await;
        let (rpc, generation) = { let s = b.state.lock().await; (s.runtimes["cli"].rpc.clone(), s.runtimes["cli"].connection_id.clone()) };
        b.subscribe_before_write("cli", &generation, &rpc, "t").await.unwrap();
        cli.assert_idle().await;
        b.state.lock().await.runtimes.get_mut("cli").unwrap().subscribed.clear();
        let task = tokio::spawn({ let b = b.clone(); async move { b.subscribe_before_write("cli", &generation, &rpc, "t").await } });
        let request = answer(&mut cli, "thread/resume", json!({"thread":{"id":"t"}})).await;
        assert_eq!(request["params"], json!({"threadId":"t","excludeTurns":true}));
        task.await.unwrap().unwrap();
        assert!(b.state.lock().await.runtimes["cli"].subscribed.contains("t"));
        assert!(b.access.lock().await.wants_subscription("cli", "t"));
    }
}
