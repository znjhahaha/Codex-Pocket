//! The signed application is replaceable; execution generations and journals
//! live outside it. Sparkle never owns a Runtime Host or the Codex desktop.
use crate::{installation, launcher, process, storage, supervisor::upgrade};
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{path::{Path, PathBuf}, process::Command};

pub use pocket_core::macos::is_preview;
fn bundle() -> Result<PathBuf> {
    let exe=std::env::current_exe()?;
    let contents=exe.parent().filter(|p|p.file_name().is_some_and(|n|n=="MacOS"))
        .and_then(Path::parent).filter(|p|p.file_name().is_some_and(|n|n=="Contents"))
        .context("macos_manager_bundle_required")?;
    Ok(contents.parent().context("macos_manager_bundle_required")?.to_owned())
}
// The private relaunch record pins the seal observed when the manager prepared
// its own app. A replacement preview must first be opened by the tester.
fn verify_bundle(app:&Path)->Result<Option<String>> {
    if is_preview() {
        ensure!(app.is_absolute() && app.extension().is_some_and(|ext| ext == "app"), "macos_manager_bundle_required");
        let mut verify = Command::new("/usr/bin/codesign");
        verify.args(["--verify", "--deep", "--strict"]).arg(app);
        process::run_bounded(verify, 30).context("macos_preview_seal_invalid")?;
        let output = Command::new("/usr/bin/codesign").args(["--display", "--verbose=3"]).arg(app).output()?;
        let details = String::from_utf8_lossy(&output.stderr);
        ensure!(output.status.success()
            && details.lines().any(|line| line == "Signature=adhoc")
            && details.lines().any(|line| line == "Identifier=dev.codexpocket.desktop.preview"),
            "macos_preview_identity_invalid");
        let hash = details.lines().find_map(|line| line.strip_prefix("CDHash="))
            .filter(|h| h.len() == 40 && h.bytes().all(|b| b.is_ascii_hexdigit()))
            .context("macos_preview_cdhash_missing")?;
        return Ok(Some(hash.to_owned()));
    }
    let team=option_env!("POCKET_TEAM_ID").context("macos_publisher_not_configured")?;
    ensure!(team.len()==10 && team.bytes().all(|b|b.is_ascii_uppercase()||b.is_ascii_digit()),"macos_publisher_invalid");
    let requirement=format!("=anchor apple generic and identifier \"dev.codexpocket.desktop\" and certificate leaf[subject.OU] = \"{team}\"");
    let mut verify=Command::new("/usr/bin/codesign");
    verify.args(["--verify","--deep","--strict","-R",&requirement]).arg(app);
    process::run_bounded(verify,30)?;
    Ok(None)
}
fn pointer(root:&Path,state:&Path,generation:&str)->Result<Value> {
    let launcher=root.join("pocket-launcher");
    Ok(json!({"version":3,"installRoot":root,"stateDirectory":state,"generation":generation,
        "releaseHash":generation,"bridge":launcher,"launcherHash":pocket_core::admission::file_sha256(&launcher)?}))
}
fn journal(state:&Path)->PathBuf { storage::control(state).join("macos-install.json") }

/// Called at manager launch. A partial initial install retries immutable staging;
/// an existing state is never initialized again. An update records intent first.
pub fn prepare()->Result<(PathBuf,PathBuf)> {
    let app=bundle()?;
    let cdhash=verify_bundle(&app)?;
    let root=storage::install_root()?;storage::private_dir(&root)?;
    storage::private_dir(&root.join("control"))?;
    let _lock=storage::Lock::acquire(&root.join("control/macos-install.lock"))?;
    let source=app.join("Contents/Resources/runtime");
    upgrade::local::verify_generation_inventory(&source)?;
    let generation=installation::generation(&source)?;
    let state=root.join("agent");storage::private_dir(&state)?;
    storage::private_dir(&storage::control(&state))?;
    let bins=root.join("bin");storage::private_dir(&bins)?;
    let target=bins.join(&generation);
    if !target.exists() {
        let staging=tempfile::Builder::new().prefix("stage-").tempdir_in(&bins)?;
        let manifest:Value=storage::read(&source.join(crate::platform::MANIFEST))?;
        for entry in manifest["files"].as_array().context("macos_payload_invalid")? {
            let name=entry["path"].as_str().context("macos_payload_invalid")?;
            let destination=staging.path().join(name);
            if let Some(parent)=destination.parent(){std::fs::create_dir_all(parent)?;}
            std::fs::copy(source.join(name),&destination)?;
        }
        std::fs::copy(source.join(crate::platform::MANIFEST),staging.path().join(crate::platform::MANIFEST))?;
        upgrade::local::verify_generation_inventory(staging.path())?;
        std::fs::rename(staging.path(),&target)?;
    }
    upgrade::local::verify_generation_inventory(&target)?;
    let mut manager=json!({"bundle":app});
    if let Some(hash)=cdhash {
        ensure!(installation::generation(&target)? == generation, "macos_preview_staged_manifest_changed");
        manager["cdhash"]=json!(hash);
    }
    storage::atomic(&root.join("macos-manager.json"),&manager)?;
    let record=root.join("desktop-install.json");
    if !record.exists() {
        // Stable entry retains its ABI; subsequent updates select an immutable
        // generation through the pointer rather than replacing a running entry.
        let staged=tempfile::NamedTempFile::new_in(&root)?;
        std::fs::copy(launcher::verified_exe(&target,"pocket-launcher.exe")?,staged.path())?;
        staged.as_file().sync_all()?;
        staged.persist(root.join("pocket-launcher"))?;
        if !state.join("config.json").exists() {
            let mut init=Command::new(launcher::verified_exe(&target,"pocket-agent.exe")?);
            init.args(["init","--state"]).arg(&state).arg("--json");process::run_bounded(init,30)?;
        }
        storage::atomic(&record,&pointer(&root,&state,&generation)?)?;
    } else {
        let (current,installed_state)=launcher::resolve_release(&root)?;
        ensure!(installed_state==state,"macos_install_state_changed");
        let from=installation::generation(&current)?;
        let existing=if journal(&state).exists(){storage::read::<Value>(&journal(&state))?}else{Value::Null};
        if from!=generation && crate::macos_update::stage_allowed(&existing,&from,&generation)? {
            if existing.is_object(){storage::atomic(&storage::control(&state).join(format!("macos-install-{}.json",existing["to"].as_str().context("macos_update_target_missing")?)),&existing)?;}
            storage::atomic(&journal(&state),&json!({"schema":1,"phase":"staged","from":from,"to":generation,
                "previous":storage::read::<Value>(&record)?,"updatedAt":storage::now()}))?;
        }
    }
    advance_update(&root,&state)?;
    launcher::resolve_release(&root)
}

/// Reuses the authenticated checkpoint/release protocol. It waits for writes and
/// requires preserved native tasks. No kill, process-name enumeration or replay.
pub fn advance_update(root:&Path,state:&Path)->Result<()> {
    if !journal(state).exists(){return Ok(())}
    let _lock=storage::Lock::acquire(&root.join("control/macos-advance.lock"))?;
    let mut record:Value=storage::read(&journal(state))?;
    if matches!(record["phase"].as_str(),Some("succeeded"|"rolled_back"|"failed")){return Ok(())}
    let from=record["from"].as_str().context("macos_update_source_missing")?.to_owned();
    let to=record["to"].as_str().context("macos_update_target_missing")?.to_owned();
    ensure!(from.len()==64&&to.len()==64&&from.bytes().chain(to.bytes()).all(|b|b.is_ascii_hexdigit()),"macos_update_generation_invalid");
    upgrade::local::verify_generation_inventory(&root.join("bin").join(&to))?;
    let mut deferred=false;
    if let Some(status)=upgrade::read_status(state)? {
        if status.from_generation==from&&status.to_generation==to {
            if status.phase==upgrade::Phase::WaitingRestart {
                ensure!(status.checkpoint.is_none(),"macos_deferred_handoff_has_checkpoint");
                deferred=true;
            } else if status.phase.terminal(){return finish_handoff(root,state,&status)}
            else {
            // The coordinator owns its locks and survives the manager. A repeat
            // invocation is safe: the same journal/operation is used, never a new write.
            upgrade::resume_upgrade(root,state)?;
            return Ok(())
            }
        }
        ensure!(status.phase.terminal(),"macos_other_handoff_active");
    }
    let (installed,installed_state)=launcher::resolve_release(root)?;
    ensure!(installed_state==state,"macos_update_state_changed");
    let selected=installation::generation(&installed)?;
    ensure!(selected==from||selected==to,"macos_update_pointer_changed");
    crate::macos_update::validate_previous(&record["previous"],root,state,&from)?;
    // A genuinely stopped background can start directly from the new payload.
    // Hold all three ownership locks across pointer publication. External hosts
    // keep their old generation and are discovered by the replacement broker.
    let cold=(||->Result<_>{Ok((storage::Lock::acquire(&root.join("control/supervisor.lock"))?,
        storage::Lock::acquire(&storage::control(state).join("supervisor.lock"))?,
        storage::Lock::acquire(&state.join("agent.lock"))?))})();
    if let Ok(_owners)=cold {
        storage::atomic(&root.join("desktop-install.json"),&pointer(root,state,&to)?)?;
        record["phase"]=json!("cold_start_pending");storage::atomic(&journal(state),&record)?;
        return Ok(())
    }
    if record["phase"]=="cold_start_pending" {
        let health=process::local_control(state,"status",json!({}))?;
        ensure!(health["helperRuntime"]["generation"]==to && health["protocol"]==1,"macos_cold_start_unconfirmed");
        let pid=health["helperRuntime"]["pid"].as_u64().and_then(|n|u32::try_from(n).ok()).context("macos_helper_pid_missing")?;
        let (identity,image)=pocket_core::native_process::macos::inspect(pid)?;
        ensure!(health["helperRuntime"]["processIdentity"]["createdAt"]==identity.created_at
            && image==launcher::verified_exe(&root.join("bin").join(&to),"pocket-agent.exe")?,"macos_cold_start_identity_changed");
        record["phase"]=json!("succeeded");storage::atomic(&journal(state),&record)?;return Ok(())
    }
    if deferred {
        // An older helper without handoff support remains selected until all
        // three owner locks prove that its background has stopped naturally.
        storage::atomic(&root.join("desktop-install.json"),&record["previous"])?;
        record["phase"]=json!("waiting_restart");storage::atomic(&journal(state),&record)?;
        return Ok(())
    }
    record["phase"]=json!("switching");storage::atomic(&journal(state),&record)?;
    storage::atomic(&root.join("desktop-install.json"),&pointer(root,state,&to)?)?;
    match upgrade::request_upgrade(root,state,&from) {
        Ok(status)=>{ if status.phase.terminal(){finish_handoff(root,state,&status)?;} },
        Err(error)=>{
            // A failed dispatch may have a durable coordinator intent. Never
            // restore the pointer under an active/releasing coordinator.
            if upgrade::read_status(state)?.is_none() {
                storage::atomic(&root.join("desktop-install.json"),&record["previous"])?;
                record["phase"]=json!("failed");storage::atomic(&journal(state),&record)?;
            }
            return Err(error)
        }
    }
    Ok(())
}
pub fn finish_handoff(root:&Path,state:&Path,status:&upgrade::UpgradeStatus)->Result<()> {
    let mut record:Value=storage::read(&journal(state))?;
    ensure!(record["from"]==status.from_generation&&record["to"]==status.to_generation,"macos_handoff_changed");
    crate::macos_update::validate_previous(&record["previous"],root,state,&status.from_generation)?;
    let (selected,selected_state)=launcher::resolve_release(root)?;
    ensure!(selected_state==state && [status.from_generation.as_str(),status.to_generation.as_str()].contains(&installation::generation(&selected)?.as_str()),"macos_handoff_pointer_changed");
    match status.phase {
        upgrade::Phase::Succeeded=>record["phase"]=json!("succeeded"),
        upgrade::Phase::RolledBack=>{
            storage::atomic(&root.join("desktop-install.json"),&record["previous"])?;
            record["phase"]=json!("rolled_back");
        },
        upgrade::Phase::WaitingRestart=>{
            ensure!(status.checkpoint.is_none(),"macos_deferred_handoff_has_checkpoint");
            storage::atomic(&root.join("desktop-install.json"),&record["previous"])?;
            record["phase"]=json!("waiting_restart");
        },
        upgrade::Phase::Failed=>record["phase"]=json!("failed"),
        _=>return Ok(()),
    }
    record["updatedAt"]=json!(storage::now());
    storage::atomic(&journal(state),&record)
}
pub fn open_manager(state:&Path,background:bool)->Result<Command> {
    let root=storage::install_root()?;
    let record:Value=storage::read(&root.join("macos-manager.json"))?;
    let app=PathBuf::from(record["bundle"].as_str().context("macos_manager_path_missing")?);
    if let Some(hash)=verify_bundle(&app)? {
        ensure!(record["cdhash"].as_str()==Some(hash.as_str()), "macos_preview_bundle_changed");
        ensure!(state==root.join("agent"), "macos_preview_state_changed");
    }
    let mut command=Command::new("/usr/bin/open");
    command.arg("-a").arg(app).arg("--args").arg("--state").arg(state);
    if background{command.arg("--background");}
    Ok(command)
}
pub fn login(action:&str)->Result<Value> {
    ensure!(["Status","Enable","Disable","OpenSettings"].contains(&action),"macos_login_action_invalid");
    let app=bundle()?;verify_bundle(&app)?;
    let mut command=Command::new(app.join("Contents/MacOS/pocket-login"));command.arg(action);
    Ok(serde_json::from_slice(&process::run_bounded(command,20)?)?)
}
pub fn open_codex()->Result<()> {
    let app=pocket_core::macos::codex_app()?;
    let mut command=Command::new("/usr/bin/open");command.arg("-a").arg(app.bundle);
    process::run_bounded(command,10)?;Ok(())
}
pub fn public_status(state:&Path)->Value {
    let handoff=storage::read::<Value>(&journal(state)).unwrap_or(Value::Null);
    json!({"phase":if handoff["phase"]=="failed"{"failed"}else if handoff["phase"]=="switching"{"waiting_idle"}else{"idle"},
        "provider":"sparkle","runtimePhase":handoff["phase"],"automatic":true})
}
pub fn verified_tool(bin:&Path,name:&str)->Result<PathBuf>{
    ensure!(name=="cloudflared","macos_tool_invalid");
    use sha2::{Digest,Sha256};
    let m:Value=storage::read(&bin.join(crate::platform::MANIFEST))?;
    let e=m["files"].as_array().and_then(|v|v.iter().find(|e|e["path"]==name)).context("macos_tool_missing")?;
    let path=bin.join(name);let mut file=storage::open_physical(&path)?;
    ensure!(file.metadata()?.len()==e["bytes"].as_u64().unwrap_or(0),"macos_tool_changed");
    let mut digest=Sha256::new();std::io::copy(&mut file,&mut digest)?;
    ensure!(e["sha256"]==format!("{:x}",digest.finalize()),"macos_tool_changed");Ok(path)
}
