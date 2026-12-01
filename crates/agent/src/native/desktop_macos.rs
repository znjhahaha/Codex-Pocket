//! Source-evidenced Unix endpoints; live follower compatibility is still verified
//! by the existing versioned initialize/owner/snapshot protocol before any write.
use super::*;
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::fd::AsFd;

pub(super) async fn connect() -> Result<(NamedPipeClient, NativeProcess, String, PathBuf)> {
    connect_expected(None).await
}

// Probe-only binding is an additional constraint, never a production fallback.
pub(super) async fn connect_expected(expected: Option<&NativeProcess>) -> Result<(NamedPipeClient, NativeProcess, String, PathBuf)> {
    let explicit=std::env::var_os("POCKET_CODEX_IPC_SOCKET");
    let home=match std::env::var_os("CODEX_HOME") {
        Some(home)=>PathBuf::from(home),
        None=>pocket_core::macos::home()?.join(".codex"),
    };
    let ipc=home.join("ipc");
    let canonical=match ipc.canonicalize() {
        Ok(path)=>Some(path),
        Err(e) if e.kind()==std::io::ErrorKind::NotFound=>None,
        Err(e)=>return Err(e.into()),
    };
    let temporary=std::env::temp_dir();
    let uid=unsafe{libc::getuid()};
    ensure!(uid==unsafe{libc::geteuid()},"macos_desktop_uid_changed");
    let paths=pocket_core::codex_ipc::endpoints(
        home.to_str().context("macos_desktop_directory_encoding")?,
        canonical.as_deref().map(|p|p.to_str().context("macos_desktop_directory_encoding")).transpose()?,
        temporary.to_str().context("macos_desktop_directory_encoding")?,uid,
        explicit.as_deref().map(|p|p.to_str().context("macos_desktop_socket_encoding")).transpose()?)?;
    for endpoint in paths {
        let path=PathBuf::from(&endpoint.path);
        let metadata=match std::fs::symlink_metadata(&path) {
            Ok(m)=>m,
            Err(e) if explicit.is_none() && e.kind()==std::io::ErrorKind::NotFound=>continue,
            Err(e)=>return Err(e.into()),
        };
        ensure!(metadata.file_type().is_socket() && metadata.uid()==uid,"macos_desktop_socket_untrusted");
        if explicit.is_none() && !endpoint.legacy {
            private_directory(&ipc,uid)?;
            if let Some(target)=endpoint.alias_target {
                let alias=path.parent().context("macos_desktop_alias_invalid")?;
                private_directory(alias.parent().context("macos_desktop_alias_invalid")?,uid)?;
                ensure!(std::fs::read_link(alias)?==PathBuf::from(target),"macos_desktop_alias_changed");
            }
        }
        let pipe=match NamedPipeClient::connect(&path).await {
            Ok(p)=>p,
            Err(e) if explicit.is_none() && matches!(e.kind(),std::io::ErrorKind::NotFound|std::io::ErrorKind::ConnectionRefused)=>continue,
            Err(e)=>return Err(e.into()),
        };
        // Never fall back after an authentication failure or send an initialize
        // frame to an arbitrary same-user service.
        let identity=pocket_core::native_process::macos::socket_peer(pipe.as_fd())?;
        ensure!(expected.is_none_or(|p|p==&identity),"macos_desktop_probe_peer_mismatch");
        let (identity,version,cli)=tokio::task::spawn_blocking(move||->Result<_>{
            let app=pocket_core::macos::codex_app()?;
            let (actual,image)=pocket_core::native_process::macos::inspect(identity.pid)?;
            ensure!(actual==identity && image.canonicalize()?==app.executable,"macos_desktop_peer_mismatch");
            Ok((identity,app.version,app.cli))
        }).await??;
        let after=std::fs::symlink_metadata(&path)?;
        ensure!(after.dev()==metadata.dev() && after.ino()==metadata.ino()
            && pocket_core::native_process::macos::socket_peer(pipe.as_fd())?==identity,"macos_desktop_peer_changed");
        return Ok((pipe,identity,version,cli))
    }
    bail!("macos_desktop_protocol_unverified: no observed desktop endpoint is listening")
}

fn private_directory(path:&Path,uid:u32)->Result<()> {
    let m=std::fs::symlink_metadata(path)?;
    ensure!(m.is_dir() && !m.is_symlink() && m.uid()==uid && m.mode()&0o077==0,"macos_desktop_directory_untrusted");
    Ok(())
}
