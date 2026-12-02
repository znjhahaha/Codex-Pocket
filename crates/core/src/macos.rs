//! macOS account paths and authenticated Codex bundle discovery.
use anyhow::{Context, Result, ensure};
use std::{ffi::{CStr, OsString}, os::unix::ffi::OsStringExt, path::{Path, PathBuf}, process::Command};

pub fn home() -> Result<PathBuf> {
    let mut entry: libc::passwd = unsafe { std::mem::zeroed() };
    let mut result = std::ptr::null_mut();
    let mut bytes = vec![0u8; 64 * 1024];
    let status = unsafe { libc::getpwuid_r(libc::geteuid(), &mut entry, bytes.as_mut_ptr().cast(), bytes.len(), &mut result) };
    ensure!(status == 0 && !result.is_null() && !entry.pw_dir.is_null(), "macos_home_unavailable");
    let home = PathBuf::from(OsString::from_vec(unsafe { CStr::from_ptr(entry.pw_dir) }.to_bytes().to_vec()));
    ensure!(home.is_absolute() && home.is_dir(), "macos_home_invalid");
    Ok(home.canonicalize()?)
}
pub fn application_support() -> Result<PathBuf> { Ok(home()?.join("Library/Application Support")) }

/// Selected when compiling every component of the ad-hoc test bundle.
pub fn is_preview() -> bool { option_env!("POCKET_MACOS_PREVIEW") == Some("1") }

pub fn install_root() -> Result<PathBuf> {
    Ok(application_support()?.join(if is_preview() { "CodexPocketPreview" } else { "CodexPocket" }))
}

fn pairing_service() -> &'static str {
    if is_preview() { "dev.codexpocket.preview.pairing" } else { "dev.codexpocket.pairing" }
}

/// Pairing bootstrap tokens are resolved only on the execution device. JSON
/// journals retain stable references, so checkpoints do not depend on a login
/// Keychain being available to an unrelated process.
pub fn store_pairing(value: &mut serde_json::Value) -> Result<()> {
    let id=value["computerId"].as_str().context("pairing_identity_missing")?.to_owned();
    uuid::Uuid::parse_str(&id)?;
    for field in ["helperToken", "phoneToken"] {
        let token=value[field].as_str().filter(|s|!s.is_empty() && !s.starts_with("keychain:")).context("pairing_token_invalid")?;
        let account=format!("{id}:{field}");
        security_framework::passwords::set_generic_password(pairing_service(), &account, token.as_bytes())
            .map_err(|_|anyhow::anyhow!("macos_keychain_write_failed"))?;
        value[field]=serde_json::Value::String(format!("keychain:v1:{account}"));
    }
    Ok(())
}
pub fn load_pairing(value: &mut serde_json::Value) -> Result<()> {
    let id=value["computerId"].as_str().context("pairing_identity_missing")?.to_owned();
    uuid::Uuid::parse_str(&id)?;
    for field in ["helperToken", "phoneToken"] {
        let account=format!("{id}:{field}");
        ensure!(value[field].as_str()==Some(format!("keychain:v1:{account}").as_str()), "macos_pairing_keychain_reference_invalid");
        let token=security_framework::passwords::get_generic_password(pairing_service(), &account)
            .map_err(|_|anyhow::anyhow!("macos_keychain_read_failed"))?;
        value[field]=serde_json::Value::String(String::from_utf8(token).context("pairing_token_encoding_invalid")?);
    }
    Ok(())
}

#[derive(Clone, Debug)]
pub struct CodexApp {
    pub bundle: PathBuf,
    pub executable: PathBuf,
    pub cli: PathBuf,
    pub version: String,
}
/// A private desktop protocol needs a trusted, explicitly pinned publisher.
/// Release builds supply the Team ID verified from the accepted Codex app.
/// Development never treats an arbitrary same-user socket as the desktop.
pub fn codex_app() -> Result<CodexApp> {
    let team = option_env!("POCKET_CODEX_TEAM_ID").context("macos_codex_publisher_not_configured")?;
    ensure!(team.len() == 10 && team.bytes().all(|b| b.is_ascii_uppercase() || b.is_ascii_digit()), "macos_codex_publisher_invalid");
    if let Some(path) = std::env::var_os("POCKET_CODEX_APP") {
        let path = PathBuf::from(path);
        ensure!(path.is_absolute(), "macos_codex_app_path_invalid");
        return verified_codex_bundle(&path,team);
    }
    // The official 26.1120.50957 DMG contains ChatGPT.app, whose signed bundle
    // identifier remains com.openai.codex. A filename alone is never identity.
    for directory in [home()?.join("Applications"),PathBuf::from("/Applications")] {
        for name in ["ChatGPT.app","Codex.app"] {
            if let Ok(app)=verified_codex_bundle(&directory.join(name),team){return Ok(app)}
        }
    }
    anyhow::bail!("macos_codex_verified_app_missing")
}

fn verified_codex_bundle(bundle:&Path,team:&str)->Result<CodexApp> {
    let bundle=bundle.canonicalize()?;
    let output = Command::new("/usr/bin/plutil").args(["-convert", "json", "-o", "-"]).arg(bundle.join("Contents/Info.plist")).output()?;
    ensure!(output.status.success() && output.stdout.len() <= 65536, "macos_codex_metadata_unavailable");
    let info: serde_json::Value = serde_json::from_slice(&output.stdout)?;
    ensure!(info["CFBundleIdentifier"] == "com.openai.codex", "macos_codex_bundle_identity_mismatch");
    let executable = info["CFBundleExecutable"].as_str().filter(|s| !s.is_empty() && !s.contains(['/', '\\']) && *s != "." && *s != "..")
        .context("macos_codex_executable_invalid")?;
    let requirement = format!("=anchor apple generic and identifier \"com.openai.codex\" and certificate leaf[subject.OU] = \"{team}\"");
    let status = Command::new("/usr/bin/codesign").args(["--verify", "--deep", "--strict", "-R", &requirement]).arg(&bundle)
        .stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).status()?;
    ensure!(status.success(), "macos_codex_signature_invalid");
    let executable = bundle.join("Contents/MacOS").join(executable).canonicalize()?;
    // This is the executable selected by module 29805/P in the Mac bootstrap,
    // also present in the downloaded DMG. Do not select the shell wrapper.
    let cli = bundle.join("Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex").canonicalize()?;
    ensure!(executable.starts_with(&bundle) && cli.starts_with(&bundle) && executable.is_file() && cli.is_file(), "macos_codex_bundle_layout_unsupported");
    let version = info["CFBundleShortVersionString"].as_str().context("macos_codex_version_missing")?.to_owned();
    Ok(CodexApp { bundle, executable, cli, version })
}

pub fn private_file(path: &Path) -> Result<std::fs::File> {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
    let file = std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC).open(path)?;
    let m = file.metadata()?;
    ensure!(m.is_file() && m.uid() == unsafe { libc::geteuid() } && m.mode() & 0o077 == 0, "macos_private_file_required");
    Ok(file)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    #[ignore = "Requires an unlocked macOS login Keychain; creates and removes only UUID fixture items"]
    fn keychain_pairing_roundtrip_and_reference_binding() {
        let id=uuid::Uuid::new_v4().to_string();
        struct Cleanup(String);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                for field in ["helperToken","phoneToken"] {
                    let _=security_framework::passwords::delete_generic_password(pairing_service(),&format!("{}:{field}",self.0));
                }
            }
        }
        let _cleanup=Cleanup(id.clone());
        let original=serde_json::json!({"computerId":id,"helperToken":"fixture-helper","phoneToken":"fixture-phone"});
        let mut stored=original.clone();store_pairing(&mut stored).unwrap();
        assert!(!stored.to_string().contains("fixture-"));
        let mut wrong=stored.clone();wrong["computerId"]=serde_json::json!(uuid::Uuid::new_v4().to_string());
        assert!(load_pairing(&mut wrong).is_err());
        load_pairing(&mut stored).unwrap();assert_eq!(stored,original);
    }
    #[test]
    fn account_home_is_persistent_and_absolute() {
        let path = application_support().unwrap();
        assert!(path.is_absolute() && path.ends_with("Library/Application Support"));
        assert!(!path.starts_with(std::env::temp_dir()));
    }
    #[test]
    fn capabilities_reject_public_files_and_symlinks() {
        use std::os::unix::fs::{PermissionsExt, symlink};
        let dir = tempfile::tempdir().unwrap(); let file = dir.path().join("capability");
        std::fs::write(&file, b"fixture").unwrap();
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert!(private_file(&file).is_ok());
        let link = dir.path().join("link"); symlink(&file, &link).unwrap();
        assert!(private_file(&link).is_err());
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).unwrap();
        assert!(private_file(&file).is_err());
    }
}
