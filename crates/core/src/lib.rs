//! Shared primitives. Storage, clocks, native writes and transport belong to the caller.
pub mod directory;
pub mod journal;
pub mod ledger;
pub mod native_process;
pub mod admission;
pub mod codex_ipc;
#[cfg(windows)]
pub mod windows_file;
#[cfg(target_os = "macos")]
pub mod macos;
