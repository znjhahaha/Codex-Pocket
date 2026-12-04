//! Owner repair belongs to the verified explicit installer, never to a reader.
use super::*;
use crate::supervisor::maintenance;

/// Only the explicit installer can inspect a legacy authorization record. The
/// caller must validate its key and signed candidate BEFORE the owner changes.
#[cfg(windows)]
pub(crate) fn bootstrap<T>(
    bin: &Path,
    state: &Path,
    mut verify: impl FnMut(&mut std::fs::File) -> Result<T>,
) -> Result<T> {
    windows::repair_validated(&updates::directory(state).join("bootstrap-trust.json"), true, |file, migrate| {
        // Existing current-user trust retains its original staging contract.
        // Taking legacy BA ownership additionally requires the installed files.
        if migrate { upgrade::local::verify_generation_inventory(bin)?; }
        verify(file)
    })
}

const FILES: [&str; 10] = [
    "control.json",
    "commands.json",
    "question-receipts.json",
    // cold_agent_boot_allowed and cancel_offline read this before/after restart;
    // the old helper also replaces it when quiesce/cancel persists its fence.
    "handoff/state.json",
    // The maintenance gate and other_journals_clear must be able to read their
    // existing intent. Owner repair never clears pending/owned protocol state.
    "desktop/maintenance.lock",
    "desktop/maintenance-request.json",
    "desktop/maintenance.json",
    // The original switching-handoff adapter authenticates these files too.
    "config.json",
    "desktop/supervisor.json",
    "desktop/upgrade-local.json",
];

pub(super) fn prepare_explicit(root: &Path, state: &Path, operation: &str) -> Result<Option<Migration>> {
    if current(state, operation)?.is_none_or(|s| !s.explicit_install) { return Ok(None); }
    let _worker = storage::Lock::acquire(&updates::directory(state).join("worker.lock"))?;
    let _install = updates::InstallMutex::acquire(root)?;
    let Some(status) = current(state, operation)? else {
        return Ok(None);
    };
    if !status.explicit_install {
        return Ok(None);
    }
    let (bin, recorded) = launcher::resolve_release(root)?;
    ensure!(recorded == state, "restart_owner_changed");
    let migration = Migration::for_install(root, state, &bin, &status)?;
    if let Some(migration) = &migration {
        migration.prepare()?;
    }
    Ok(migration)
}

#[derive(Debug)]
pub(crate) struct Migration {
    root: PathBuf,
    state: PathBuf,
    bin: PathBuf,
    operation: String,
    from: String,
    target: String,
    handoff: Option<String>,
}

impl Migration {
    pub(super) fn for_install(
        root: &Path,
        state: &Path,
        bin: &Path,
        status: &updates::UpdateStatus,
    ) -> Result<Option<Self>> {
        if !cfg!(windows) || !status.explicit_install {
            return Ok(None);
        }
        ensure!(
            launcher::resolve_release(root)? == (bin.to_owned(), state.to_owned()),
            "restart_owner_changed"
        );
        let anchor = if matches!(status.phase.as_str(), "switching" | "cold_starting") {
            let old = updates::restorable_record(root, status)?;
            let generation = old["generation"]
                .as_str()
                .filter(|g| g.len() == 64 && g.bytes().all(|b| b.is_ascii_hexdigit()))
                .context("restart_owner_changed")?;
            ensure!(
                old["installRoot"].as_str().map(Path::new) == Some(root)
                    && old["stateDirectory"].as_str().map(Path::new) == Some(state)
                    && old["releaseHash"] == generation,
                "restart_owner_changed"
            );
            let prior = root.join("bin").join(generation);
            ensure!(
                crate::installation::generation(&prior)? == generation,
                "restart_owner_changed"
            );
            prior
        } else {
            bin.to_owned()
        };
        legacy_restart::verify_candidate(&anchor, state, status)?;
        upgrade::local::verify_generation_inventory(&anchor)?;
        Ok(Some(Self {
            root: root.to_owned(), state: state.to_owned(), bin: bin.to_owned(),
            operation: status.operation_id.clone(),
            from: crate::installation::generation(&anchor)?,
            target: status.generation.clone().context("restart_candidate_changed")?,
            handoff: status.handoff_operation_id.clone(),
        }))
    }

    pub(super) fn prepare(&self) -> Result<()> {
        ensure!(
            launcher::resolve_release(&self.root)? == (self.bin.clone(), self.state.clone()),
            "restart_owner_changed"
        );
        #[cfg(windows)]
        for name in FILES {
            let path = self.state.join(name);
            storage::unredirected(&path)?;
            if path.try_exists()? {
                let allow_system = !matches!(
                    name,
                    "desktop/maintenance.lock"
                        | "desktop/maintenance-request.json"
                        | "desktop/maintenance.json"
                        | "desktop/upgrade-local.json"
                );
                windows::repair(&path, allow_system)?;
            }
        }
        Ok(())
    }

    pub(crate) fn validate_handoff(&self, s: &upgrade::UpgradeStatus) -> Result<()> {
        let current = updates::read_status(&self.state)?;
        let handoff = upgrade::read_status(&self.state)?.context("restart_owner_changed")?;
        ensure!(current.explicit_install && current.operation_id == self.operation
            && current.phase == "switching" && current.generation.as_deref() == Some(&self.target)
            && current.handoff_operation_id == self.handoff
            // A crash can commit upgrade.json before handoffOperationId. Bind
            // that existing journal exactly, as the original recovery does.
            && self.handoff.as_deref().is_none_or(|id| id == s.operation_id)
            && handoff.operation_id == s.operation_id
            && handoff.install_root == s.install_root && handoff.state_directory == s.state_directory
            && handoff.from_generation == s.from_generation && handoff.to_generation == s.to_generation
            && s.install_root == self.root && s.state_directory == self.state
            && s.from_generation == self.from && s.to_generation == self.target
            && launcher::resolve_release(&self.root)? == (self.bin.clone(), self.state.clone()),
            "restart_owner_changed");
        Ok(())
    }

    pub(crate) fn maintenance_ack(&self, s: &upgrade::UpgradeStatus) -> Result<Option<maintenance::Journal>> {
        self.validate_handoff(s)?;
        #[cfg(windows)]
        {
            let path = storage::control(&self.state).join("maintenance.json");
            storage::unredirected(&path)?;
            if !path.try_exists()? { return Ok(None); }
            // The old supervisor may atomically replace this during Enter or
            // Recover. Check and read the exact newly published object here,
            // within the original acknowledgement deadline and protocol.
            return windows::repair_validated(&path, false, |file, _| {
                self.validate_handoff(s)?;
                maintenance::read_journal(file)
            }).map(Some);
        }
        #[cfg(not(windows))]
        maintenance::read_status(&self.state)
    }
}

#[cfg(windows)]
mod windows {
    use super::*;
    use std::{
        fs::{File, OpenOptions},
        os::windows::{fs::OpenOptionsExt, io::AsRawHandle},
        ptr::{addr_of_mut, null_mut},
    };
    use windows_sys::Win32::{
        Foundation::LocalFree,
        Security::{Authorization::*, *},
        Storage::FileSystem::*,
        System::Threading::GetCurrentProcess,
    };

    struct Descriptor(PSECURITY_DESCRIPTOR);
    impl Drop for Descriptor {
        fn drop(&mut self) {
            unsafe {
                LocalFree(self.0);
            }
        }
    }

    #[cfg(test)]
    fn open(path: &Path, write_owner: bool) -> Result<File> {
        open_for(path, write_owner, false)
    }

    fn open_for(path: &Path, write_owner: bool, content: bool) -> Result<File> {
        storage::unredirected(path)?;
        Ok(OpenOptions::new()
            .access_mode(
                READ_CONTROL | FILE_READ_ATTRIBUTES | if write_owner { WRITE_OWNER } else { 0 }
                    | if content { FILE_READ_DATA } else { 0 },
            )
            // Trust/acknowledgement bytes stay pinned along with their descriptor
            // through validation and mutation. Live lock repair still shares writes.
            .share_mode(FILE_SHARE_READ | if content { 0 } else { FILE_SHARE_WRITE })
            .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
            .open(path)?)
    }

    fn checked(path: &Path, file: &File, user: PSID, allow_system: bool) -> Result<bool> {
        storage::verify_file_handle(path, file)?;
        unsafe {
            let mut info: BY_HANDLE_FILE_INFORMATION = std::mem::zeroed();
            if GetFileInformationByHandle(file.as_raw_handle(), &mut info) == 0 {
                return Err(std::io::Error::last_os_error().into());
            }
            ensure!(
                info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT == 0,
                storage::RedirectedPath
            );
            ensure!(
                info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY == 0,
                "restart_file_not_regular"
            );
            ensure!(info.nNumberOfLinks == 1, "restart_file_hardlink");
            let (mut owner, mut acl, mut descriptor) = (null_mut(), null_mut(), null_mut());
            let result = GetSecurityInfo(
                file.as_raw_handle(),
                SE_FILE_OBJECT,
                OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
                &mut owner,
                null_mut(),
                &mut acl,
                null_mut(),
                &mut descriptor,
            );
            if result != 0 {
                return Err(std::io::Error::from_raw_os_error(result as i32).into());
            }
            let _descriptor = Descriptor(descriptor);
            let migrate = needs_migration(owner, user)?;
            check_permissions(acl, user, allow_system)?;
            Ok(migrate)
        }
    }

    unsafe fn check_permissions(acl: *mut ACL, user: PSID, allow_system: bool) -> Result<()> {
        unsafe {
            maintenance::authenticate_windows_acl(acl, user, allow_system)?;
            // A SYSTEM-only descriptor cannot authorize taking this file. An
            // inherit-only ACE does not grant access to the file itself either.
            let mut granted = false;
            for index in 0..(*acl).AceCount {
                let mut ace = null_mut();
                ensure!(
                    GetAce(acl, u32::from(index), &mut ace) != 0,
                    maintenance::PrivateFilePolicyError::UnsafePermissions
                );
                let allowed = ace.cast::<ACCESS_ALLOWED_ACE>();
                granted |= EqualSid(addr_of_mut!((*allowed).SidStart).cast(), user) != 0
                    && (*allowed).Mask != 0
                    && (*allowed).Header.AceFlags & INHERIT_ONLY_ACE as u8 == 0;
            }
            ensure!(
                granted,
                maintenance::PrivateFilePolicyError::UnsafePermissions
            );
            Ok(())
        }
    }

    pub(super) fn repair(path: &Path, allow_system: bool) -> Result<()> {
        repair_with(path, allow_system, false, |_, _| Ok(()))
    }

    pub(super) fn repair_validated<T>(
        path: &Path,
        allow_system: bool,
        verify: impl FnMut(&mut File, bool) -> Result<T>,
    ) -> Result<T> {
        repair_with(path, allow_system, true, verify)
    }

    fn repair_with<T>(path: &Path, allow_system: bool, content: bool, mut verify: impl FnMut(&mut File, bool) -> Result<T>) -> Result<T> {
        let token = maintenance::token_user(unsafe { GetCurrentProcess() })?;
        let user = unsafe { (*token.as_ptr().cast::<TOKEN_USER>()).User.Sid };
        let mut file = open_for(path, false, content)?;
        if !checked(path, &file, user, allow_system)? {
            maintenance::authenticate_file(&file, allow_system)?;
            return verify(&mut file, false);
        }
        verify(&mut file, true)?;
        drop(file);
        // Only a legacy BA owner needs WRITE_OWNER. Repeat every check on the
        // same non-delete-shared handle that performs the mutation; a replaced
        // file must never inherit the first handle's approval.
        let mut file = open_for(path, true, content)?;
        let migrate = checked(path, &file, user, allow_system)?;
        let value = verify(&mut file, migrate)?;
        if migrate {
            let result = unsafe {
                SetSecurityInfo(
                    file.as_raw_handle(),
                    SE_FILE_OBJECT,
                    OWNER_SECURITY_INFORMATION,
                    user,
                    null_mut(),
                    null_mut(),
                    null_mut(),
                )
            };
            if result != 0 {
                return Err(std::io::Error::from_raw_os_error(result as i32).into());
            }
        }
        maintenance::authenticate_file(&file, allow_system)?;
        Ok(value)
    }

    unsafe fn needs_migration(owner: PSID, user: PSID) -> Result<bool> {
        ensure!(
            !owner.is_null(),
            maintenance::PrivateFilePolicyError::UnexpectedOwner
        );
        if unsafe { EqualSid(owner, user) } != 0 {
            return Ok(false);
        }
        ensure!(
            unsafe { IsWellKnownSid(owner, WinBuiltinAdministratorsSid) } != 0,
            maintenance::PrivateFilePolicyError::UnexpectedOwner
        );
        Ok(true)
    }

    #[cfg(test)]
    #[path = "../../test_support/private_file_migration.rs"]
    mod tests;
}
