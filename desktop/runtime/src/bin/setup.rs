#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
use anyhow::{ensure, Context, Result};
use pocket_desktop_runtime::{launcher, local_update, process, setup_failure::{self, Stage}, storage, updates};
use serde_json::Value;
use std::{cell::Cell, path::Path, process::Command};

fn main() {
    #[cfg(windows)]
    if std::env::args_os().nth(1).is_some_and(|arg| arg == "--finish-setup-stage") {
        // The worker lives outside Velopack's manager directory. Setup closes
        // every process under that directory again after the install hook.
        let source=std::env::args_os().nth(2).map(std::path::PathBuf::from);
        let result = storage::local_app_data().and_then(|dir| {
            let root=dir.join("CodexPocket");
            finish_deferred_stage(&root,source.as_deref())?;
            pocket_desktop_runtime::update_task::setup(&std::env::current_exe()?,&root,env!("CARGO_PKG_VERSION"),source.as_deref(),true)
        });
        if let Err(error)=&result {eprintln!("Pocket deferred installation: {error:#}");record_failure(error);}
        std::process::exit(if result.is_ok() { 0 } else { 1 });
    }
    let explicitly_install = std::env::args_os().nth(1).is_some_and(|arg| arg == "--install-payload");
    let first_run = Cell::new(false);
    let app = velopack::VelopackApp::build().set_auto_apply_on_startup(false);
    #[cfg(windows)]
    let app = app.on_after_install_fast_callback(|_| stage_hook())
        .on_after_update_fast_callback(|_| stage_hook());
    app.on_first_run(|_| first_run.set(true))
        .run();
    // A failure is said with its reason and can be tried again from the same dialog: running the installer a
    // second time is what the dialog used to ask for, and a retry here is that without the download folder.
    while let Err(error) = run(explicitly_install || first_run.get()) {
        eprintln!("Pocket manager: {error:#}");
        if !show_failure(&error) { std::process::exit(1); }
    }
}

/// Writes the failure to `setup.log` beside the exported diagnostics. Returns the file when it could be written.
fn record_failure(error: &anyhow::Error) -> Option<std::path::PathBuf> {
    let directory = storage::diagnostics_root().ok()?;
    setup_failure::record(&directory, env!("CARGO_PKG_VERSION"), storage::now(), &setup_failure::classify(error), error).ok()
}

#[cfg(windows)]
fn stage_hook() {
    if let Err(error) = stage_existing_from_setup() {
        eprintln!("Pocket setup staging failed: {error:#}");
        record_failure(&error);
        std::process::exit(1);
    }
}

/// Says what did not finish and why, and asks whether to try again. True means try again. Declining opens the
/// folder that holds the record, so the reason can be read or sent.
fn show_failure(error: &anyhow::Error) -> bool {
    let failure = setup_failure::classify(error);
    let log = record_failure(error);
    let text = setup_failure::dialog_text(&failure, log.is_some());
    #[cfg(windows)] {
        use windows_sys::Win32::UI::WindowsAndMessaging::{MessageBoxW, IDRETRY, MB_ICONERROR, MB_RETRYCANCEL, MB_SETFOREGROUND};
        let wide = |s: &str| s.encode_utf16().chain(Some(0)).collect::<Vec<_>>();
        let answer = unsafe { MessageBoxW(std::ptr::null_mut(), wide(&text).as_ptr(), wide("Codex Pocket · 操作未完成").as_ptr(), MB_RETRYCANCEL | MB_ICONERROR | MB_SETFOREGROUND) };
        if answer == IDRETRY { return true; }
        if let Some(log) = log {
            let mut select = std::ffi::OsString::from("/select,");
            select.push(&log);
            let _ = Command::new("explorer.exe").arg(select).spawn();
        }
    }
    #[cfg(not(windows))] { let _ = (text, log); }
    false
}

fn existing_entry(
    install: bool,
    open: impl FnOnce() -> Result<()>,
    stage: impl FnOnce() -> Result<bool>,
) -> Result<bool> {
    let staged = if install { stage() } else { Ok(false) };
    let opened = open();
    let staged = staged?;
    opened?;
    Ok(staged)
}

/// An update that was left to be finished is finished first, then the window opens. When finishing fails the
/// window still opens: it is where the state of the update can be read, and a failure that kept it shut would
/// come back on every later opening from the Start menu.
fn deferred_entry(finish: impl FnOnce() -> Result<()>, open: impl FnOnce() -> Result<()>) -> Result<()> {
    let finished = finish();
    let opened = open();
    finished?;
    opened
}

fn resume_explicit_update(status: Option<&updates::UpdateStatus>, dispatch: impl FnOnce() -> Result<()>) {
    if status.is_some_and(local_update::resumable_update) {
        let _ = dispatch();
    }
}

fn open_current(root: &Path) -> Result<()> {
    let (_, state) = launcher::resolve_release(root).context(Stage::Installation)?;
    // Fast Velopack hooks can run in a job that forbids independent child
    // processes. Retry the same transaction from this ordinary app launch.
    let status = updates::read_status(&state).ok();
    resume_explicit_update(status.as_ref(), || local_update::resume_from_manager(root, &state));
    pocket_desktop_runtime::ui_update::open(root, &state, false).context(Stage::OpenWindow)
}

fn install_candidate(root: &Path, installed: bool) -> Result<bool> {
    let exe = std::env::current_exe()?;
    let manager = exe.parent().context("Missing manager directory")?;
    install_from_manager(root,installed,manager)
}
fn install_from_manager(root:&Path,installed:bool,manager:&Path)->Result<bool> {
    let source = manager.join("payload");
    let offer = manager.join("pocket-install-offer.json");
    let key = (|| -> Result<String> {
        storage::unredirected(&source)?;
        let trust: Value = storage::read(&source.join("windows-update-trust.json"))?;
        let manifest:Value=storage::read(&source.join("windows-manifest.json"))?;
        ensure!(manifest["version"]==env!("CARGO_PKG_VERSION"),"Setup payload changed before activation");
        Ok(trust["publicKey"].as_str().context("Setup has no pinned update key")?.to_owned())
    })().context(Stage::Payload)?;
    let key = key.as_str();
    if installed {
        let (bin, state) = launcher::resolve_release(root).context(Stage::Installation)?;
        let version = |dir: &Path| -> Result<semver::Version> {
            let manifest: Value = storage::read(&dir.join("windows-manifest.json"))?;
            Ok(semver::Version::parse(manifest["version"].as_str().context("Missing release version")?)?)
        };
        let candidate = version(&source).context(Stage::Payload)?;
        let installed = version(&bin).context(Stage::Installation)?;
        if candidate < installed { return Ok(false); }
        if candidate == installed {
            // The coordinator can finish switching while the error dialog is still open.
            // Retry only the unfinished login step, from the verified installed generation.
            migrate_for_update(&state, &bin, true, || migrate_logon(root, &bin)).context(Stage::LoginEntry)?;
            return Ok(false);
        }
        updates::stage_local(root, &state, &source, &offer, Some(key)).context(Stage::StageUpdate)?;
        let staged = root.join("bin").join(pocket_desktop_runtime::installation::generation(&source).context(Stage::StageUpdate)?);
        let migration=migrate_for_update(&state, &staged, false, || migrate_logon(root, &staged));
        local_update::dispatch(root, &state).context(Stage::DispatchUpdate)?;
        migration.context(Stage::LoginEntry)?;
        return Ok(true);
    }
    let script = (|| -> Result<std::path::PathBuf> {
        updates::verify_local_candidate(&source, &std::fs::read(&offer)?, key, "0.0.0", storage::now())?;
        launcher::verified_exe(&source, "windows-install.ps1")
    })().context(Stage::Payload)?;
    let mut command = Command::new(storage::powershell());
    command.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
        .arg(script).arg("-SourceDirectory").arg(&source).args(["-Initialize", "-Apply"]);
    process::hidden(&mut command);
    command.env_remove("PSModulePath");
    // The script has no window and its output is not captured (what it starts would inherit a pipe and hold it
    // open for good). It is asked instead to leave what stopped it in a file of its own.
    let left = storage::diagnostics_root().ok().and_then(|directory| {
        std::fs::create_dir_all(&directory).ok()?;
        let file = directory.join("setup-script-failure.txt");
        let _ = std::fs::remove_file(&file);
        Some(file)
    });
    if let Some(file) = &left { command.env("POCKET_SETUP_FAILURE", file); }
    let status = command.status().map_err(|error| anyhow::Error::new(setup_failure::script_not_started(&error)).context(Stage::InitialActivation))?;
    let code = status.code();
    // The verified installer returns 2 only AFTER helper identity and routes
    // pass, when optional Windows integration still needs attention.
    if !matches!(code, Some(0 | 2)) {
        let said = left.as_ref().and_then(|file| std::fs::read(file).ok()).map(|bytes| String::from_utf8_lossy(&bytes[..bytes.len().min(16 * 1024)]).into_owned());
        return Err(anyhow::Error::new(setup_failure::script_failure(code, said.as_deref(), script_host)).context(Stage::InitialActivation));
    }
    if let Some(file) = &left { let _ = std::fs::remove_file(file); }
    // Fresh installs already have this version of the stable launcher.
    Ok(false)
}

/// Asks this computer's Windows PowerShell what it allows. Only after the installer script failed without having
/// run at all, to tell a blocked PowerShell from a policy that forbids scripts.
fn script_host() -> setup_failure::ScriptHost {
    let mut probe = Command::new(storage::powershell());
    probe.args(["-NoProfile", "-NonInteractive", "-Command", setup_failure::HOST_PROBE]);
    process::run_bounded(probe, 20).map(|output| setup_failure::ScriptHost::parse(&output)).unwrap_or_default()
}

// Login registration is independent of the update coordinator. Keep its failure across both
// a dialog retry and a deferred worker exit, without touching a normal same-version reinstall.
fn migrate_for_update(state: &Path, bin: &Path, retry_only: bool, migrate: impl FnOnce() -> Result<()>) -> Result<()> {
    let generation = bin.file_name().and_then(|name| name.to_str()).context("Missing update generation")?;
    let pending = storage::control(state).join(format!("setup-login-{generation}.json"));
    let retry = pending.try_exists()?;
    if retry_only && !retry { return Ok(()); }
    match migrate() {
        Ok(()) => {
            if retry { std::fs::remove_file(pending)?; }
            Ok(())
        }
        Err(error) => {
            if !retry { storage::atomic(&pending, &serde_json::json!({"generation": generation}))?; }
            Err(error)
        }
    }
}

fn migrate_logon(root: &Path, source: &Path) -> Result<()> {
    launcher::verified_exe(source,"windows-common.ps1")?;
    let script=launcher::verified_exe(source,"windows-startup.ps1")?;
    let mut c=Command::new(storage::powershell());
    c.args(["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File"]).arg(script)
        .args(["-Action","MigrateManager","-InstallRoot"]).arg(root);
    // Windows PowerShell can take longer than a quarter of a minute to start on a busy computer or under a
    // security scan. A slow start is tried once more before it counts as a failure.
    let attempt=|c:Command|process::run_bounded(c,45);
    let retry=|| {
        let mut again=Command::new(storage::powershell());
        again.args(["-NoProfile","-NonInteractive","-ExecutionPolicy","Bypass","-File"]).arg(launcher::verified_exe(source,"windows-startup.ps1")?)
            .args(["-Action","MigrateManager","-InstallRoot"]).arg(root);
        attempt(again)
    };
    match attempt(c) {
        Ok(_)=>Ok(()),
        Err(error) if error.downcast_ref::<process::CommandFailure>().is_some_and(|failure|failure.code=="control_timeout")=>retry().map(|_|()),
        Err(error)=>Err(error),
    }.context("Cannot migrate Pocket login entry")
}

// A Velopack fast hook has a 30 second deadline. A previous installer may be
// finishing a fence. Retain the exact new manager's request across hook exit.
#[cfg(windows)]
fn deferred_stage_path(root: &Path) -> std::path::PathBuf {
    root.join("control").join(format!("setup-stage-{}.json",env!("CARGO_PKG_VERSION")))
}
#[cfg(windows)]
fn finish_deferred_stage(root: &Path, manager:Option<&Path>) -> Result<()> {
    let path=deferred_stage_path(root);
    storage::unredirected(&path)?;
    if !path.try_exists()? {return Ok(())}
    // Both the hook's child and the normal manager launch may arrive here.
    let lock=storage::Lock::acquire(&path.with_extension("lock"));
    let _guard=match lock {
        Ok(guard)=>guard,
        Err(e) if local_update::lock_contended(&e)=>return Ok(()),
        Err(e)=>return Err(e),
    };
    if !path.try_exists()? {return Ok(())}
    let staged=if let Some(manager)=manager {install_from_manager(root,true,manager)?} else {install_candidate(root,true)?};
    if staged {
        let (_,state)=launcher::resolve_release(root)?;
        local_update::resume_from_manager(root,&state)?;
    } else {
        // Reinstalling the current version must also recover a stopped Pocket
        // background. The normal launcher owns single-instance startup.
        open_current(root)?;
    }
    std::fs::remove_file(path)?;
    Ok(())
}
#[cfg(windows)]
fn stage_existing_from_setup() -> Result<()> {
    let root = storage::local_app_data()?.join("CodexPocket");
    if root.join("desktop-install.json").try_exists()? {
        // Every overwrite installation uses the package-free worker. Payload
        // copying and verification cannot fit a fast hook's deadline on all PCs.
            storage::private_dir(&root.join("control"))?;
            storage::atomic(&deferred_stage_path(&root),&serde_json::json!({"version":env!("CARGO_PKG_VERSION")}))?;
            let current=std::env::current_exe()?;
            let manager=current.parent().context("Missing setup directory")?;
            let worker=root.join("control").join(format!("setup-worker-{}.exe",env!("CARGO_PKG_VERSION")));
            storage::unredirected(&worker)?;
            // Copy atomically before dispatch; never run from Velopack's
            // mutable directory or overwrite a worker that may already be alive.
            if !worker.try_exists()? {
                let mut staged=tempfile::NamedTempFile::new_in(worker.parent().unwrap())?;
                std::io::copy(&mut storage::open_physical(&current)?,&mut staged)?;
                staged.as_file().sync_all()?;
                staged.persist_noclobber(&worker)?;
            }
            ensure!(std::fs::read(&worker)?==std::fs::read(&current)?,"Deferred setup worker differs from installer");
            return pocket_desktop_runtime::update_task::setup(&worker,&root,env!("CARGO_PKG_VERSION"),Some(manager),false)
    }
    Ok(())
}

fn run(install: bool) -> Result<()> {
    let root = storage::local_app_data()?.join("CodexPocket");
    if root.join("desktop-install.json").try_exists()? {
        #[cfg(windows)]
        if deferred_stage_path(&root).try_exists()? {
            return deferred_entry(|| finish_deferred_stage(&root,None), || open_current(&root));
        }
        existing_entry(install, || open_current(&root), || install_candidate(&root, true))?;
    } else {
        // A first launch after silent installation also needs to initialize
        // the product. Never do this if an installation record already exists.
        install_candidate(&root, false)?;
        open_current(&root)?;
    }
    Ok(())
}
#[cfg(test)]
mod entry_tests {
    use super::*;

    #[test]
    fn opening_manager_can_resume_explicit_recovery_after_coordinator_exit() {
        let mut status = updates::UpdateStatus { explicit_install: true, ..Default::default() };
        let mut dispatches = 0;
        for phase in ["staged", "waiting_idle", "switching", "cold_starting", "rolled_back", "succeeded"] {
            status.phase = phase.into();
            resume_explicit_update(Some(&status), || { dispatches += 1; Ok(()) });
        }
        assert_eq!(dispatches, 4);
        status.explicit_install = false;
        status.phase = "cold_starting".into();
        resume_explicit_update(Some(&status), || panic!("automatic update is not owned by setup"));
    }

    #[test]
    fn an_existing_installation_opens_without_touching_the_candidate() {
        let root = tempfile::tempdir().unwrap();
        let root = root.path();
        let bin = root.join("bin");
        let state = root.join("agent");
        let mut actions = Vec::new();
        let outcome = existing_entry(false, || { actions.push("open-current"); Ok(()) }, || {
            panic!("opening Pocket must not read or stage the installer payload")
        }).unwrap();
        assert_eq!(actions, ["open-current"]);
        assert!(!outcome);
        assert!(!bin.exists());
        assert!(!state.exists());
    }

    #[test]
    fn an_update_left_to_be_finished_that_fails_still_opens_the_window_and_says_why() {
        let opened = Cell::new(false);
        let error = deferred_entry(|| Err(anyhow::anyhow!("stage failed").context(Stage::StageUpdate)), || { opened.set(true); Ok(()) }).unwrap_err();
        assert!(opened.get(), "the window is where the update's state is read");
        assert_eq!(setup_failure::classify(&error).stage, Some(Stage::StageUpdate));
        // Finished, the window opens after it; a window that cannot open is the failure then.
        let order = std::cell::RefCell::new(Vec::new());
        deferred_entry(|| { order.borrow_mut().push("finish"); Ok(()) }, || { order.borrow_mut().push("open"); Ok(()) }).unwrap();
        assert_eq!(*order.borrow(), ["finish", "open"]);
        let shut = deferred_entry(|| Ok(()), || Err(anyhow::anyhow!("no window").context(Stage::OpenWindow))).unwrap_err();
        assert_eq!(setup_failure::classify(&shut).stage, Some(Stage::OpenWindow));
    }

    #[test]
    fn a_failure_is_said_with_its_step_and_the_first_line_of_its_cause() {
        let error = anyhow::Error::new(setup_failure::script_failure(Some(1), Some("failed
preflight_or_state / Invoke-PocketWindowsInstall / 0x80131501: Identity ACL requires current-user owner.
C:/log.json"), || panic!("the script ran")))
            .context(Stage::InitialActivation);
        let text = setup_failure::dialog_text(&setup_failure::classify(&error), true);
        assert!(text.contains("原因代码：script_error · initial_activation · 退出码 1"), "{text}");
        assert!(text.contains("详细信息：preflight_or_state / Invoke-PocketWindowsInstall / 0x80131501: Identity ACL requires current-user owner."), "{text}");
    }

    #[test]
    #[cfg(windows)]
    fn same_version_manager_reaches_the_pending_login_step_without_restaging() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path();
        let source = root.join("payload");
        let state = root.join("agent");
        storage::private_dir(&storage::control(&state)).unwrap();
        std::fs::create_dir(&source).unwrap();
        let manifest = serde_json::json!({"version": env!("CARGO_PKG_VERSION"), "files": []});
        storage::atomic(&source.join("windows-manifest.json"), &manifest).unwrap();
        storage::atomic(&source.join("windows-update-trust.json"), &serde_json::json!({"publicKey":"fixture"})).unwrap();
        let generation = pocket_desktop_runtime::installation::generation(&source).unwrap();
        let bin = root.join("bin").join(&generation);
        std::fs::create_dir_all(&bin).unwrap();
        storage::atomic(&bin.join("windows-manifest.json"), &manifest).unwrap();
        storage::atomic(&root.join("desktop-install.json"), &serde_json::json!({
            "version":3, "installRoot":root, "bridge":root.join("pocket-launcher.exe"),
            "generation":generation, "releaseHash":generation, "stateDirectory":state,
        })).unwrap();
        assert!(!install_from_manager(root, true, root).unwrap());
        migrate_for_update(&state, &bin, false, || anyhow::bail!("login failed")).unwrap_err();
        // Deliberately no startup script: verification must fail before any PowerShell launch.
        let failure = install_from_manager(root, true, root).unwrap_err();
        assert_eq!(setup_failure::classify(&failure).stage, Some(Stage::LoginEntry));
        assert_eq!(failure.root_cause().to_string(), "Executable absent from inventory");
    }

    #[test]
    fn login_retry_after_the_switch_is_scoped_to_the_failed_generation() {
        let root = tempfile::tempdir().unwrap();
        let state = root.path();
        storage::private_dir(&storage::control(state)).unwrap();
        let bin = state.join("bin").join("a".repeat(64));
        let other = state.join("bin").join("b".repeat(64));
        let calls = Cell::new(0);
        let fail = || { calls.set(calls.get() + 1); anyhow::bail!("login registration failed") };
        migrate_for_update(state, &bin, true, || panic!("ordinary reinstall")).unwrap();
        assert!(migrate_for_update(state, &bin, false, fail).is_err());
        migrate_for_update(state, &other, true, || panic!("unrelated generation")).unwrap();
        assert!(migrate_for_update(state, &bin, true, fail).is_err());
        migrate_for_update(state, &bin, true, || { calls.set(calls.get() + 1); Ok(()) }).unwrap();
        migrate_for_update(state, &bin, true, || panic!("already migrated")).unwrap();
        assert_eq!(calls.get(), 3);
    }

    #[test]
    fn installer_selects_new_generation_before_opening_window() {
        let staged = Cell::new(false);
        existing_entry(true, || { assert!(staged.get(), "opened old window"); Ok(()) },
            || { staged.set(true); Ok(true) }).unwrap();
    }

    #[test]
    fn an_explicit_installer_attempt_does_not_own_the_product_window() {
        let opened = std::cell::Cell::new(false);
        let result = existing_entry(true, || { opened.set(true); Ok(()) }, || {
            anyhow::bail!("candidate staging failed")
        });
        assert!(opened.get());
        assert_eq!(result.unwrap_err().to_string(), "candidate staging failed");
    }
}
