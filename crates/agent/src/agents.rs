//! Coding agents other than Codex. Each speaks ACP and is run by `pocket-acp-adapter`, which a
//! Runtime Host starts in the agent's own home the way it starts Codex. What is run is decided
//! here, from this computer's programs and its own `agents.json`: never from a phone.
use crate::storage;
use anyhow::{Context, Result, ensure};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::BTreeMap,
    ffi::{OsStr, OsString},
    path::{Path, PathBuf},
};

/// Declared by a connection in `hello.params.capabilities`: without it nothing of an agent is said.
pub const CAPABILITY: &str = "agents.v1";
const CUSTOM_FILE: &str = "agents.json";
const CUSTOM_LIMIT: usize = 32;

struct Known {
    id: &'static str,
    name: &'static str,
    programs: &'static [&'static str],
    args: &'static [&'static str],
}
/// How each agent is started in ACP mode, as the ACP registry
/// (cdn.agentclientprotocol.com/registry/v1/latest/registry.json, read 2026-12-20) starts it.
/// A later program is another name of the same one.
const KNOWN: &[Known] = &[
    Known { id: "claude", name: "Claude Code", programs: &["claude-agent-acp", "claude-code-acp"], args: &[] },
    Known { id: "gemini", name: "Gemini CLI", programs: &["gemini"], args: &["--acp"] },
    Known { id: "opencode", name: "OpenCode", programs: &["opencode"], args: &["acp"] },
    Known { id: "qwen", name: "Qwen Code", programs: &["qwen"], args: &["--acp"] },
    Known { id: "copilot", name: "GitHub Copilot", programs: &["copilot"], args: &["--acp", "--stdio"] },
    Known { id: "cursor", name: "Cursor Agent", programs: &["cursor-agent"], args: &["acp"] },
    Known { id: "goose", name: "Goose", programs: &["goose"], args: &["acp"] },
    Known { id: "kiro", name: "Kiro", programs: &["kiro-cli"], args: &["acp"] },
    Known { id: "antigravity", name: "Antigravity", programs: &["agy", "antigravity"], args: &["acp"] },
    Known { id: "kimi", name: "Kimi", programs: &["kimi"], args: &["acp"] },
    Known { id: "cline", name: "Cline", programs: &["cline"], args: &["--acp"] },
    Known { id: "auggie", name: "Auggie", programs: &["auggie"], args: &["--acp"] },
    Known { id: "amp", name: "Amp", programs: &["amp-acp"], args: &[] },
    Known { id: "droid", name: "Factory Droid", programs: &["droid"], args: &["exec", "--output-format", "acp-daemon"] },
    Known { id: "grok", name: "Grok Build", programs: &["grok"], args: &["agent", "stdio"] },
    Known { id: "junie", name: "Junie", programs: &["junie"], args: &["--acp=true"] },
    Known { id: "kilo", name: "Kilo", programs: &["kilo", "kilocode"], args: &["acp"] },
    Known { id: "codebuddy", name: "CodeBuddy Code", programs: &["codebuddy"], args: &["--acp"] },
    Known { id: "qoder", name: "Qoder CLI", programs: &["qodercli"], args: &["--acp"] },
    Known { id: "vibe", name: "Mistral Vibe", programs: &["vibe-acp"], args: &[] },
    Known { id: "devin", name: "Devin", programs: &["devin"], args: &["acp"] },
    Known { id: "duo", name: "GitLab Duo", programs: &["duo"], args: &["acp"] },
    Known { id: "pi", name: "pi", programs: &["pi-acp"], args: &[] },
];

/// One agent of the catalogue. `command` is where it was found, absent when it is not installed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Agent {
    pub id: String,
    pub name: String,
    pub command: Option<PathBuf>,
    pub args: Vec<String>,
    pub env: BTreeMap<String, String>,
}
impl Agent {
    /// What `agent.json` tells the adapter to run.
    pub fn launch(&self) -> Option<Value> {
        let command = self.command.as_ref()?.to_str()?;
        Some(json!({"id":self.id,"name":self.name,"command":command,"args":self.args,"env":self.env}))
    }
}

struct Definition {
    id: String,
    name: String,
    programs: Vec<String>,
    args: Vec<String>,
    env: BTreeMap<String, String>,
}

/// An id is also the name of the agent's home, so it is nothing a file system reads otherwise.
pub fn valid_id(id: &str) -> bool {
    let device = matches!(id, "con" | "prn" | "aux" | "nul")
        || (id.len() == 4 && (id.starts_with("com") || id.starts_with("lpt")) && id.as_bytes()[3].is_ascii_digit());
    (1..=32).contains(&id.len())
        && id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
        && id != "codex"
        && !device
}
fn plain(text: &str, limit: usize) -> bool {
    !text.is_empty() && text.len() <= limit && !text.chars().any(char::is_control)
}

#[derive(Deserialize)]
struct Custom {
    id: String,
    #[serde(default)]
    name: Option<String>,
    command: String,
    #[serde(default)]
    args: Vec<String>,
    #[serde(default)]
    env: BTreeMap<String, String>,
}
/// The agents a person added in `agents.json`. An entry that is not exactly an agent is left
/// out by itself; one that names a built-in agent replaces how that agent is started.
fn custom(bytes: &[u8]) -> Vec<Definition> {
    let bytes = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]).unwrap_or(bytes);
    let Ok(entries) = serde_json::from_slice::<Vec<Value>>(bytes) else { return Vec::new() };
    let mut found: Vec<Definition> = Vec::new();
    for entry in entries {
        let Ok(entry) = serde_json::from_value::<Custom>(entry) else { continue };
        let name = entry.name.unwrap_or_else(|| entry.id.clone());
        let path = Path::new(&entry.command);
        let valid = valid_id(&entry.id)
            && plain(name.trim(), 64)
            && plain(&entry.command, 1024)
            && (path.is_absolute() || path.components().count() == 1)
            && entry.args.len() <= 64
            && entry.args.iter().all(|arg| arg.len() <= 4096 && !arg.contains('\0'))
            && entry.env.len() <= 64
            && entry.env.iter().all(|(key, value)| {
                key.len() <= 128
                    && key.bytes().next().is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
                    && key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
                    && value.len() <= 8192
                    && !value.contains('\0')
            });
        if !valid || found.iter().any(|known| known.id == entry.id) || found.len() >= CUSTOM_LIMIT {
            continue;
        }
        found.push(Definition { id: entry.id, name: name.trim().into(), programs: vec![entry.command], args: entry.args, env: entry.env });
    }
    found
}

/// Where programs are looked for. No program is started to find one.
pub struct Search {
    directories: Vec<PathBuf>,
    /// The endings a name may be completed with; empty where a program is its bare name.
    extensions: Vec<String>,
}
impl Search {
    /// This process's `PATH`, then the places package managers install to: a helper started at
    /// login does not always inherit the `PATH` of a terminal.
    pub fn current() -> Self {
        let home = std::env::var_os("USERPROFILE").or_else(|| std::env::var_os("HOME")).map(PathBuf::from);
        let mut extra = Vec::new();
        let under = |base: Option<OsString>, parts: &[&str]| base.map(|base| parts.iter().fold(PathBuf::from(base), |path, part| path.join(part)));
        if cfg!(windows) {
            extra.extend(under(std::env::var_os("APPDATA"), &["npm"]));
            extra.extend(under(std::env::var_os("LOCALAPPDATA"), &["pnpm"]));
            extra.extend(under(std::env::var_os("LOCALAPPDATA"), &["Microsoft", "WinGet", "Links"]));
        } else {
            extra.extend(["/opt/homebrew/bin", "/usr/local/bin"].map(PathBuf::from));
        }
        if let Some(home) = home {
            for parts in [&[".local", "bin"][..], &[".bun", "bin"], &[".cargo", "bin"], &[".npm-global", "bin"], &[".opencode", "bin"], &["scoop", "shims"]] {
                extra.push(parts.iter().fold(home.clone(), |path, part| path.join(part)));
            }
        }
        Self::new(std::env::var_os("PATH").as_deref(), cfg!(windows).then(|| std::env::var("PATHEXT").unwrap_or_default()).as_deref(), &extra)
    }
    /// `pathext` is Windows' `PATHEXT`; `None` where a program is found under its bare name.
    pub fn new(path: Option<&OsStr>, pathext: Option<&str>, extra: &[PathBuf]) -> Self {
        let mut directories: Vec<PathBuf> = Vec::new();
        for directory in path.into_iter().flat_map(std::env::split_paths).chain(extra.iter().cloned()) {
            if directory.is_absolute() && !directories.contains(&directory) {
                directories.push(directory);
            }
        }
        // Of what `PATHEXT` lists, only these are started as programs.
        let runnable = [".com", ".exe", ".bat", ".cmd"];
        let extensions = pathext.map(|listed| {
            let mut found: Vec<String> = listed.split(';').map(|ext| ext.trim().to_ascii_lowercase())
                .filter(|ext| runnable.contains(&ext.as_str())).collect();
            found.dedup();
            if found.is_empty() { runnable.map(str::to_owned).to_vec() } else { found }
        }).unwrap_or_default();
        Self { directories, extensions }
    }
    /// The absolute path of a program named by itself, or of the absolute path given.
    pub fn find(&self, command: &str) -> Option<PathBuf> {
        let path = Path::new(command);
        if path.is_absolute() {
            return self.completed(path);
        }
        if command.is_empty() || path.components().count() != 1 {
            return None;
        }
        self.directories.iter().find_map(|directory| self.completed(&directory.join(command)))
    }
    fn completed(&self, base: &Path) -> Option<PathBuf> {
        let named = base.extension().and_then(OsStr::to_str)
            .is_some_and(|ext| self.extensions.iter().any(|known| known[1..].eq_ignore_ascii_case(ext)));
        if self.extensions.is_empty() || named {
            return program(base).then(|| base.to_owned());
        }
        self.extensions.iter().find_map(|ext| {
            let mut name = base.as_os_str().to_owned();
            name.push(ext);
            let candidate = PathBuf::from(name);
            program(&candidate).then_some(candidate)
        })
    }
}
fn program(path: &Path) -> bool {
    let Ok(metadata) = std::fs::metadata(path) else { return false };
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        metadata.is_file() && metadata.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    metadata.is_file()
}

/// Every agent this computer could run, the built-in ones first, each with where it was found.
pub fn catalogue(state: &Path, search: &Search) -> Vec<Agent> {
    let mut definitions: Vec<Definition> = KNOWN.iter().map(|known| Definition {
        id: known.id.into(),
        name: known.name.into(),
        programs: known.programs.iter().map(|program| (*program).into()).collect(),
        args: known.args.iter().map(|arg| (*arg).into()).collect(),
        env: BTreeMap::new(),
    }).collect();
    let file = state.join(CUSTOM_FILE);
    if file.is_file() && let Ok(bytes) = storage::read_physical(&file, 256 * 1024) {
        for added in custom(&bytes) {
            match definitions.iter_mut().find(|known| known.id == added.id) {
                Some(known) => *known = added,
                None => definitions.push(added),
            }
        }
    }
    definitions.into_iter().map(|definition| Agent {
        command: definition.programs.iter().find_map(|program| search.find(program)),
        id: definition.id,
        name: definition.name,
        args: definition.args,
        env: definition.env,
    }).collect()
}

pub fn home(state: &Path, id: &str) -> PathBuf {
    state.join("agents").join(id)
}
/// Pocket's own tools for an agent: this helper's program, speaking MCP for the conversation
/// that asks (`collab_mcp`). The adapter gives it to every session it opens.
fn collab(state: &Path) -> Option<Value> {
    let program = std::env::current_exe().ok()?;
    Some(json!({"command":program.to_str()?,"args":["collab-mcp","--state",state.to_str()?]}))
}
/// The agent's own home, holding what the adapter is to run before anything is started in it.
pub fn prepare_home(state: &Path, agent: &Agent) -> Result<PathBuf> {
    ensure!(valid_id(&agent.id), "Invalid agent identity");
    let mut launch = agent.launch().context("Agent is not installed")?;
    if let Some(collab) = collab(state) {
        launch["collab"] = collab;
    }
    let launch = serde_json::to_vec_pretty(&launch)?;
    let home = home(state, &agent.id);
    storage::private_directory(&state.join("agents"))?;
    storage::private_directory(&home)?;
    let file = home.join("agent.json");
    if std::fs::read(&file).ok().as_deref() != Some(launch.as_slice()) {
        storage::atomic_write(&file, &launch)?;
    }
    Ok(home)
}
/// The homes agents have been started in, with the name each was started under: where a
/// helper that starts again looks for the Hosts that kept running.
pub fn homes(state: &Path) -> Vec<(String, String, PathBuf)> {
    let Ok(entries) = std::fs::read_dir(state.join("agents")) else { return Vec::new() };
    let mut found: Vec<_> = entries.flatten().filter_map(|entry| {
        let id = entry.file_name().into_string().ok().filter(|id| valid_id(id))?;
        let home = entry.path();
        let launch: Value = serde_json::from_slice(&storage::read_physical(&home.join("agent.json"), 256 * 1024).ok()?).ok()?;
        (launch["id"] == id.as_str()).then(|| (id.clone(), launch["name"].as_str().filter(|name| plain(name, 64)).unwrap_or(&id).to_owned(), home))
    }).collect();
    found.sort();
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shim(directory: &Path, name: &str) -> PathBuf {
        let path = directory.join(if cfg!(windows) { format!("{name}.cmd") } else { name.to_owned() });
        std::fs::write(&path, "exit 0\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        path
    }
    fn search(directories: &[&Path]) -> Search {
        let path = std::env::join_paths(directories).unwrap();
        Search::new(Some(&path), cfg!(windows).then_some(".COM;.EXE;.BAT;.CMD;.VBS;.JS"), &[])
    }
    fn found<'a>(agents: &'a [Agent], id: &str) -> &'a Agent {
        agents.iter().find(|agent| agent.id == id).unwrap()
    }

    #[test]
    fn an_agent_is_found_on_the_path_by_its_own_program_and_started_in_acp_mode() {
        let dir = tempfile::tempdir().unwrap();
        let (first, second) = (dir.path().join("first"), dir.path().join("second"));
        for directory in [&first, &second] { std::fs::create_dir(directory).unwrap(); }
        let gemini = shim(&second, "gemini");
        let older = shim(&second, "claude-code-acp");
        // What a package manager leaves beside a shim is not a program.
        std::fs::write(first.join("opencode.ps1"), "").unwrap();
        std::fs::create_dir(first.join(if cfg!(windows) { "goose.cmd" } else { "goose" })).unwrap();
        let agents = catalogue(dir.path(), &search(&[&first, &second]));
        assert_eq!(agents.iter().map(|agent| agent.id.as_str()).collect::<Vec<_>>(),
            ["claude", "gemini", "opencode", "qwen", "copilot", "cursor", "goose", "kiro", "antigravity", "kimi", "cline", "auggie",
             "amp", "droid", "grok", "junie", "kilo", "codebuddy", "qoder", "vibe", "devin", "duo", "pi"]);
        assert_eq!(found(&agents, "gemini").command.as_deref(), Some(gemini.as_path()));
        assert_eq!(found(&agents, "gemini").args, ["--acp"]);
        assert_eq!(found(&agents, "gemini").name, "Gemini CLI");
        assert_eq!(found(&agents, "claude").command.as_deref(), Some(older.as_path()), "the earlier name of the adapter is still an installation");
        assert_eq!(found(&agents, "copilot").args, ["--acp", "--stdio"]);
        assert_eq!(found(&agents, "kiro").args, ["acp"]);
        for absent in ["opencode", "goose", "qwen", "auggie"] {
            assert_eq!(found(&agents, absent).command, None, "{absent}");
            assert!(found(&agents, absent).launch().is_none());
        }
        // The current name wins over the older one, and the first directory over a later one.
        let current = shim(&first, "claude-agent-acp");
        shim(&second, "claude-agent-acp");
        let agents = catalogue(dir.path(), &search(&[&first, &second]));
        assert_eq!(found(&agents, "claude").command.as_deref(), Some(current.as_path()));
        assert_eq!(found(&agents, "claude").launch().unwrap(),
            json!({"id":"claude","name":"Claude Code","command":current.to_str().unwrap(),"args":[],"env":{}}));
    }

    #[test]
    fn a_search_takes_only_absolute_directories_and_whole_names() {
        let dir = tempfile::tempdir().unwrap();
        let program = shim(dir.path(), "tool");
        let path = std::env::join_paths([Path::new("relative"), dir.path(), dir.path()]).unwrap();
        let search = Search::new(Some(&path), cfg!(windows).then_some(""), &[]);
        assert_eq!(search.directories, [dir.path()]);
        assert_eq!(search.find("tool").as_deref(), Some(program.as_path()));
        assert_eq!(search.find(program.to_str().unwrap()).as_deref(), Some(program.as_path()));
        assert_eq!(search.find(dir.path().join("tool").to_str().unwrap()).as_deref(), Some(program.as_path()));
        for refused in ["", "missing", "sub/tool", "../tool", "./tool"] {
            assert_eq!(search.find(refused), None, "{refused}");
        }
        assert_eq!(Search::new(None, None, &[dir.path().to_owned()]).directories, [dir.path()]);
    }

    #[test]
    fn a_persons_own_agents_are_validated_one_by_one() {
        let dir = tempfile::tempdir().unwrap();
        let program = shim(dir.path(), "mine");
        let replaced = shim(dir.path(), "my-gemini");
        let mut entries = vec![
            json!({"id":"mine","name":" My Agent ","command":program,"args":["acp","--fast"],"env":{"MINE_HOME":"x"},"note":"kept"}),
            json!({"id":"by-name","command":"mine"}),
            json!({"id":"gemini","name":"Gemini (mine)","command":replaced,"args":["serve"]}),
            json!({"id":"mine","command":"mine"}),
            json!({"id":"absent","command":"not-installed-anywhere"}),
        ];
        let refused = [
            json!({"id":"codex","command":"mine"}),
            json!({"id":"Mine","command":"mine"}),
            json!({"id":"a_b","command":"mine"}),
            json!({"id":"","command":"mine"}),
            json!({"id":"x".repeat(33),"command":"mine"}),
            json!({"id":"nul","command":"mine"}),
            json!({"id":"com1","command":"mine"}),
            json!({"id":"../up","command":"mine"}),
            json!({"id":"no-command"}),
            json!({"id":"empty-command","command":""}),
            json!({"id":"relative","command":"bin/mine"}),
            json!({"id":"blank-name","name":"  ","command":"mine"}),
            json!({"id":"control","name":"a\nb","command":"mine"}),
            json!({"id":"bad-args","command":"mine","args":"acp"}),
            json!({"id":"bad-env","command":"mine","env":{"1X":"y"}}),
            json!({"id":"bad-env-value","command":"mine","env":{"X":1}}),
            json!("mine"),
        ];
        entries.extend(refused.iter().cloned());
        let mut bytes = vec![0xEF, 0xBB, 0xBF];
        bytes.extend(serde_json::to_vec(&entries).unwrap());
        std::fs::write(dir.path().join("agents.json"), bytes).unwrap();
        let agents = catalogue(dir.path(), &search(&[dir.path()]));
        assert_eq!(agents.len(), KNOWN.len() + 3);
        assert_eq!(found(&agents, "mine"), &Agent { id: "mine".into(), name: "My Agent".into(), command: Some(program.clone()),
            args: vec!["acp".into(), "--fast".into()], env: BTreeMap::from([("MINE_HOME".into(), "x".into())]) });
        assert_eq!(found(&agents, "by-name").command.as_deref(), Some(program.as_path()));
        assert_eq!(found(&agents, "by-name").name, "by-name");
        assert_eq!(found(&agents, "absent").command, None);
        let gemini = found(&agents, "gemini");
        assert_eq!((gemini.name.as_str(), gemini.command.as_deref(), gemini.args.as_slice()), ("Gemini (mine)", Some(replaced.as_path()), &["serve".to_owned()][..]));
        assert_eq!(agents.iter().position(|agent| agent.id == "gemini"), Some(1), "a replaced agent keeps its place");
        for entry in &refused {
            if let Some(id) = entry["id"].as_str().filter(|id| !["mine"].contains(id)) {
                assert!(!agents.iter().any(|agent| agent.id == id), "{id}");
            }
        }
        // A file that is not a list adds nothing and takes nothing away.
        std::fs::write(dir.path().join("agents.json"), b"{\"id\":\"mine\"}").unwrap();
        assert_eq!(catalogue(dir.path(), &search(&[dir.path()])).len(), KNOWN.len());
        assert!(custom(&serde_json::to_vec(&(0..40).map(|i| json!({"id":format!("a{i}"),"command":"mine"})).collect::<Vec<_>>()).unwrap()).len() == CUSTOM_LIMIT);
    }

    #[test]
    fn an_agents_home_says_what_to_run_before_anything_starts_in_it() {
        let dir = tempfile::tempdir().unwrap();
        let program = shim(dir.path(), "opencode");
        let agents = catalogue(dir.path(), &search(&[dir.path()]));
        let agent = found(&agents, "opencode");
        let home = prepare_home(dir.path(), agent).unwrap();
        assert_eq!(home, dir.path().join("agents").join("opencode"));
        let written = || serde_json::from_slice::<Value>(&std::fs::read(home.join("agent.json")).unwrap()).unwrap();
        let mut launch = written();
        let collab = launch.as_object_mut().unwrap().remove("collab").unwrap();
        assert_eq!(launch, json!({"id":"opencode","name":"OpenCode","command":program.to_str().unwrap(),"args":["acp"],"env":{}}));
        // The adapter is told how to reach this helper's own tools for the agent.
        assert_eq!(collab["args"], json!(["collab-mcp", "--state", dir.path().to_str().unwrap()]));
        assert!(std::path::Path::new(collab["command"].as_str().unwrap()).is_absolute());
        assert_eq!(std::fs::read_dir(&home).unwrap().count(), 1, "nothing of Codex is put in an agent's home");
        let before = std::fs::metadata(home.join("agent.json")).unwrap().modified().unwrap();
        prepare_home(dir.path(), agent).unwrap();
        assert_eq!(std::fs::metadata(home.join("agent.json")).unwrap().modified().unwrap(), before, "an unchanged launch is not rewritten");
        let moved = Agent { args: vec!["acp".into(), "--verbose".into()], ..agent.clone() };
        prepare_home(dir.path(), &moved).unwrap();
        assert_eq!(written()["args"], json!(["acp", "--verbose"]));
        assert!(prepare_home(dir.path(), found(&agents, "goose")).is_err(), "an agent that is not installed has no home made for it");
        assert!(prepare_home(dir.path(), &Agent { id: "codex".into(), ..agent.clone() }).is_err());
        std::fs::create_dir(dir.path().join("agents").join("stray")).unwrap();
        std::fs::create_dir(dir.path().join("agents").join("Not-An-Id")).unwrap();
        assert_eq!(homes(dir.path()), [("opencode".to_owned(), "OpenCode".to_owned(), home)]);
        assert!(homes(&dir.path().join("nowhere")).is_empty());
    }

    #[test]
    fn ids_are_safe_directory_names() {
        for id in ["claude", "a", "my-agent-2", &"x".repeat(32)] { assert!(valid_id(id), "{id}"); }
        for id in ["", "codex", "Claude", "a b", "a/b", "a.b", "con", "lpt9", "com0", &"x".repeat(33)] { assert!(!valid_id(id), "{id}"); }
        assert!(valid_id("command") && valid_id("com") && valid_id("coma"));
        assert!(KNOWN.iter().all(|known| valid_id(known.id) && !known.programs.is_empty()));
    }
}
