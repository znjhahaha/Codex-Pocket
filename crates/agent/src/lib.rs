pub mod access;
pub mod agents;
pub mod assistant;
pub mod attachments;
pub mod auth;
pub mod broker;
#[path = "../../bridge/src/capabilities.rs"]
pub mod capabilities;
pub mod config;
pub mod connection;
pub mod chunks;
mod cli_daemon;
pub mod context_usage;
pub mod error;
pub mod extensions;
pub mod local;
pub mod installation;
pub mod remote;
mod mcp_consent;
pub mod media;
pub mod message_edit;
pub mod native;
mod native_history_compat;
pub mod history_catalog;
pub mod runtime_catalog;
#[path = "../../bridge/src/permission_policy.rs"]
pub mod permission_policy;
pub mod permissions;
pub mod preview;
pub mod questions;
pub mod push;
pub mod p2p;
pub mod session;
#[path = "../../bridge/src/settings.rs"]
pub mod settings;
pub mod storage;
pub mod startup_diagnostics;
pub mod transport;
pub mod workspace;

pub mod quota;
pub mod usage_stats;
pub mod native_usage;
pub mod upstream_versions;
pub mod handoff;
pub mod managed_runtime;
pub mod assistant_executor;
pub mod assistant_product;
