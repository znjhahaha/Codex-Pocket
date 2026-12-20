//! Looks like a Codex app-server to the Pocket helper and drives an Agent Client Protocol
//! agent underneath: one Pocket thread is one ACP session.
pub mod acp;
mod adapter;
pub mod config;
pub mod diff;
pub mod digest;
pub mod launch;
pub mod schema;
mod server;
mod state;
pub mod store;
mod turn;

pub use adapter::{Adapter, Options, RpcError};
pub use config::{AgentConfig, Collab};
pub use launch::{AgentIo, Launch, ProcessLauncher};
pub use server::serve;

pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// The largest frame the Runtime Host accepts from a native; a longer one ends the connection.
pub const MAX_FRAME: usize = 4 * 1024 * 1024;
