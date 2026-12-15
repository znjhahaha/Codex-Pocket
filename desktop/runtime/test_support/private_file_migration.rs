use super::*;
use crate::supervisor::maintenance::ProcessIdentity;
use serde_json::Value;
use std::{
    fs,
    os::windows::{
        ffi::OsStrExt,
        io::{AsRawHandle, FromRawHandle},
    },
    ptr::null_mut,
};
use windows_sys::Win32::{Foundation::*, System::Threading::*};

struct Descriptor(PSECURITY_DESCRIPTOR);
impl Drop for Descriptor {
    fn drop(&mut self) {
        unsafe {
            LocalFree(self.0);
        }
    }
}
impl Descriptor {
    fn parse(sddl: &str) -> Self {
        let text: Vec<u16> = sddl.encode_utf16().chain(Some(0)).collect();
        let mut d = null_mut();
        assert_ne!(
            unsafe {
                ConvertStringSecurityDescriptorToSecurityDescriptorW(
                    text.as_ptr(),
                    SDDL_REVISION_1,
                    &mut d,
                    null_mut(),
                )
            },
            0
        );
        Self(d)
    }
    fn read(path: &Path) -> Self {
        let file = fs::OpenOptions::new().read(true).custom_flags(FILE_FLAG_BACKUP_SEMANTICS).open(path).unwrap();
        let mut d = null_mut();
        assert_eq!(
            unsafe {
                GetSecurityInfo(
                    file.as_raw_handle(),
                    SE_FILE_OBJECT,
                    OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    null_mut(),
                    &mut d,
                )
            },
            0
        );
        Self(d)
    }
    fn owner(&self) -> PSID {
        let mut owner = null_mut();
        let mut defaulted = 0;
        assert_ne!(
            unsafe { GetSecurityDescriptorOwner(self.0, &mut owner, &mut defaulted) },
            0
        );
        owner
    }
    fn dacl_bytes(&self) -> Vec<u8> {
        let acl = self.dacl();
        if acl.is_null() {
            return Vec::new();
        }
        unsafe { std::slice::from_raw_parts(acl.cast(), (*acl).AclSize as usize).to_vec() }
    }
    fn dacl(&self) -> *mut ACL {
        let mut acl = null_mut();
        let (mut present, mut defaulted) = (0, 0);
        assert_ne!(
            unsafe { GetSecurityDescriptorDacl(self.0, &mut present, &mut acl, &mut defaulted) },
            0
        );
        acl
    }
}

#[test]
fn private_file_migration_requires_current_user_grant_and_refuses_foreign_or_empty_acl() {
    let user = Descriptor::parse(&format!("O:{}", sid()));
    for acl in [
        "D:P(A;;FA;;;SY)",
        "D:P(A;IO;FA;;;{user})(A;;FA;;;SY)",
        "D:P",
        "D:NO_ACCESS_CONTROL",
        "D:P(A;;FA;;;{user})(A;;FR;;;BA)",
        "D:P(A;;FA;;;{user})(A;;FR;;;WD)",
    ] {
        let d = Descriptor::parse(&acl.replace("{user}", &sid()));
        assert!(
            unsafe { check_permissions(d.dacl(), user.owner(), true) }.is_err(),
            "{acl}"
        );
    }
}

#[test]
fn private_file_migration_rejects_reparse_ancestor_and_leaves_target_untouched() {
    let dir = temp();
    let target = dir.path().join("target");
    fs::create_dir(&target).unwrap();
    let path = target.join("control.json");
    create_file(&path, "O:{user}D:P(A;;FA;;;{user})");
    let link = dir.path().join("junction");
    let mut command = std::process::Command::new(storage::powershell());
    command.args(["-NoProfile","-NonInteractive","-Command","New-Item -ItemType Junction -Path $env:POCKET_OWNER_LINK -Target $env:POCKET_OWNER_TARGET -ErrorAction Stop | Out-Null"])
        .env("POCKET_OWNER_LINK",&link).env("POCKET_OWNER_TARGET",&target);
    crate::process::run_bounded(command, 5).unwrap();
    let before = Descriptor::read(&path);
    assert!(repair(&link.join("control.json"), true)
        .unwrap_err()
        .is::<storage::RedirectedPath>());
    let after = Descriptor::read(&path);
    assert_ne!(unsafe { EqualSid(before.owner(), after.owner()) }, 0);
    assert_eq!(before.dacl_bytes(), after.dacl_bytes());
    assert_eq!(fs::read(path).unwrap(), b"preserve private bytes");
    fs::remove_dir(link).unwrap();
}

struct InstallFixture {
    _dir: tempfile::TempDir,
    root: PathBuf,
    state: PathBuf,
    bin: PathBuf,
    status: updates::UpdateStatus,
}
fn signed_install_with_processes(real: bool) -> InstallFixture {
    use base64::{engine::general_purpose::STANDARD, Engine};
    use ring::signature::{Ed25519KeyPair, KeyPair};
    use sha2::{Digest, Sha256};
    let digest = |bytes: &[u8]| format!("{:x}", Sha256::digest(bytes));
    let dir = temp();
    let root = dir.path().join("install");
    let state = root.join("state");
    storage::private_dir(&state).unwrap();
    let signing = Ed25519KeyPair::from_seed_unchecked(&[73; 32]).unwrap();
    let policy = json!({"schema":1,"feed":"https://fixture.invalid/feed.json","publicKey":STANDARD.encode(signing.public_key().as_ref()),"allowedHosts":["fixture.invalid"]});
    let mut bins = Vec::new();
    let mut signed = Value::Null;
    let image = real.then(|| fs::read(std::env::current_exe().unwrap()).unwrap());
    for version in ["1.0.0", "1.0.1"] {
        let mut files = Vec::new();
        let mut contents = Vec::new();
        for name in [
            "pocket-desktop.exe",
            "pocket-agent.exe",
            "pocket-supervisor.exe",
            "pocket-bridge.exe",
            "pocket-upgrade.exe",
            "windows-update-trust.json",
        ] {
            let bytes = if name == "windows-update-trust.json" {
                serde_json::to_vec(&policy).unwrap()
            } else if version == "1.0.0"
                && matches!(name, "pocket-agent.exe" | "pocket-supervisor.exe")
                && real
            {
                image.as_ref().unwrap().clone()
            } else {
                b"signed fixture".to_vec()
            };
            files.push(json!({"path":name,"bytes":bytes.len(),"sha256":digest(&bytes)}));
            contents.push((name, bytes));
        }
        let manifest = serde_json::to_vec(&json!({"version":version,"files":files})).unwrap();
        let generation = digest(&manifest);
        let bin = root.join("bin").join(&generation);
        storage::private_dir(&bin).unwrap();
        for (name, bytes) in contents {
            fs::write(bin.join(name), bytes).unwrap();
        }
        fs::write(bin.join("windows-manifest.json"), &manifest).unwrap();
        let now = storage::now();
        let payload=serde_json::to_vec(&json!({"schema":1,"version":version,"publishedAt":now-1,"expiresAt":now+3600,"windowsManifest":STANDARD.encode(&manifest),
            "files":files.iter().map(|f|json!({"path":f["path"],"url":format!("https://fixture.invalid/{}",f["path"].as_str().unwrap())})).collect::<Vec<_>>()})).unwrap();
        signed = json!({"payload":STANDARD.encode(&payload),"signature":STANDARD.encode(signing.sign(&payload).as_ref())});
        bins.push((bin, generation));
    }
    let (bin, from) = bins.remove(0);
    let (_, to) = bins.remove(0);
    fs::write(root.join("desktop-install.json"),serde_json::to_vec(&json!({"version":3,"installRoot":root,"bridge":root.join("pocket-launcher.exe"),"stateDirectory":state,"generation":from,"releaseHash":from})).unwrap()).unwrap();
    storage::private_dir(&updates::directory(&state)).unwrap();
    fs::write(
        updates::directory(&state).join("offer.json"),
        serde_json::to_vec(&signed).unwrap(),
    )
    .unwrap();
    let status = updates::UpdateStatus {
        explicit_install: true,
        phase: "waiting_cold_start".into(),
        generation: Some(to),
        version: Some("1.0.1".into()),
        ..Default::default()
    };
    InstallFixture {
        _dir: dir,
        root,
        state,
        bin,
        status,
    }
}
fn signed_install() -> InstallFixture {
    signed_install_with_processes(false)
}

fn legacy_bootstrap_install() -> (InstallFixture, PathBuf, Value) {
    use sha2::{Digest, Sha256};
    let mut f = signed_install();
    let source = f.root.join("bin").join(f.status.generation.as_ref().unwrap());
    let policy: Value = storage::read(&source.join("windows-update-trust.json")).unwrap();
    let mut manifest: Value = storage::read(&f.bin.join("windows-manifest.json")).unwrap();
    manifest["files"].as_array_mut().unwrap().retain(|e| e["path"] != "windows-update-trust.json");
    let bytes = serde_json::to_vec(&manifest).unwrap();
    let generation = format!("{:x}", Sha256::digest(&bytes));
    let bin = f.root.join("bin").join(&generation);
    storage::private_dir(&bin).unwrap();
    for entry in manifest["files"].as_array().unwrap() {
        let name = entry["path"].as_str().unwrap();
        fs::copy(f.bin.join(name), bin.join(name)).unwrap();
    }
    fs::write(bin.join("windows-manifest.json"), bytes).unwrap();
    f.bin = bin;
    let mut record: Value = storage::read(&f.root.join("desktop-install.json")).unwrap();
    record["generation"] = json!(generation);
    record["releaseHash"] = record["generation"].clone();
    storage::atomic(&f.root.join("desktop-install.json"), &record).unwrap();
    let bootstrap = updates::directory(&f.state).join("bootstrap-trust.json");
    fs::write(&bootstrap, serde_json::to_vec(&json!({"schema":1,"policy":policy,
        "authorizedPublicKey":policy["publicKey"],"signedOfferSha256":"b".repeat(64)})).unwrap()).unwrap();
    assert_default_owner(&bootstrap);
    (f, bootstrap, policy)
}

#[test]
fn private_file_bootstrap_explicit_package_signature_precedes_legacy_trust_read() {
    let (f, bootstrap, policy) = legacy_bootstrap_install();
    fs::write(&bootstrap, b"not a trust record").unwrap();
    let offer_path = updates::directory(&f.state).join("offer.json");
    let mut offer: Value = storage::read(&offer_path).unwrap();
    offer["signature"] = json!(base64::Engine::encode(&base64::engine::general_purpose::STANDARD, [0;64]));
    storage::atomic(&offer_path, &offer).unwrap();
    let source = f.root.join("bin").join(f.status.generation.as_ref().unwrap());
    let error = updates::stage_local(&f.root,&f.state,&source,&offer_path,policy["publicKey"].as_str()).unwrap_err();
    assert!(error.to_string().contains("signature rejected"), "candidate must fail before inspecting old trust: {error:#}");
    assert_eq!(fs::read(&bootstrap).unwrap(), b"not a trust record");
    assert_default_owner(&bootstrap);
}

#[test]
fn private_file_bootstrap_explicit_stage_preserves_existing_authorization() {
    let (f, bootstrap, policy) = legacy_bootstrap_install();
    let before = fs::read(&bootstrap).unwrap();
    let acl = Descriptor::read(&bootstrap).dacl_bytes();
    if assert_default_owner(&bootstrap) {
        assert!(updates::trust(&f.bin,&f.state).is_err());
    }
    let source = f.root.join("bin").join(f.status.generation.as_ref().unwrap());
    updates::stage_local(&f.root,&f.state,&source,&updates::directory(&f.state).join("offer.json"),policy["publicKey"].as_str()).unwrap();
    assert_eq!(updates::trust(&f.bin,&f.state).unwrap().public_key, policy["publicKey"].as_str().unwrap());
    assert_eq!(fs::read(&bootstrap).unwrap(), before);
    assert_eq!(Descriptor::read(&bootstrap).dacl_bytes(), acl);
    let saved = updates::read_status(&f.state).unwrap();
    prepare_explicit(&f.root,&f.state,&saved.operation_id).unwrap();
}

#[test]
fn private_file_bootstrap_rejects_hardlink_and_key_rotation_before_mutation() {
    for hardlink in [false,true] {
        let (f, bootstrap, policy) = legacy_bootstrap_install();
        if hardlink {
            fs::hard_link(&bootstrap, f.state.join("bootstrap-alias")).unwrap();
        } else {
            let mut record: Value = storage::read(&bootstrap).unwrap();
            let key = base64::Engine::encode(&base64::engine::general_purpose::STANDARD, [19;32]);
            record["policy"]["publicKey"] = json!(key);
            record["authorizedPublicKey"] = json!(key);
            fs::write(&bootstrap,serde_json::to_vec(&record).unwrap()).unwrap();
        }
        let before = fs::read(&bootstrap).unwrap();
        let descriptor = Descriptor::read(&bootstrap);
        let source = f.root.join("bin").join(f.status.generation.as_ref().unwrap());
        assert!(updates::stage_local(&f.root,&f.state,&source,&updates::directory(&f.state).join("offer.json"),policy["publicKey"].as_str()).is_err(), "unsafe old trust admitted: hardlink={hardlink}");
        assert_eq!(fs::read(&bootstrap).unwrap(), before);
        assert_eq!(Descriptor::read(&bootstrap).dacl_bytes(), descriptor.dacl_bytes());
        assert_ne!(unsafe{EqualSid(Descriptor::read(&bootstrap).owner(),descriptor.owner())},0);
    }
}

#[test]
fn private_file_bootstrap_resumed_explicit_migration_validates_before_repair() {
    for hardlink in [false,true] {
        let (mut f, bootstrap, _) = legacy_bootstrap_install();
        if hardlink {fs::hard_link(&bootstrap,f.state.join("bootstrap-alias")).unwrap();}
        updates::save(&f.state,&mut f.status,"waiting_cold_start").unwrap();
        let before = fs::read(&bootstrap).unwrap();
        let result = prepare_explicit(&f.root,&f.state,&f.status.operation_id);
        assert_eq!(result.is_ok(), !hardlink, "resumed bootstrap: {result:?}");
        assert_eq!(fs::read(&bootstrap).unwrap(),before);
        if !hardlink {updates::trust(&f.bin,&f.state).unwrap();}
    }
}

#[test]
fn private_file_bootstrap_staging_publishes_a_user_owned_payload_with_default_token() {
    let (f, bootstrap, policy) = legacy_bootstrap_install();
    assert_default_owner(&bootstrap);
    let source = f.root.join("bin").join(f.status.generation.as_ref().unwrap());
    let offer = updates::verify_local_candidate(&source,
        &fs::read(updates::directory(&f.state).join("offer.json")).unwrap(),
        policy["publicKey"].as_str().unwrap(),"1.0.0",storage::now()).unwrap();
    let target_root = f.root.join("another-install");
    let staged = updates::stage_with(&target_root,&offer,|entry,path| {
        fs::copy(source.join(&entry.path),path)?;
        Ok(())
    }).unwrap();
    let current = Descriptor::parse(&format!("O:{}",sid()));
    assert_ne!(unsafe{EqualSid(Descriptor::read(&staged).owner(),current.owner())},0);
    storage::private_dir(&staged).unwrap();
    upgrade::local::verify_generation_inventory(&staged).unwrap();
    assert_default_owner(&bootstrap);
}

#[test]
fn private_file_bootstrap_resumed_bad_signature_cannot_repair_legacy_owner() {
    let (mut f, bootstrap, _) = legacy_bootstrap_install();
    let offer_path = updates::directory(&f.state).join("offer.json");
    let mut offer: Value = storage::read(&offer_path).unwrap();
    offer["signature"] = json!(base64::Engine::encode(&base64::engine::general_purpose::STANDARD,[0;64]));
    storage::atomic(&offer_path,&offer).unwrap();
    updates::save(&f.state,&mut f.status,"waiting_cold_start").unwrap();
    let before = Descriptor::read(&bootstrap);
    let bytes = fs::read(&bootstrap).unwrap();
    assert!(prepare_explicit(&f.root,&f.state,&f.status.operation_id).is_err());
    assert_ne!(unsafe{EqualSid(Descriptor::read(&bootstrap).owner(),before.owner())},0);
    assert_eq!(Descriptor::read(&bootstrap).dacl_bytes(),before.dacl_bytes());
    assert_eq!(fs::read(&bootstrap).unwrap(),bytes);
    assert_default_owner(&bootstrap);
}

fn synchronous_ack(mode: &str, action: maintenance::Action) {
    let mut f = signed_install();
    let old: Value = storage::read(&f.root.join("desktop-install.json")).unwrap();
    let from = crate::installation::generation(&f.bin).unwrap();
    let target = f.status.generation.clone().unwrap();
    let next = updates::prepare_switch(&mut f.status, old.clone(), &target).unwrap();
    storage::atomic(&f.root.join("desktop-install.json"), &next).unwrap();
    let s = upgrade::UpgradeStatus { schema:1, operation_id:uuid::Uuid::new_v4().to_string(),
        install_root:f.root.clone(), state_directory:f.state.clone(), from_generation:from,
        to_generation:target.clone(), phase:upgrade::Phase::RollingBack, updated_at:storage::now(),
        checkpoint:None, verification:None, failure:None, bridge_restart_required:true };
    // Coordinator::request may commit its journal before the outer update
    // records handoffOperationId. The existing recovery path supports it.
    storage::atomic(&storage::control(&f.state).join("upgrade.json"), &s).unwrap();
    if mode != "missing_pointer" {
        f.status.handoff_operation_id = Some(s.operation_id.clone());
    }
    updates::save(&f.state,&mut f.status,"switching").unwrap();
    let installed = f.root.join("bin").join(target);
    let migration = Migration::for_install(&f.root,&f.state,&installed,&f.status).unwrap().unwrap();
    migration.prepare().unwrap();
    let path = storage::control(&f.state).join("maintenance.json");
    assert!(!path.exists());
    let mut before = Vec::new();
    let mut acl = Vec::new();
    let result = upgrade::local::owner_tests::roundtrip(&migration,s,action,|request| {
        let mut request = request.clone();
        request.action = maintenance::Action::Enter;
        if mode == "wrong_operation" {request.operation_id = uuid::Uuid::new_v4().to_string();}
        let phase = if mode == "wrong_phase" {maintenance::Phase::Recovered} else {match action {
            maintenance::Action::Enter | maintenance::Action::Recover => maintenance::Phase::Owned,
            maintenance::Action::Cancel => maintenance::Phase::Cancelled,
            maintenance::Action::Release => maintenance::Phase::Released,
        }};
        before = serde_json::to_vec(&maintenance::Journal {request,phase})?;
        fs::write(&path,&before)?;
        if assert_default_owner(&path) {assert!(maintenance::read_status(&f.state).is_err());}
        acl = Descriptor::read(&path).dacl_bytes();
        if mode == "hardlink" {fs::hard_link(&path,f.state.join("journal-alias"))?;}
        if mode == "stale_authorization" {
            let mut status = f.status.clone();
            status.operation_id = uuid::Uuid::new_v4().to_string();
            updates::save(&f.state,&mut status,"switching")?;
        }
        if mode == "changed_install" {storage::atomic(&f.root.join("desktop-install.json"),&old)?;}
        Ok(())
    });
    let accepted = matches!(mode, "normal" | "missing_pointer");
    assert_eq!(result.is_ok(),accepted,"synchronous {mode}/{action:?}: {result:?}");
    assert_eq!(fs::read(&path).unwrap(),before);
    assert_eq!(Descriptor::read(&path).dacl_bytes(),acl);
    if accepted {maintenance::open_private(&path).unwrap();}
}

#[test]
fn private_file_ack_republished_inside_enter_recover_cancel_and_release() {
    for action in [maintenance::Action::Enter,maintenance::Action::Recover,maintenance::Action::Cancel,maintenance::Action::Release] {
        synchronous_ack("normal",action);
    }
}

#[test]
fn private_file_ack_scoped_migration_rejects_hardlink() {
    synchronous_ack("hardlink",maintenance::Action::Recover);
}

#[test]
fn private_file_ack_scoped_migration_rejects_replaced_authorization() {
    synchronous_ack("stale_authorization",maintenance::Action::Recover);
    synchronous_ack("changed_install",maintenance::Action::Enter);
}

#[test]
fn private_file_ack_preserves_exact_request_and_phase_checks() {
    synchronous_ack("wrong_operation",maintenance::Action::Recover);
    synchronous_ack("wrong_phase",maintenance::Action::Enter);
}

#[test]
fn private_file_ack_recovers_committed_handoff_before_outer_pointer_save() {
    synchronous_ack("missing_pointer",maintenance::Action::Recover);
}

fn assert_default_owner(path: &Path) -> bool {
    let admin =
        unsafe { IsWellKnownSid(Descriptor::read(path).owner(), WinBuiltinAdministratorsSid) } != 0;
    if std::env::var_os("POCKET_TEST_REQUIRE_ADMIN_OWNER").is_some() {
        assert!(
            admin,
            "CI fixture must retain actual default Administrators owner: {}",
            path.display()
        );
    }
    admin
}

// This single test is the only entry point used by copied fixture executables.
// No test-support helper is called; each child retains its default TokenOwner.
#[test]
fn private_file_migration_process_fixture() {
    use std::io::{Read, Write};
    let Some(role) = std::env::var_os("POCKET_OWNER_FIXTURE_ROLE") else {
        return;
    };
    let root = PathBuf::from(std::env::var_os("POCKET_OWNER_FIXTURE_ROOT").unwrap());
    let state = root.join("state");
    let bin = std::env::current_exe()
        .unwrap()
        .parent()
        .unwrap()
        .to_owned();
    let generation = crate::installation::generation(&bin).unwrap();
    let identity = ProcessIdentity::capture(std::process::id()).unwrap();
    let deadline = std::time::Instant::now() + Duration::from_secs(90);
    if role == "supervisor" {
        let _user = storage::Lock::acquire(&root.join("control/supervisor.lock")).unwrap();
        let _state =
            storage::Lock::acquire(&storage::control(&state).join("supervisor.lock")).unwrap();
        let child: u32 = std::env::var("POCKET_OWNER_FIXTURE_AGENT")
            .unwrap()
            .parse()
            .unwrap();
        while std::time::Instant::now() < deadline {
            storage::atomic(
                &storage::control(&state).join("supervisor.json"),
                &json!({"pid":identity.pid,"childPid":child,"updatedAt":storage::now(),
                "runtime":{"generation":generation,"processCreatedAt":identity.created_at}}),
            )
            .unwrap();
            std::thread::sleep(Duration::from_millis(50));
        }
        return;
    }
    assert_eq!(role, "agent");
    let _agent = storage::Lock::acquire(&state.join("agent.lock")).unwrap();
    let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    listener.set_nonblocking(true).unwrap();
    let run = uuid::Uuid::new_v4().to_string();
    let token = "a".repeat(64);
    let mut disk = json!({"protocol":1,"generation":run,"operations":{}});
    let write_legacy = |name: &str, value: &Value| {
        let path = state.join(name);
        if path.exists() {
            fs::remove_file(&path).unwrap();
        }
        fs::write(&path, serde_json::to_vec(value).unwrap()).unwrap();
        assert_default_owner(&path);
    };
    write_legacy("commands.json", &json!({"version":1,"entries":[]}));
    write_legacy("question-receipts.json", &json!({"records":[]}));
    write_legacy("handoff/state.json", &disk);
    write_legacy(
        "control.json",
        &json!({"protocol":1,"port":listener.local_addr().unwrap().port(),"token":token}),
    );
    let mut closed = false;
    while std::time::Instant::now() < deadline {
        let (mut stream, _) = match listener.accept() {
            Ok(value) => value,
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(Duration::from_millis(10));
                continue;
            }
            Err(e) => panic!("{e}"),
        };
        stream.set_nonblocking(false).unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let mut size = [0; 4];
        stream.read_exact(&mut size).unwrap();
        let length = u32::from_be_bytes(size) as usize;
        assert!(length < 65536);
        let mut bytes = vec![0; length];
        stream.read_exact(&mut bytes).unwrap();
        let request: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(request["token"], token);
        let method = request["method"].as_str().unwrap();
        let result = if method == "status" {
            json!({"protocol":1,"computerId":"owner-fixture","updatedAt":storage::now(),"acceptingWrites":!closed,
                "helperRuntime":{"pid":identity.pid,"generation":generation,"controlProtocol":1,"processIdentity":{"createdAt":identity.created_at}},
                "handoffCapabilities":{"generation":run,"writeFence":true,"preservesIdentity":true,"unconfirmedWrites":0}})
        } else {
            assert!(matches!(
                method,
                "upgrade/quiesce" | "upgrade/status" | "upgrade/cancel"
            ));
            let id = request["params"]["id"].as_str().unwrap();
            assert_eq!(request["params"]["fromGeneration"], run);
            closed = method != "upgrade/cancel";
            let receipt = json!({"protocol":1,"id":id,"generation":run,"phase":if closed {"draining"}else{"cancelled"},
                "safeToExit":false,"nativeTasksPreserved":false,"remoteEnabled":!closed,"acceptingWrites":!closed,
                "unconfirmedWrites":0,"blockers":[],"checkpoint":null,"shutdownRequested":false});
            disk["operations"][id] =
                json!({"receipt":receipt,"priorRemote":true,"releaseInput":null});
            write_legacy("handoff/state.json", &disk);
            // Old atomic writers can republish BA-owned files after the first repair.
            write_legacy("commands.json", &json!({"version":1,"entries":[]}));
            write_legacy("question-receipts.json", &json!({"records":[]}));
            receipt
        };
        let bytes = serde_json::to_vec(&json!({"result":result})).unwrap();
        stream
            .write_all(&(bytes.len() as u32).to_be_bytes())
            .unwrap();
        stream.write_all(&bytes).unwrap();
    }
}

struct Child(std::process::Child);
impl Drop for Child {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}
fn launch_fixture(f: &InstallFixture, role: &str, agent: Option<u32>) -> Child {
    let mut command = std::process::Command::new(f.bin.join(format!("pocket-{role}.exe")));
    command
        .args([
            "--exact",
            "local_update::file_owner::windows::tests::private_file_migration_process_fixture",
            "--nocapture",
        ])
        .env("POCKET_OWNER_FIXTURE_ROLE", role)
        .env("POCKET_OWNER_FIXTURE_ROOT", &f.root)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null());
    if let Some(agent) = agent {
        command.env("POCKET_OWNER_FIXTURE_AGENT", agent.to_string());
    }
    crate::process::hidden(&mut command);
    Child(command.spawn().unwrap())
}
fn wait_file(path: &Path, child: &mut Child) {
    let until = std::time::Instant::now() + Duration::from_secs(15);
    while !path.exists() {
        assert!(
            child.0.try_wait().unwrap().is_none(),
            "fixture exited before ready"
        );
        assert!(
            std::time::Instant::now() < until,
            "fixture did not become ready"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
}

#[test]
fn private_file_migration_explicit_installer_authenticates_fences_and_stops_only_fixture_owners() {
    let mut f = signed_install_with_processes(true);
    for path in [
        f.root.join("control"),
        storage::control(&f.state),
        f.state.join("handoff"),
    ] {
        storage::private_dir(&path).unwrap();
    }
    fs::write(
        f.state.join("config.json"),
        br#"{"computerId":"owner-fixture"}"#,
    )
    .unwrap();
    updates::save(&f.state, &mut f.status, "waiting_cold_start").unwrap();
    let mut agent = launch_fixture(&f, "agent", None);
    wait_file(&f.state.join("control.json"), &mut agent);
    let mut supervisor = launch_fixture(&f, "supervisor", Some(agent.0.id()));
    wait_file(
        &storage::control(&f.state).join("supervisor.json"),
        &mut supervisor,
    );
    if assert_default_owner(&f.state.join("control.json")) {
        assert!(crate::native_update::authenticated_helper(
            &f.root,
            &f.state,
            &crate::installation::generation(&f.bin).unwrap()
        )
        .is_err());
    }
    // The actual installer path must repair before its first authenticated read,
    // again after quiesce republishes legacy files, and after offline cancellation.
    super::super::super::legacy_restart::advance(&f.root, &f.state, &f.status.operation_id)
        .unwrap();
    assert!(agent.0.try_wait().unwrap().is_some());
    assert!(supervisor.0.try_wait().unwrap().is_some());
    assert_eq!(
        updates::read_status(&f.state).unwrap().phase,
        "waiting_cold_start"
    );
    for name in FILES {
        if f.state.join(name).exists() {
            maintenance::open_agent_private(&f.state.join(name)).unwrap();
        }
    }
    assert!(upgrade::local::cold_agent_boot_allowed(&f.state).unwrap());
    let intent: Value = storage::read(
        &updates::directory(&f.state).join(format!("restart-{}.json", f.status.operation_id)),
    )
    .unwrap();
    assert_eq!(intent["stopAuthorized"], true);
    let disk: Value = storage::read(&f.state.join("handoff/state.json")).unwrap();
    assert_eq!(
        disk["operations"][intent["fence"].as_str().unwrap()]["receipt"]["phase"],
        "cancelled"
    );
}

#[test]
fn private_file_migration_requires_signed_explicit_current_install_and_only_visits_whitelist() {
    let f = signed_install();
    for name in FILES {
        let path = f.state.join(name);
        storage::private_dir(path.parent().unwrap()).unwrap();
        fs::write(path, b"private bytes").unwrap();
    }
    // A non-whitelisted hardlink must neither be visited nor block the repair.
    let unrelated = f.state.join("export.json");
    fs::write(&unrelated, b"unrelated").unwrap();
    fs::hard_link(&unrelated, f.state.join("export-copy.json")).unwrap();
    let before = Descriptor::read(&unrelated);
    let mut automatic = f.status.clone();
    automatic.explicit_install = false;
    updates::save(&f.state, &mut automatic, "waiting_idle").unwrap();
    {
        let _busy = storage::Lock::acquire(&updates::directory(&f.state).join("worker.lock")).unwrap();
        prepare_explicit(&f.root, &f.state, &automatic.operation_id).unwrap();
    }
    assert!(
        Migration::for_install(&f.root, &f.state, &f.bin, &automatic)
            .unwrap()
            .is_none()
    );
    let migration = Migration::for_install(&f.root, &f.state, &f.bin, &f.status)
        .unwrap()
        .unwrap();
    migration.prepare().unwrap();
    for name in FILES {
        maintenance::open_agent_private(&f.state.join(name)).unwrap();
    }
    assert_ne!(
        unsafe { EqualSid(before.owner(), Descriptor::read(&unrelated).owner()) },
        0
    );
    assert_eq!(
        before.dacl_bytes(),
        Descriptor::read(&unrelated).dacl_bytes()
    );
    let mut wrong = f.status.clone();
    wrong.generation = Some("a".repeat(64));
    assert!(Migration::for_install(&f.root, &f.state, &f.bin, &wrong).is_err());
    let offer = updates::directory(&f.state).join("offer.json");
    let original = fs::read(&offer).unwrap();
    let mut bad: Value = serde_json::from_slice(&original).unwrap();
    bad["signature"] = json!("bad signature");
    fs::write(&offer, serde_json::to_vec(&bad).unwrap()).unwrap();
    assert!(Migration::for_install(&f.root, &f.state, &f.bin, &f.status).is_err());
    fs::write(&offer, original).unwrap();
    fs::write(f.bin.join("pocket-agent.exe"), b"changed").unwrap();
    assert!(Migration::for_install(&f.root, &f.state, &f.bin, &f.status).is_err());
    assert!(
        Migration::for_install(&f.root, &f.root.join("different-state"), &f.bin, &f.status)
            .is_err()
    );
}
fn sid() -> String {
    unsafe {
        let mut token = null_mut();
        assert_ne!(
            OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token),
            0
        );
        let mut size = 0;
        GetTokenInformation(token, TokenUser, null_mut(), 0, &mut size);
        let mut data = vec![0usize; (size as usize).div_ceil(size_of::<usize>())];
        assert_ne!(
            GetTokenInformation(token, TokenUser, data.as_mut_ptr().cast(), size, &mut size),
            0
        );
        CloseHandle(token);
        let mut text = null_mut();
        assert_ne!(
            ConvertSidToStringSidW((*data.as_ptr().cast::<TOKEN_USER>()).User.Sid, &mut text),
            0
        );
        let mut len = 0;
        while *text.add(len) != 0 {
            len += 1;
        }
        let result = String::from_utf16(std::slice::from_raw_parts(text, len)).unwrap();
        LocalFree(text.cast());
        result
    }
}
fn temp() -> tempfile::TempDir {
    tempfile::Builder::new()
        .prefix("owner-migration-")
        .tempdir_in(env!("CARGO_MANIFEST_DIR"))
        .unwrap()
}
fn create_file(path: &Path, sddl: &str) {
    let d = Descriptor::parse(&sddl.replace("{user}", &sid()));
    let attributes = SECURITY_ATTRIBUTES {
        nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: d.0,
        bInheritHandle: 0,
    };
    let name: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let h = unsafe {
        CreateFileW(
            name.as_ptr(),
            GENERIC_READ | GENERIC_WRITE,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            &attributes,
            CREATE_NEW,
            FILE_ATTRIBUTE_NORMAL,
            null_mut(),
        )
    };
    assert_ne!(
        h,
        INVALID_HANDLE_VALUE,
        "{}",
        std::io::Error::last_os_error()
    );
    let mut file = unsafe { fs::File::from_raw_handle(h) };
    std::io::Write::write_all(&mut file, b"preserve private bytes").unwrap();
}

#[test]
fn private_file_migration_recognizes_only_admin_owner_and_current_user() {
    let user = Descriptor::parse(&format!("O:{}", sid()));
    assert!(!unsafe { needs_migration(user.owner(), user.owner()) }.unwrap());
    let admin = Descriptor::parse("O:BA");
    assert!(unsafe { needs_migration(admin.owner(), user.owner()) }.unwrap());
    for owner in ["SY", "S-1-5-21-111-222-333-1234"] {
        let foreign = Descriptor::parse(&format!("O:{owner}"));
        assert!(unsafe { needs_migration(foreign.owner(), user.owner()) }.is_err());
    }
}

#[test]
fn private_file_migration_rejects_hardlink_without_touching_content_or_acl() {
    let dir = temp();
    let path = dir.path().join("control.json");
    create_file(&path, "O:{user}D:P(A;;FA;;;{user})(A;;FA;;;SY)");
    let link = dir.path().join("alias");
    fs::hard_link(&path, &link).unwrap();
    let before = Descriptor::read(&path).dacl_bytes();
    assert!(
        repair(&path, true).is_err(),
        "a hardlinked capability must not be migrated"
    );
    assert_eq!(fs::read(&link).unwrap(), b"preserve private bytes");
    assert_eq!(Descriptor::read(&path).dacl_bytes(), before);
}

#[test]
fn private_file_migration_default_owner_becomes_strictly_readable_without_acl_changes() {
    let dir = temp();
    let state = dir.path().join("state");
    storage::private_dir(&state).unwrap();
    let path = state.join("control.json");
    // Deliberately keep Windows' default TokenOwner, including BA on elevated CI.
    fs::write(&path, b"preserve private bytes").unwrap();
    let before = Descriptor::read(&path);
    let admin = unsafe { IsWellKnownSid(before.owner(), WinBuiltinAdministratorsSid) } != 0;
    if std::env::var_os("POCKET_TEST_REQUIRE_ADMIN_OWNER").is_some() {
        assert!(
            admin,
            "CI must exercise an actual Administrators-owned file"
        );
    }
    if admin {
        assert!(maintenance::open_agent_private(&path).is_err());
    }
    repair(&path, true).unwrap();
    maintenance::open_agent_private(&path).unwrap();
    let current = Descriptor::parse(&format!("O:{}", sid()));
    assert_ne!(
        unsafe { EqualSid(Descriptor::read(&path).owner(), current.owner()) },
        0
    );
    assert_eq!(Descriptor::read(&path).dacl_bytes(), before.dacl_bytes());
    assert_eq!(fs::read(&path).unwrap(), b"preserve private bytes");
}

#[test]
fn private_file_migration_current_user_is_unchanged_and_broad_or_null_acl_rejected() {
    for (n, acl) in [
        "D:P(A;;FA;;;{user})(A;;FA;;;SY)",
        "D:P(A;;FA;;;{user})(A;;FR;;;WD)",
        "D:NO_ACCESS_CONTROL",
    ]
    .iter()
    .enumerate()
    {
        let dir = temp();
        let path = dir.path().join("control.json");
        create_file(&path, &format!("O:{{user}}{acl}"));
        let before = Descriptor::read(&path);
        let result = repair(&path, true);
        assert_eq!(result.is_ok(), n == 0, "{result:?}");
        let after = Descriptor::read(&path);
        assert_ne!(unsafe { EqualSid(before.owner(), after.owner()) }, 0);
        assert_eq!(before.dacl_bytes(), after.dacl_bytes());
        assert_eq!(fs::read(path).unwrap(), b"preserve private bytes");
    }
}

#[test]
fn private_file_migration_current_user_noop_does_not_require_write_owner() {
    let dir = temp();
    let path = dir.path().join("control.json");
    create_file(&path, "O:{user}D:P(A;;FA;;;{user})");
    let descriptor = Descriptor::parse(&format!("D:P(A;;FR;;;{})", sid()));
    let file = fs::OpenOptions::new()
        .access_mode(READ_CONTROL | WRITE_DAC)
        .open(&path)
        .unwrap();
    assert_eq!(
        unsafe {
            SetSecurityInfo(
                file.as_raw_handle(),
                SE_FILE_OBJECT,
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                null_mut(),
                null_mut(),
                descriptor.dacl(),
                null_mut(),
            )
        },
        0
    );
    drop(file);
    let before = Descriptor::read(&path);
    let modified = fs::metadata(&path).unwrap().modified().unwrap();
    assert!(open(&path, true).is_err(), "fixture must lack WRITE_OWNER");
    repair(&path, true).unwrap();
    maintenance::open_agent_private(&path).unwrap();
    assert_ne!(
        unsafe { EqualSid(before.owner(), Descriptor::read(&path).owner()) },
        0
    );
    assert_eq!(before.dacl_bytes(), Descriptor::read(&path).dacl_bytes());
    assert_eq!(fs::metadata(&path).unwrap().modified().unwrap(), modified);
    // The fixture may only be read by its own user, so its directory could not be removed when the test ended:
    // every run left an `owner-migration-*` folder beside the sources. It is given back full access first.
    let full = Descriptor::parse(&format!("D:P(A;;FA;;;{})", sid()));
    let file = fs::OpenOptions::new()
        .access_mode(READ_CONTROL | WRITE_DAC)
        .open(&path)
        .unwrap();
    assert_eq!(
        unsafe {
            SetSecurityInfo(
                file.as_raw_handle(),
                SE_FILE_OBJECT,
                DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
                null_mut(),
                null_mut(),
                full.dacl(),
                null_mut(),
            )
        },
        0
    );
    drop(file);
    drop(dir);
    assert!(!path.exists(), "the fixture's directory is removed with the test");
}

#[test]
fn private_file_runtime_atomic_and_first_lock_use_current_user_without_normalizing_token() {
    let dir = temp();
    let state = dir.path().join("state");
    storage::private_dir(&state).unwrap();
    let baseline = state.join("old-default.json");
    fs::write(&baseline, b"default").unwrap();
    assert_default_owner(&baseline);
    let current = Descriptor::parse(&format!("O:{}", sid()));
    for name in ["control.json", "handoff.json", "bootstrap-trust.json"] {
        let path = state.join(name);
        for n in 0..3 {
            storage::atomic(&path, &json!({"sequence":n})).unwrap();
            assert_ne!(
                unsafe { EqualSid(Descriptor::read(&path).owner(), current.owner()) },
                0
            );
            maintenance::open_agent_private(&path).unwrap();
        }
    }
    let private = state.join("maintenance.json");
    maintenance::write_private(&private, &json!({"retained":true})).unwrap();
    maintenance::open_private(&private).unwrap();
    let path = state.join("maintenance.lock");
    let lock = storage::Lock::acquire(&path).unwrap();
    maintenance::open_private(&path).unwrap();
    assert_ne!(
        unsafe { EqualSid(Descriptor::read(&path).owner(), current.owner()) },
        0
    );
    assert!(storage::Lock::acquire(&path).is_err());
    // New lock handles must keep the exact object pinned against replacement.
    assert!(fs::rename(&path, state.join("moved.lock")).is_err());
    drop(lock);
    let _reopened = storage::Lock::acquire(&path).unwrap();
    maintenance::open_private(&path).unwrap();
    assert_default_owner(&baseline);
}

#[test]
fn private_file_migration_precedes_maintenance_waits_and_preserves_the_live_lock() {
    use fs2::FileExt;
    let mut f = signed_install();
    storage::private_dir(&storage::control(&f.state)).unwrap();
    storage::private_dir(&f.root.join("control")).unwrap();
    let process = ProcessIdentity::capture(std::process::id()).unwrap();
    let mut supervisor = process.clone();
    supervisor.pid += 1;
    let request = maintenance::Request {
        protocol: 1,
        operation_id: uuid::Uuid::new_v4().to_string(),
        from_generation: crate::installation::generation(&f.bin).unwrap(),
        supervisor,
        coordinator: process,
        child: None,
        action: maintenance::Action::Enter,
    };
    let mailbox = storage::control(&f.state).join("maintenance-request.json");
    let journal = storage::control(&f.state).join("maintenance.json");
    let lock_path = storage::control(&f.state).join("maintenance.lock");
    let request_bytes = serde_json::to_vec(&request).unwrap();
    let journal_bytes = serde_json::to_vec(&maintenance::Journal {
        request: request.clone(),
        phase: maintenance::Phase::Owned,
    })
    .unwrap();
    fs::write(&mailbox, &request_bytes).unwrap();
    fs::write(&journal, &journal_bytes).unwrap();
    fs::write(&lock_path, b"same lock object").unwrap();
    for path in [&mailbox, &journal, &lock_path] {
        assert_default_owner(path);
    }
    let lock = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(&lock_path)
        .unwrap();
    lock.try_lock_exclusive().unwrap();
    let file_id = |file: &fs::File| {
        let mut info: BY_HANDLE_FILE_INFORMATION = unsafe { std::mem::zeroed() };
        assert_ne!(
            unsafe { GetFileInformationByHandle(file.as_raw_handle(), &mut info) },
            0
        );
        (
            info.dwVolumeSerialNumber,
            info.nFileIndexHigh,
            info.nFileIndexLow,
        )
    };
    let identity = file_id(&lock);
    updates::save(&f.state, &mut f.status, "waiting_cold_start").unwrap();
    let result = super::super::super::advance(&f.root, &f.state, &f.status.operation_id).unwrap();
    assert!(
        !result.0,
        "pending/owned maintenance must still block the update"
    );
    assert_eq!(fs::read(&mailbox).unwrap(), request_bytes);
    assert_eq!(fs::read(&journal).unwrap(), journal_bytes);
    for path in [&mailbox, &journal, &lock_path] {
        maintenance::open_private(path).unwrap();
    }
    assert!(storage::Lock::acquire(&lock_path).is_err());
    assert_eq!(file_id(&fs::File::open(&lock_path).unwrap()), identity);
    fs::remove_file(&mailbox).unwrap();
    assert!(
        !super::super::super::advance(&f.root, &f.state, &f.status.operation_id)
            .unwrap()
            .0
    );
    assert_eq!(
        maintenance::read_status(&f.state).unwrap().unwrap().phase,
        maintenance::Phase::Owned
    );
    drop(lock);
    maintenance::submit(&f.state, &request).unwrap();
    assert_eq!(file_id(&fs::File::open(&lock_path).unwrap()), identity);
    assert_eq!(fs::read(&lock_path).unwrap(), b"same lock object");
}

#[test]
fn private_file_migration_switching_recovery_uses_previous_signed_anchor_before_reads() {
    let mut f = signed_install();
    let old: Value = storage::read(&f.root.join("desktop-install.json")).unwrap();
    let target = f.status.generation.clone().unwrap();
    let next = updates::prepare_switch(&mut f.status, old, &target).unwrap();
    storage::atomic(&f.root.join("desktop-install.json"), &next).unwrap();
    updates::save(&f.state, &mut f.status, "switching").unwrap();
    for name in [
        "desktop/upgrade-local.json",
        "config.json",
        "desktop/supervisor.json",
    ] {
        fs::write(f.state.join(name), b"retained handoff state").unwrap();
        assert_default_owner(&f.state.join(name));
    }
    prepare_explicit(&f.root, &f.state, &f.status.operation_id).unwrap();
    for name in [
        "desktop/upgrade-local.json",
        "config.json",
        "desktop/supervisor.json",
    ] {
        maintenance::open_agent_private(&f.state.join(name)).unwrap();
        assert_eq!(
            fs::read(f.state.join(name)).unwrap(),
            b"retained handoff state"
        );
    }
    assert_eq!(updates::read_status(&f.state).unwrap().phase, "switching");
    assert_eq!(
        storage::read::<Value>(&f.root.join("desktop-install.json")).unwrap(),
        next
    );
}

#[test]
fn private_file_runtime_bootstrap_written_by_signed_installer_is_strictly_readable() {
    use sha2::{Digest, Sha256};
    let mut f = signed_install();
    let mut manifest: Value = storage::read(&f.bin.join("windows-manifest.json")).unwrap();
    manifest["files"]
        .as_array_mut()
        .unwrap()
        .retain(|file| file["path"] != "windows-update-trust.json");
    let bytes = serde_json::to_vec(&manifest).unwrap();
    let generation = format!("{:x}", Sha256::digest(&bytes));
    let bin = f.root.join("bin").join(&generation);
    storage::private_dir(&bin).unwrap();
    for entry in manifest["files"].as_array().unwrap() {
        let name = entry["path"].as_str().unwrap();
        fs::copy(f.bin.join(name), bin.join(name)).unwrap();
    }
    fs::write(bin.join("windows-manifest.json"), bytes).unwrap();
    f.bin = bin;
    let mut record: Value = storage::read(&f.root.join("desktop-install.json")).unwrap();
    record["generation"] = json!(generation);
    record["releaseHash"] = record["generation"].clone();
    storage::atomic(&f.root.join("desktop-install.json"), &record).unwrap();
    let source = f
        .root
        .join("bin")
        .join(f.status.generation.as_ref().unwrap());
    let policy: Value = storage::read(&source.join("windows-update-trust.json")).unwrap();
    let offer = updates::directory(&f.state).join("offer.json");
    updates::stage_local(
        &f.root,
        &f.state,
        &source,
        &offer,
        policy["publicKey"].as_str(),
    )
    .unwrap();
    let bootstrap = updates::directory(&f.state).join("bootstrap-trust.json");
    maintenance::open_agent_private(&bootstrap).unwrap();
    assert_eq!(
        updates::trust(&f.bin, &f.state).unwrap().public_key,
        policy["publicKey"].as_str().unwrap()
    );
}
