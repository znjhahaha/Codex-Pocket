//! Pocket-owned conversation material. The service database remains authoritative;
//! folders never change an execution directory or the native Codex history location.
use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    fs,
    path::{Path, PathBuf},
};

#[derive(Clone, Copy, Debug, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Usage {
    pub file_bytes: u64,
    pub disk_bytes: Option<u64>,
}
impl Usage {
    pub fn zero() -> Self {
        Self {
            file_bytes: 0,
            disk_bytes: Some(0),
        }
    }
    pub fn add(&mut self, other: Self) {
        self.file_bytes += other.file_bytes;
        self.disk_bytes = self.disk_bytes.zip(other.disk_bytes).map(|(a, b)| a + b);
    }
}

pub(crate) fn physical(path: &Path) -> Result<()> {
    for p in path.ancestors() {
        match fs::symlink_metadata(p) {
            Ok(meta) => {
                ensure!(!meta.is_symlink(), "Storage path contains a symbolic link");
                #[cfg(windows)]
                {
                    use std::os::windows::fs::MetadataExt;
                    ensure!(
                        meta.file_attributes() & 0x400 == 0,
                        "Storage path contains a reparse point"
                    );
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}
pub(crate) fn validate_folder(folder: &str) -> Result<()> {
    let p = Path::new(folder);
    ensure!(
        !folder.is_empty()
            && folder.len() <= 4096
            && !folder.chars().any(char::is_control)
            && p.is_absolute()
            && !p
                .components()
                .any(|p| matches!(p, std::path::Component::ParentDir)),
        "Folder must be an absolute local path"
    );
    ensure!(
        !folder.starts_with("\\\\") && !folder.starts_with("//"),
        "Network storage folders are unsupported"
    );
    physical(p)
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Preferences {
    default_folder: PathBuf,
}
pub(crate) fn default_folder(root: &Path) -> Result<PathBuf> {
    let p = root.join("storage-settings.json");
    if !p.try_exists()? {
        return Ok(root.join("conversations"));
    }
    let settings: Preferences = serde_json::from_slice(&crate::storage::read_physical(&p, 16384)?)?;
    validate_folder(
        settings
            .default_folder
            .to_str()
            .context("Invalid folder encoding")?,
    )?;
    Ok(settings.default_folder)
}
pub(crate) fn set_default_folder(root: &Path, folder: &str) -> Result<()> {
    let folder = prepare_folder(folder)?;
    crate::storage::private_directory(root)?;
    crate::storage::atomic_write(
        &root.join("storage-settings.json"),
        &serde_json::to_vec(&Preferences {
            default_folder: folder,
        })?,
    )
}
fn prepare_folder(folder: &str) -> Result<PathBuf> {
    validate_folder(folder)?;
    fs::create_dir_all(folder)?;
    let p = dunce::canonicalize(folder)?;
    ensure!(p.is_dir(), "Storage folder is not a directory");
    Ok(p)
}
pub(crate) fn create(root: &Path, id: &str, folder: Option<&str>) -> Result<(PathBuf, PathBuf)> {
    let default = default_folder(root)?;
    let folder =
        prepare_folder(folder.unwrap_or(default.to_str().context("Invalid default folder")?))?;
    let name = format!("pocket-chat-{}", uuid::Uuid::new_v4());
    let path = folder.join(name);
    fs::create_dir(&path)?;
    crate::storage::private_directory(&path)?;
    crate::storage::atomic_write(
        &path.join(".pocket-conversation.json"),
        &serde_json::to_vec(
            &json!({"schema":1,"conversationId":id,"root":dunce::canonicalize(root)?}),
        )?,
    )?;
    Ok((folder, path))
}
pub(crate) fn owned(root: &Path, id: &str, path: &Path) -> Result<Vec<PathBuf>> {
    physical(path)?;
    if !path.try_exists()? {
        return Ok(vec![]);
    }
    ensure!(path.is_dir(), "Conversation storage is not a directory");
    let marker: Value = serde_json::from_slice(&crate::storage::read_physical(
        &path.join(".pocket-conversation.json"),
        16384,
    )?)?;
    ensure!(
        marker["schema"] == 1
            && marker["conversationId"] == id
            && marker["root"] == json!(dunce::canonicalize(root)?),
        "Conversation storage ownership changed"
    );
    let mut files = Vec::new();
    for entry in fs::read_dir(path)? {
        let entry = entry?;
        let file = entry.path();
        physical(&file)?;
        ensure!(
            entry.file_type()?.is_file()
                && matches!(
                    entry.file_name().to_str(),
                    Some(".pocket-conversation.json" | "conversation.json")
                ),
            "Conversation folder contains unowned files"
        );
        files.push(file);
    }
    Ok(files)
}
pub(crate) fn export(root: &Path, id: &str, path: &Path, data: &Value) -> Result<()> {
    owned(root, id, path)?;
    ensure!(path.is_dir(), "Conversation storage folder is missing");
    let bytes = serde_json::to_vec_pretty(data)?;
    let target = path.join("conversation.json");
    if target.try_exists()? && crate::storage::read_physical(&target, 64 * 1024 * 1024)? == bytes {
        return Ok(());
    }
    crate::storage::atomic_write(&target, &bytes)
}
pub(crate) fn file_usage(path: &Path) -> Result<Usage> {
    physical(path)?;
    let meta = match fs::metadata(path) {
        Ok(m) => m,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Usage::zero()),
        Err(e) => return Err(e.into()),
    };
    ensure!(meta.is_file(), "Expected a regular storage file");
    #[cfg(unix)]
    let disk = {
        use std::os::unix::fs::MetadataExt;
        (meta.nlink() == 1).then_some(meta.blocks() * 512)
    };
    #[cfg(windows)]
    let disk = {
        use std::os::windows::{fs::OpenOptionsExt, io::AsRawHandle};
        use windows_sys::Win32::Storage::FileSystem::{
            FILE_STANDARD_INFO, FileStandardInfo, GetFileInformationByHandleEx,
        };
        let file = fs::OpenOptions::new()
            .read(true)
            .custom_flags(0x00200000)
            .open(path)?;
        crate::storage::verify_physical_file(path, &file)?;
        let mut info: FILE_STANDARD_INFO = unsafe { std::mem::zeroed() };
        let ok = unsafe {
            GetFileInformationByHandleEx(
                file.as_raw_handle() as _,
                FileStandardInfo,
                (&mut info as *mut FILE_STANDARD_INFO).cast(),
                std::mem::size_of::<FILE_STANDARD_INFO>() as u32,
            )
        };
        // Removing one hardlink does not reclaim the allocation.
        (ok != 0 && info.AllocationSize >= 0 && info.NumberOfLinks == 1)
            .then_some(info.AllocationSize as u64)
    };
    #[cfg(not(any(unix, windows)))]
    let disk = None;
    Ok(Usage {
        file_bytes: meta.len(),
        disk_bytes: disk,
    })
}
pub(crate) fn usage(files: &[PathBuf]) -> Result<Usage> {
    let mut total = Usage::zero();
    for p in files {
        total.add(file_usage(p)?);
    }
    Ok(total)
}
pub(crate) fn remove_owned(root: &Path, id: &str, path: &Path, removed: &mut Usage) -> Result<()> {
    let files = owned(root, id, path)?;
    // Keep the ownership marker until every material file has been removed. A
    // retry after interruption still proves ownership without recursive deletion.
    for p in files
        .iter()
        .filter(|p| p.file_name().and_then(|n| n.to_str()) != Some(".pocket-conversation.json"))
    {
        let size = file_usage(p)?;
        fs::remove_file(p)?;
        removed.add(size);
    }
    let marker = path.join(".pocket-conversation.json");
    if marker.try_exists()? {
        let size = file_usage(&marker)?;
        fs::remove_file(&marker)?;
        removed.add(size);
    }
    if path.try_exists()? {
        fs::remove_dir(path)?;
    }
    Ok(())
}
