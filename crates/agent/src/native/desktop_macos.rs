//! The follower protocol is private. No endpoint is guessed and no CLI thread
//! substitutes for a desktop conversation when this gate is unavailable.
use super::*;
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::fd::AsFd;

pub(super) async fn connect() -> Result<(NamedPipeClient, NativeProcess, String, PathBuf)> {
    let path = std::env::var_os("POCKET_CODEX_IPC_SOCKET").map(PathBuf::from)
        .context("macos_desktop_protocol_unverified: configure an observed Codex follower socket")?;
    ensure!(path.is_absolute(), "macos_desktop_socket_invalid");
    let metadata = std::fs::symlink_metadata(&path)?;
    ensure!(metadata.file_type().is_socket() && metadata.uid() == unsafe { libc::geteuid() }, "macos_desktop_socket_untrusted");
    let pipe = NamedPipeClient::connect(&path).await?;
    let identity = pocket_core::native_process::macos::socket_peer(pipe.as_fd())?;
    let (identity, version, cli) = tokio::task::spawn_blocking(move || -> Result<_> {
        let app = pocket_core::macos::codex_app()?;
        let (actual, image) = pocket_core::native_process::macos::inspect(identity.pid)?;
        ensure!(actual == identity && image.canonicalize()? == app.executable, "macos_desktop_peer_mismatch");
        Ok((identity, app.version, app.cli))
    }).await??;
    // The same connected socket is used for the existing versioned initialize,
    // owner discovery and rollout/profile binding before a write is possible.
    ensure!(pocket_core::native_process::macos::socket_peer(pipe.as_fd())? == identity,
        "macos_desktop_peer_changed");
    Ok((pipe, identity, version, cli))
}
