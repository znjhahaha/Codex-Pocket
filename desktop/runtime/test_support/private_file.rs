use super::*;
use crate::connection::OperationError;
use std::ptr::null_mut;
use windows_sys::Win32::{
    Foundation::LocalFree,
    Security::{Authorization::*, *},
    System::Threading::GetCurrentProcess,
};

struct Descriptor(PSECURITY_DESCRIPTOR);

impl Descriptor {
    fn parse(sddl: &str) -> Self {
        let sddl: Vec<u16> = sddl.encode_utf16().chain(Some(0)).collect();
        let mut descriptor = null_mut();
        assert_ne!(
            unsafe {
                ConvertStringSecurityDescriptorToSecurityDescriptorW(
                    sddl.as_ptr(),
                    SDDL_REVISION_1,
                    &mut descriptor,
                    null_mut(),
                )
            },
            0,
            "{}",
            std::io::Error::last_os_error()
        );
        Self(descriptor)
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

    fn dacl(&self) -> *mut ACL {
        let mut dacl = null_mut();
        let (mut present, mut defaulted) = (0, 0);
        assert_ne!(
            unsafe { GetSecurityDescriptorDacl(self.0, &mut present, &mut dacl, &mut defaulted) },
            0
        );
        dacl
    }
}

impl Drop for Descriptor {
    fn drop(&mut self) {
        unsafe {
            LocalFree(self.0);
        }
    }
}

fn current_user_sid() -> String {
    let user = token_user(unsafe { GetCurrentProcess() }).unwrap();
    unsafe {
        let sid = (*user.as_ptr().cast::<TOKEN_USER>()).User.Sid;
        let mut text = null_mut();
        assert_ne!(ConvertSidToStringSidW(sid, &mut text), 0);
        let mut len = 0;
        while *text.add(len) != 0 {
            len += 1;
        }
        let result = String::from_utf16(std::slice::from_raw_parts(text, len)).unwrap();
        LocalFree(text.cast());
        result
    }
}

fn check_descriptor(sddl: &str, allow_system: bool) -> Result<()> {
    let descriptor = Descriptor::parse(&sddl.replace("{user}", &current_user_sid()));
    let user = token_user(unsafe { GetCurrentProcess() }).unwrap();
    unsafe {
        authenticate_windows_descriptor(
            descriptor.owner(),
            descriptor.dacl(),
            (*user.as_ptr().cast::<TOKEN_USER>()).User.Sid,
            allow_system,
        )
    }
}

fn assert_permission_failure(error: anyhow::Error, detail: &str) {
    let error = error.context("PRIVATE path token=never-publish");
    // The policy is shared by control.json and maintenance capabilities.
    for stage in ["helper_control", "routes_read", "maintenance"] {
        let failure = OperationError::from_error(stage, &error);
        assert_eq!(failure.code, "permission_denied", "{stage}: {failure:?}");
        assert_eq!(failure.stage, stage);
        assert!(!failure.retryable);
        assert_eq!(failure.actions, ["export_diagnostics"]);
        assert_eq!(failure.os_code, None);
        assert!(failure.message.contains("文件"));
        assert!(failure.message.contains(detail), "{}", failure.message);
        assert!(!failure.message.contains("稍后"));
        assert!(!serde_json::to_string(&failure).unwrap().contains("PRIVATE"));
    }
}

#[test]
fn private_file_foreign_owner_is_not_helper_unavailable() {
    // In-memory Windows descriptors exercise the same SID/ACL check without
    // requiring elevation or changing the owner of any installed file.
    for owner in ["BA", "SY", "S-1-5-21-111-222-333-1234"] {
        for allow_system in [false, true] {
            let error = check_descriptor(&format!("O:{owner}D:P(A;;FA;;;{{user}})"), allow_system)
                .unwrap_err();
            assert_permission_failure(error, "所有者");
        }
    }
}

#[test]
fn private_file_unsafe_dacl_is_not_helper_unavailable() {
    for acl in [
        "D:NO_ACCESS_CONTROL",
        "D:P",
        "D:P(A;;FA;;;{user})(A;;FR;;;WD)",
        "D:P(A;;FA;;;{user})(A;;FR;;;BA)",
        "D:P(D;;FW;;;WD)(A;;FA;;;{user})",
    ] {
        for allow_system in [false, true] {
            let error = check_descriptor(&format!("O:{{user}}{acl}"), allow_system).unwrap_err();
            assert_permission_failure(error, "访问权限");
        }
    }
}

#[test]
fn private_file_local_system_grant_remains_agent_only() {
    for allow_system in [false, true] {
        check_descriptor("O:{user}D:P(A;;FA;;;{user})", allow_system).unwrap();
    }
    let sddl = "O:{user}D:P(A;;FA;;;{user})(A;;FA;;;SY)";
    check_descriptor(sddl, true).unwrap();
    let error = check_descriptor(sddl, false).unwrap_err();
    assert_permission_failure(error, "访问权限");
}

fn fixture_file(sddl: &str) -> (tempfile::TempDir, PathBuf) {
    use std::{
        io::Write,
        os::windows::{ffi::OsStrExt, io::FromRawHandle},
    };
    use windows_sys::Win32::{Foundation::*, Storage::FileSystem::*};
    // Keep the process's default TokenOwner untouched. The explicit owner here
    // isolates ACL tests from elevation; it does not simulate a foreign owner.
    let dir = tempfile::Builder::new()
        .prefix("PRIVATE-control-")
        .tempdir_in(env!("CARGO_MANIFEST_DIR"))
        .unwrap();
    let path = dir.path().join("control.json");
    let descriptor = Descriptor::parse(&sddl.replace("{user}", &current_user_sid()));
    let attributes = SECURITY_ATTRIBUTES {
        nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: descriptor.0,
        bInheritHandle: 0,
    };
    let name: Vec<u16> = path.as_os_str().encode_wide().chain(Some(0)).collect();
    let handle = unsafe {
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
        handle,
        INVALID_HANDLE_VALUE,
        "{}",
        std::io::Error::last_os_error()
    );
    let mut file = unsafe { File::from_raw_handle(handle) };
    file.write_all(b"PRIVATE endpoint token=never-publish")
        .unwrap();
    (dir, path)
}

#[test]
fn private_file_control_reader_rejects_broad_acl_before_parsing_without_repair() {
    let (dir, path) = fixture_file("O:{user}D:P(A;;FA;;;{user})(A;;FR;;;WD)");
    let original = std::fs::read(&path).unwrap();
    for _ in 0..2 {
        let error =
            crate::process::local_control(dir.path(), "status", serde_json::json!({})).unwrap_err();
        assert_permission_failure(error, "访问权限");
        assert_permission_failure(open_private(&path).unwrap_err(), "访问权限");
        assert_eq!(std::fs::read(&path).unwrap(), original);
    }
}

#[test]
fn private_file_opened_agent_and_maintenance_keep_distinct_system_acl_policy() {
    let (_dir, path) = fixture_file("O:{user}D:P(A;;FA;;;{user})(A;;FA;;;SY)");
    open_agent_private(&path).unwrap();
    assert_permission_failure(open_private(&path).unwrap_err(), "访问权限");
}

#[test]
fn private_file_descriptor_query_preserves_permission_os_code() {
    use std::os::windows::fs::OpenOptionsExt;
    use windows_sys::Win32::Storage::FileSystem::FILE_READ_DATA;
    let (_dir, path) = fixture_file("O:{user}D:P(A;;FA;;;{user})");
    // A data-only handle lacks READ_CONTROL even when its caller owns the file.
    let file = std::fs::OpenOptions::new()
        .access_mode(FILE_READ_DATA)
        .open(path)
        .unwrap();
    let error = authenticate_file(&file, true)
        .unwrap_err()
        .context("PRIVATE control path");
    let failure = OperationError::from_error("helper_control", &error);
    assert_eq!(failure.code, "permission_denied", "{failure:?}");
    assert_eq!(failure.os_code, Some(5));
    assert!(!failure.retryable);
    assert_eq!(failure.actions, ["export_diagnostics"]);
    assert!(!serde_json::to_string(&failure).unwrap().contains("PRIVATE"));
}
