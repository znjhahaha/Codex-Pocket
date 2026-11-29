use super::*;

/// Metadata has its own write-ahead journal: it must not become an unowned
/// task effect during generation migration, or change a task's dispatch proof.
/// Keep the actual attempt even when a later native name resolves the work.
#[derive(Clone, Default, Serialize, Deserialize)]
pub(super) struct ThreadName {
    complete: bool,
    attempt: Option<NameAttempt>,
}

#[derive(Clone, Serialize, Deserialize)]
struct NameAttempt {
    rpc_id: Value,
    generation: String,
    name: String,
}

impl<R: RuntimeIo> HostExecutor<R> {
    pub(super) fn name_execution_thread(&mut self, thread: &str, name: &str) -> Result<()> {
        small(thread)?;
        ensure!(
            self.state
                .threads
                .get(thread)
                .is_some_and(|owner| owner.role == Role::Execution),
            "Naming target is not an owned execution thread"
        );
        let record = self
            .state
            .thread_names
            .get(thread)
            .cloned()
            .unwrap_or_default();
        if record.complete {
            return Ok(());
        }
        let health = self.naming_host(false)?;
        let receipt = if let Some(attempt) = &record.attempt {
            self.name_receipt(attempt, &health.generation)
        } else {
            Ok(false)
        };
        if matches!(receipt, Ok(true)) {
            return self.save_thread_name(
                thread,
                ThreadName {
                    complete: true,
                    ..record
                },
            );
        }

        let read_params = json!({"threadId":thread,"includeTurns":false});
        ensure!(
            self.runtime.supports("thread/read", &read_params),
            "Native thread name read unsupported"
        );
        let response = self.query("thread/read", read_params)?;
        let native = response
            .get("thread")
            .and_then(Value::as_object)
            .context("Native thread missing")?;
        ensure!(
            native.get("id").and_then(Value::as_str) == Some(thread),
            "Native thread identity mismatch"
        );
        // A preview is not a title. Missing or malformed names are unknown,
        // while every nonempty string is an existing name to preserve.
        let named = match native.get("name") {
            Some(Value::Null) => false,
            Some(Value::String(name)) => !name.is_empty(),
            _ => anyhow::bail!("Native thread name unavailable"),
        };
        let current = self.naming_host(false)?;
        ensure!(
            current.generation == health.generation,
            "Naming Host changed during read"
        );
        if named {
            return self.save_thread_name(
                thread,
                ThreadName {
                    complete: true,
                    ..record
                },
            );
        }
        if record.attempt.is_some() {
            receipt?;
            anyhow::bail!("Native name effect unresolved; never resend");
        }

        let name = name.trim();
        bounded_text(name, 512)?;
        let params = json!({"threadId":thread,"name":name});
        ensure!(
            self.runtime.supports("thread/name/set", &params),
            "Native thread naming unsupported"
        );
        let current = self.naming_host(true)?;
        ensure!(
            current.generation == health.generation,
            "Naming Host changed before submission"
        );
        let id = rpc_id(thread, "name");
        let record = ThreadName {
            complete: false,
            attempt: Some(NameAttempt {
                rpc_id: id.clone(),
                generation: current.generation,
                name: name.into(),
            }),
        };
        self.save_thread_name(thread, record.clone())?;
        // Like effect(), persist before dispatch and never resubmit an existing
        // intent, including after a transport error or a failed completion save.
        let result = self.runtime.request(id, "thread/name/set", params)?;
        bounded_json(&result)?;
        ensure!(result.is_object(), "Invalid native name result");
        self.save_thread_name(
            thread,
            ThreadName {
                complete: true,
                ..record
            },
        )
    }

    fn naming_host(&mut self, writing: bool) -> Result<RuntimeHealth> {
        let health = self.runtime.health()?;
        valid_health(&health)?;
        ensure!(
            health.runtime_id == self.state.runtime_id,
            "Naming runtime profile mismatch"
        );
        ensure!(
            health.online && health.initialized && health.protocol_verified,
            "Naming Host unavailable"
        );
        if writing {
            ensure!(
                !health.reconciliation_required || health.scoped_admission,
                "Naming Host requires reconciliation"
            );
        }
        // Retained Execution ownership survives process generations. Naming
        // neither resumes its old turn nor borrows the old directory grant.
        Ok(health)
    }

    fn name_receipt(&mut self, attempt: &NameAttempt, current_generation: &str) -> Result<bool> {
        let receipt = if attempt.generation == current_generation {
            self.runtime.receipt(attempt.rpc_id.clone())?
        } else {
            self.runtime
                .historical_receipt(attempt.rpc_id.clone(), &attempt.generation)?
        };
        ensure!(
            receipt.generation == attempt.generation,
            "Name receipt generation mismatch"
        );
        ensure!(
            matches!(
                receipt.state.as_str(),
                "missing" | "submitted" | "unknown" | "completed"
            ),
            "Invalid name receipt state"
        );
        ensure!(
            receipt.response.is_none() || receipt.state == "completed",
            "Name receipt payload without completion"
        );
        let Some(response) = receipt.response else {
            return Ok(false);
        };
        bounded_json(&response)?;
        ensure!(
            response["id"] == attempt.rpc_id,
            "Name receipt identity mismatch"
        );
        ensure!(
            response.is_object()
                && (response.get("result").is_some() ^ response.get("error").is_some()),
            "Invalid name receipt envelope"
        );
        ensure!(
            response.get("error").is_none(),
            "Native name request rejected"
        );
        ensure!(
            response["result"].is_object(),
            "Invalid native name receipt result"
        );
        Ok(true)
    }

    fn save_thread_name(&mut self, thread: &str, record: ThreadName) -> Result<()> {
        let previous = self.state.thread_names.insert(thread.into(), record);
        if let Err(error) = self.save() {
            match previous {
                Some(previous) => {
                    self.state.thread_names.insert(thread.into(), previous);
                }
                None => {
                    self.state.thread_names.remove(thread);
                }
            }
            return Err(error);
        }
        Ok(())
    }
}
