# Agent marks

One SVG per coding agent, named by the agent's id in `crates/agent/src/agents.rs`. Each is the agent's own mark as the
Agent Client Protocol registry publishes it (`https://cdn.agentclientprotocol.com/registry/v1/latest/<id>.svg`), in one
colour. They are their makers' marks and are shown only to say whose a conversation is.

`python scripts/build-agent-marks.py` (needs `pip install svgelements`) fits each to the 24-unit icon grid and writes
`android/app/src/main/java/dev/codexpocket/app/ui/AgentMarkArt.kt`. A new agent gets a mark by adding its file here and
running the script; an agent with no file is drawn as a terminal.
