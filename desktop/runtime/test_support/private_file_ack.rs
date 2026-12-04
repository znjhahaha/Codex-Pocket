use super::*;

// Publish with the legacy algorithm only AFTER submit, inside the same ack()
// call. No outer installer turn can repair this replacement on our behalf.
struct Supervisor<F> { publish: F, submitted: bool }
impl<F: FnMut(&Request) -> Result<()>> Adapter for Supervisor<F> {
    fn capture(&mut self, _: u32) -> Result<ProcessIdentity> { bail!("unused") }
    fn presence(&mut self, _: &ProcessIdentity) -> maintenance::Presence {
        // Mismatched acknowledgements must fail, never poll for 12 real seconds.
        if self.submitted { maintenance::Presence::Gone } else { maintenance::Presence::Alive }
    }
    fn read(&mut self, _: &Path, _: u64) -> Result<Vec<u8>> { bail!("unused") }
    fn rpc(&mut self, _: &Path, _: &str, _: Value) -> Result<Value> { bail!("unused") }
    fn spawn(&mut self, _: &UpgradeStatus, _: &str, _: &CheckpointRef, _: bool) -> Result<u32> { bail!("unused") }
    fn submit(&mut self, _: &Path, r: &Request) -> Result<()> {
        (self.publish)(r)?;
        self.submitted = true;
        Ok(())
    }
    fn tick(&mut self) {}
}

pub(crate) fn roundtrip(
    migration: &crate::local_update::file_owner::Migration,
    s: UpgradeStatus,
    action: Action,
    publish: impl FnMut(&Request) -> Result<()>,
) -> Result<()> {
    let identity = |pid, name: &str| ProcessIdentity { pid, created_at: 1,
        executable: s.install_root.join("bin").join(&s.from_generation).join(name) };
    let owner = Owner { supervisor: identity(10,"pocket-supervisor.exe"), agent: identity(11,"pocket-agent.exe"),
        generation: s.from_generation.clone(), run: uuid::Uuid::new_v4().to_string() };
    let d = Durable { protocol:1, operation_id:s.operation_id.clone(), from_generation:s.from_generation.clone(),
        to_generation:s.to_generation.clone(), source:owner.clone(), current:owner,
        coordinator:identity(12,"pocket-upgrade.exe"), prior_remote:true, routes:json!({}), computer_id:"fixture".into(),
        ready:None, final_checkpoint:None, active_id:uuid::Uuid::new_v4().to_string(), verify_id:uuid::Uuid::new_v4().to_string(),
        rollback_id:uuid::Uuid::new_v4().to_string(), stage:"recovering".into(), spawn_pid:None, spawn_identity:None };
    let mut adapter = Installer { inner:Supervisor {publish, submitted:false}, migration, status:s.clone() };
    ack(&mut adapter, &s, &d, action)
}
