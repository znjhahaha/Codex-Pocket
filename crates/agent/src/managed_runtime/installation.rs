use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use sha2::{Digest, Sha256};
use std::{
    collections::BTreeSet,
    fs::File,
    io::Read,
    path::{Path, PathBuf},
};

pub const HOST_FILENAME: &str = if cfg!(windows) { "pocket-runtime-host.exe" } else { "pocket-runtime-host" };
pub const MANIFEST_FILENAME: &str = if cfg!(windows) { "windows-manifest.json" } else { "runtime-manifest.json" };
const ADAPTER_FILENAME: &str = if cfg!(windows) { "pocket-acp-adapter.exe" } else { "pocket-acp-adapter" };
const PACKAGED_ADAPTER_FILENAME: &str = "libpocket-acp-adapter.so";
const PACKAGED_AGENT_FILENAME: &str = "libpocket-agent.so";
const PACKAGED_HOST_FILENAME: &str = "libpocket-runtime-host.so";
const PACKAGED_MANIFEST_FILENAME: &str = "libpocket-runtime-manifest.so";
/// An Android package installs executables only as `lib*.so` in its native library
/// directory, so that installation carries the same files under those names.
pub fn layout_names(executable: Option<&Path>) -> (&'static str, &'static str) {
    let packaged = cfg!(unix)
        && executable.and_then(Path::file_name).is_some_and(|name| name == PACKAGED_AGENT_FILENAME);
    if packaged {
        (PACKAGED_HOST_FILENAME, PACKAGED_MANIFEST_FILENAME)
    } else {
        (HOST_FILENAME, MANIFEST_FILENAME)
    }
}
/// Whether this process runs from an Android package's native library directory.
pub fn packaged() -> bool {
    current_layout().0 == PACKAGED_HOST_FILENAME
}
/// The program that makes another coding agent look like Codex to a Runtime Host.
pub fn adapter_filename() -> &'static str {
    if packaged() { PACKAGED_ADAPTER_FILENAME } else { ADAPTER_FILENAME }
}
/// File names of the installation this process was started from.
pub fn current_layout() -> (&'static str, &'static str) {
    static NAMES: std::sync::OnceLock<(&str, &str)> = std::sync::OnceLock::new();
    *NAMES.get_or_init(|| layout_names(std::env::current_exe().ok().as_deref()))
}
/// Expected generation comes from independently verified local installed metadata.
/// The launcher verifies the manifest bytes and the executable on every ensure.
#[derive(Clone, Debug)]
pub struct Installation {
    bin: PathBuf,
    generation: String,
}
#[derive(Deserialize)]
struct Manifest {
    schema: u32,
    product: String,
    version: String,
    files: Vec<Entry>,
}
#[derive(Deserialize)]
struct Entry {
    path: String,
    bytes: u64,
    sha256: String,
}
impl Installation {
    pub fn new(bin: impl AsRef<Path>, verified_generation: impl Into<String>) -> Result<Self> {
        let bin = physical(bin.as_ref(), true)?;
        let generation = verified_generation.into();
        ensure!(
            valid_digest(&generation),
            "Verified installation generation must be a SHA256"
        );
        let result = Self { bin, generation };
        result.verify()?;
        Ok(result)
    }
    pub fn generation(&self) -> &str {
        &self.generation
    }
    pub fn verify(&self) -> Result<PathBuf> {
        self.verified(current_layout().0, "Runtime Host")
    }
    /// The adapter other agents run through, checked the way the Host is.
    pub fn adapter(&self) -> Result<PathBuf> {
        self.verified(adapter_filename(), "Agent adapter")
    }
    fn verified(&self, filename: &str, name: &str) -> Result<PathBuf> {
        physical(&self.bin, true)?;
        let manifest_filename = current_layout().1;
        let manifest = self.bin.join(manifest_filename);
        physical(&manifest, false)?;
        let bytes = crate::storage::read_physical(&manifest, 1024 * 1024)?;
        ensure!(
            format!("{:x}", Sha256::digest(&bytes)) == self.generation,
            "Installed manifest generation changed; verify or repair the local installation"
        );
        let manifest: Manifest = serde_json::from_slice(&bytes)
            .map_err(|_| anyhow::anyhow!("Invalid installation manifest"))?;
        ensure!(
            manifest.schema == 1
                && manifest.product == "Codex Pocket"
                && !manifest.version.is_empty(),
            "Invalid installation manifest identity"
        );
        let mut names = BTreeSet::new();
        for file in &manifest.files {
            ensure!(
                names.insert(&file.path),
                "Duplicate installation manifest entry"
            );
            ensure!(
                !file.path.contains(['/', '\\', ':'])
                    && file.path != "."
                    && file.path != ".."
                    && valid_digest(&file.sha256),
                "Invalid installation manifest file entry"
            );
        }
        let host = manifest
            .files
            .iter()
            .find(|f| f.path == filename)
            .with_context(|| format!("Installation lacks the {}; repair the installed package", name.to_lowercase()))?;
        let path = self.bin.join(filename);
        physical(&path, false)?;
        let mut file = File::open(&path)?;
        crate::storage::verify_physical_file(&path, &file)?;
        ensure!(
            file.metadata()?.is_file() && host.bytes > 0 && file.metadata()?.len() == host.bytes,
            "{name} size mismatch; repair installation"
        );
        let mut hash = Sha256::new();
        let mut buffer = [0u8; 65536];
        loop {
            let count = file.read(&mut buffer)?;
            if count == 0 {
                break;
            }
            hash.update(&buffer[..count]);
        }
        ensure!(
            format!("{:x}", hash.finalize()) == host.sha256.to_lowercase(),
            "{name} SHA256 mismatch; repair installation"
        );
        Ok(path)
    }
}
fn valid_digest(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|b| b.is_ascii_hexdigit())
}

pub(super) fn physical(path: &Path, directory: bool) -> Result<PathBuf> {
    ensure!(
        path.is_absolute(),
        "An absolute local physical path is required"
    );
    for ancestor in path.ancestors() {
        let metadata =
            std::fs::symlink_metadata(ancestor).context("Physical path must already exist")?;
        ensure!(
            !metadata.is_symlink(),
            "Selected path uses a symbolic link; select its physical directory"
        );
        #[cfg(windows)]
        {
            use std::os::windows::fs::MetadataExt;
            ensure!(
                metadata.file_attributes() & 0x400 == 0,
                "Selected path uses a reparse point; select its physical directory"
            );
        }
    }
    let result = dunce::canonicalize(path)?;
    ensure!(
        if directory {
            result.is_dir()
        } else {
            result.is_file()
        },
        "Selected path has the wrong file type"
    );
    let name = result.to_string_lossy().replace('/', "\\").to_lowercase();
    ensure!(
        !(name.contains("\\packages\\") && name.contains("\\localcache\\")),
        "Selected path is redirected package storage"
    );
    if !directory {
        let file = File::open(&result)?;
        crate::storage::verify_physical_file(&result, &file)?;
    }
    Ok(result)
}

pub(super) fn binary_for_process(
    expected: &pocket_core::native_process::NativeProcess,
) -> Result<PathBuf> {
    ensure!(
        expected.pid != 0
            && expected.created_at != 0
            && pocket_core::native_process::NativeProcess::capture(expected.pid)? == *expected
            && !expected.terminated(),
        "Selected native process identity changed"
    );
    #[cfg(windows)]
    {
        use std::{ffi::c_void, os::windows::ffi::OsStringExt};
        #[link(name = "kernel32")]
        unsafe extern "system" {
            fn OpenProcess(access: u32, inherit: i32, pid: u32) -> *mut c_void;
            fn QueryFullProcessImageNameW(
                handle: *mut c_void,
                flags: u32,
                buffer: *mut u16,
                size: *mut u32,
            ) -> i32;
            fn CloseHandle(handle: *mut c_void) -> i32;
        }
        let handle = unsafe { OpenProcess(0x1000, 0, expected.pid) };
        ensure!(
            !handle.is_null(),
            "Selected native binary identity unavailable"
        );
        let mut buffer = vec![0u16; 32768];
        let mut size = buffer.len() as u32;
        let ok = unsafe { QueryFullProcessImageNameW(handle, 0, buffer.as_mut_ptr(), &mut size) };
        unsafe { CloseHandle(handle) };
        ensure!(
            ok != 0 && size > 0 && (size as usize) < buffer.len(),
            "Selected native binary path unavailable"
        );
        ensure!(
            pocket_core::native_process::NativeProcess::capture(expected.pid)? == *expected
                && !expected.terminated(),
            "Selected native process replaced during discovery"
        );
        return physical(
            &PathBuf::from(std::ffi::OsString::from_wide(&buffer[..size as usize])),
            false,
        );
    }
    #[cfg(target_os = "macos")]
    {
        let (actual, binary) = pocket_core::native_process::macos::inspect(expected.pid)?;
        ensure!(actual == *expected && !expected.terminated(), "Selected process changed during discovery");
        return physical(&binary, false);
    }
    #[cfg(any(target_os = "linux", target_os = "android"))]
    {
        let binary = crate::native::native_binary(expected.pid)?;
        ensure!(pocket_core::native_process::NativeProcess::capture(expected.pid)? == *expected
            && !expected.terminated(), "Selected process changed during discovery");
        return physical(&binary, false);
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "android", target_os = "macos")))]
    anyhow::bail!("Selected native process image discovery unsupported on this platform")
}

#[cfg(test)]
mod layout_tests {
    use super::*;

    #[test]
    fn only_a_packaged_agent_selects_the_packaged_names() {
        let standard = (HOST_FILENAME, MANIFEST_FILENAME);
        let packaged = if cfg!(unix) {
            ("libpocket-runtime-host.so", "libpocket-runtime-manifest.so")
        } else {
            standard
        };
        assert_eq!(layout_names(Some(Path::new("/data/app/x/lib/arm64/libpocket-agent.so"))), packaged);
        for other in ["/opt/pocket/pocket-agent", "/data/app/x/lib/arm64/libpocket-runtime-host.so", "libpocket-agent.so.bak"] {
            assert_eq!(layout_names(Some(Path::new(other))), standard);
        }
        assert_eq!(layout_names(None), standard);
    }

    #[test]
    fn the_adapter_is_vouched_for_by_the_manifest_as_the_host_is() {
        let dir = tempfile::tempdir().unwrap();
        let (host, manifest_name) = current_layout();
        let adapter = adapter_filename();
        let install = |listed: &[&str]| {
            let entries: Vec<_> = [(host, "host"), (adapter, "adapter")].into_iter().filter(|(name, _)| listed.contains(name)).map(|(name, bytes)| {
                std::fs::write(dir.path().join(name), bytes).unwrap();
                serde_json::json!({"path":name,"bytes":bytes.len(),"sha256":format!("{:x}", Sha256::digest(bytes))})
            }).collect();
            let manifest = serde_json::to_vec(&serde_json::json!({"schema":1,"product":"Codex Pocket","version":"1.0.0","files":entries})).unwrap();
            std::fs::write(dir.path().join(manifest_name), &manifest).unwrap();
            Installation::new(dir.path(), format!("{:x}", Sha256::digest(&manifest))).unwrap()
        };
        let installation = install(&[host, adapter]);
        assert_eq!(installation.adapter().unwrap(), physical(&dir.path().join(adapter), false).unwrap());
        std::fs::write(dir.path().join(adapter), "changed").unwrap();
        assert_eq!(installation.adapter().unwrap_err().to_string(), "Agent adapter SHA256 mismatch; repair installation");
        assert!(installation.verify().is_ok(), "the Host is still the installed one");
        // A file that only stands beside the helper is not part of the installation.
        let unlisted = install(&[host]);
        assert_eq!(unlisted.adapter().unwrap_err().to_string(), "Installation lacks the agent adapter; repair the installed package");
    }
}
