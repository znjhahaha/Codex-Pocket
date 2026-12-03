#![cfg(windows)]

use std::{os::windows::process::CommandExt, path::Path, process::Command};

#[test]
fn private_identity_uses_the_process_token_without_localized_commands() {
    let directory = tempfile::tempdir().unwrap();
    let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/windows-identity.ps1");
    let output = Command::new("powershell.exe")
        .args([
            "-NoProfile",
            "-NonInteractive",
            "-ExecutionPolicy",
            "Bypass",
            "-File",
        ])
        .arg(script)
        .arg("-AgentPath")
        .arg(env!("CARGO_BIN_EXE_pocket-agent"))
        .arg("-FixtureRoot")
        .arg(directory.path().join("identity"))
        .env_remove("PSModulePath")
        .creation_flags(0x08000000)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "Windows identity regression failed: {}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}
