//! Which agent to run. The helper writes `agent.json` into the home it gives this adapter.
use anyhow::{Context, Result, ensure};
use std::{
    collections::BTreeMap,
    path::{Path, PathBuf},
};

#[derive(Clone, Debug, Default, serde::Deserialize)]
pub struct AgentConfig {
    pub id: String,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
    #[serde(default)]
    pub env: BTreeMap<String, String>,
    /// Pocket's own tools for the agent (handing work to other agents), where the helper offers
    /// them: a program that speaks MCP on its standard streams, given to every session.
    #[serde(default)]
    pub collab: Option<Collab>,
    /// Why no agent can be started. The adapter still serves, so the reason reaches the phone.
    #[serde(skip)]
    pub problem: Option<String>,
}

#[derive(Clone, Debug, Default, serde::Deserialize)]
pub struct Collab {
    pub command: String,
    #[serde(default)]
    pub args: Vec<String>,
}

impl AgentConfig {
    pub fn path(home: &Path) -> PathBuf {
        std::env::var_os("POCKET_ACP_AGENT_CONFIG")
            .filter(|path| !path.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| home.join("agent.json"))
    }

    pub fn read(path: &Path) -> Result<Self> {
        let bytes =
            std::fs::read(path).with_context(|| format!("Cannot read {}", path.display()))?;
        let mut config: Self =
            serde_json::from_slice(bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(&bytes))
                .with_context(|| format!("Invalid agent configuration {}", path.display()))?;
        // The id becomes part of `userAgent`, which the Runtime Host splits at the slash.
        config.id = config
            .id
            .trim()
            .chars()
            .map(|c| if c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.') { c } else { '-' })
            .collect();
        ensure!(!config.id.is_empty(), "Agent configuration has no id");
        ensure!(!config.command.trim().is_empty(), "Agent configuration has no command");
        Ok(config)
    }

    pub fn load(home: &Path) -> Self {
        Self::read(&Self::path(home)).unwrap_or_else(|error| Self {
            id: "unconfigured".into(),
            name: "The agent".into(),
            problem: Some(format!("{error:#}")),
            ..Self::default()
        })
    }

    pub fn label(&self) -> &str {
        if self.name.trim().is_empty() { &self.id } else { self.name.trim() }
    }
}
