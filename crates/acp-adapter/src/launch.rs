//! Starting the agent: its executable found the way a shell would, its console hidden, its
//! standard streams ours.
use crate::config::AgentConfig;
use anyhow::{Context, Result, bail};
use std::{
    ffi::OsStr,
    path::{Path, PathBuf},
    process::Stdio,
    sync::{Arc, Mutex},
};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite};

/// An agent to talk to: a started process, or in tests the two ends of a pipe.
pub struct AgentIo {
    pub reader: Box<dyn AsyncRead + Send + Unpin>,
    pub writer: Box<dyn AsyncWrite + Send + Unpin>,
    pub child: Option<tokio::process::Child>,
    /// The end of what the agent wrote to its standard error, for saying why it stopped.
    pub stderr: Arc<Mutex<String>>,
}

impl AgentIo {
    pub fn new(
        reader: impl AsyncRead + Send + Unpin + 'static,
        writer: impl AsyncWrite + Send + Unpin + 'static,
    ) -> Self {
        Self { reader: Box::new(reader), writer: Box::new(writer), child: None, stderr: Arc::default() }
    }
}

pub trait Launch: Send + Sync {
    /// Called inside the runtime, each time an agent is needed and none is running.
    fn launch(&self) -> Result<AgentIo>;
}

pub struct ProcessLauncher {
    pub config: AgentConfig,
    pub home: PathBuf,
}

impl Launch for ProcessLauncher {
    fn launch(&self) -> Result<AgentIo> {
        let config = &self.config;
        if let Some(problem) = &config.problem {
            bail!("no agent is configured ({problem})");
        }
        let own = |name: &str| {
            config.env.iter().find(|(key, _)| key.eq_ignore_ascii_case(name)).map(|(_, v)| v.into())
        };
        let path = own("PATH").or_else(|| std::env::var_os("PATH"));
        let extensions = own("PATHEXT").or_else(|| std::env::var_os("PATHEXT"));
        let program = resolve(&config.command, path.as_deref(), extensions.as_deref(), &self.home)
            .with_context(|| format!("`{}` was not found on this computer", config.command))?;
        let mut command = tokio::process::Command::new(&program);
        command
            .args(&config.args)
            // This adapter's home is not the agent's: an agent that is itself Codex must not adopt it.
            .env_remove("CODEX_HOME")
            .envs(&config.env)
            .current_dir(&self.home)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        #[cfg(windows)]
        command.creation_flags(0x08000000);
        let mut child =
            command.spawn().with_context(|| format!("`{}` could not be run", program.display()))?;
        let reader = child.stdout.take().context("agent output unavailable")?;
        let writer = child.stdin.take().context("agent input unavailable")?;
        let stderr = Arc::new(Mutex::new(String::new()));
        if let Some(mut source) = child.stderr.take() {
            let tail = stderr.clone();
            tokio::spawn(async move {
                let mut buffer = [0u8; 4096];
                while let Ok(read) = source.read(&mut buffer).await {
                    if read == 0 {
                        break;
                    }
                    let mut tail = tail.lock().unwrap_or_else(|e| e.into_inner());
                    tail.push_str(&String::from_utf8_lossy(&buffer[..read]));
                    if tail.len() > 8192 {
                        let cut = (tail.len() - 4096..tail.len()).find(|i| tail.is_char_boundary(*i));
                        tail.drain(..cut.unwrap_or(0));
                    }
                }
            });
        }
        Ok(AgentIo { reader: Box::new(reader), writer: Box::new(writer), child: Some(child), stderr })
    }
}

/// The file a shell would run for `command`: a path as given, a bare name through `PATH`, and on
/// Windows either through `PATHEXT` (an npm shim is `name.cmd` beside a `name` no one can run).
pub fn resolve(
    command: &str,
    path: Option<&OsStr>,
    extensions: Option<&OsStr>,
    base: &Path,
) -> Option<PathBuf> {
    let extensions: Vec<String> = if cfg!(windows) {
        extensions
            .map(|value| value.to_string_lossy().into_owned())
            .filter(|value| !value.trim().is_empty())
            .unwrap_or_else(|| ".COM;.EXE;.BAT;.CMD".into())
            .split(';')
            .map(|ext| ext.trim().to_ascii_lowercase())
            .filter(|ext| ext.starts_with('.') && ext.len() > 1)
            .collect()
    } else {
        Vec::new()
    };
    resolve_with(command, path, &extensions, base)
}

fn resolve_with(
    command: &str,
    path: Option<&OsStr>,
    extensions: &[String],
    base: &Path,
) -> Option<PathBuf> {
    let command = command.trim();
    if command.is_empty() {
        return None;
    }
    let runnable = |file: &Path| -> Option<PathBuf> {
        if extensions.is_empty() {
            return file.is_file().then(|| file.to_path_buf());
        }
        let known = file.extension().is_some_and(|ext| {
            extensions.iter().any(|known| known[1..].eq_ignore_ascii_case(&ext.to_string_lossy()))
        });
        if known && file.is_file() {
            return Some(file.to_path_buf());
        }
        extensions.iter().find_map(|ext| {
            let mut name = file.as_os_str().to_owned();
            name.push(ext);
            Some(PathBuf::from(name)).filter(|candidate| candidate.is_file())
        })
    };
    let given = Path::new(command);
    if given.is_absolute() || command.contains(['/', '\\']) {
        return runnable(&base.join(given));
    }
    std::env::split_paths(path?)
        .filter(|directory| directory.is_absolute())
        .find_map(|directory| runnable(&directory.join(given)))
}

/// Ends every process this one starts when this one ends, however it ends: an agent started
/// through a shim is a grandchild, which killing the shim alone would leave running.
#[cfg(windows)]
pub fn bind_lifetime() -> Result<()> {
    use anyhow::ensure;
    use windows_sys::Win32::System::{JobObjects::*, Threading::GetCurrentProcess};
    unsafe {
        let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        ensure!(!job.is_null(), "Cannot create a process lifetime: {}", std::io::Error::last_os_error());
        let mut info: JOBOBJECT_EXTENDED_LIMIT_INFORMATION = std::mem::zeroed();
        info.BasicLimitInformation.LimitFlags =
            JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_BREAKAWAY_OK;
        ensure!(
            SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                &info as *const _ as _,
                std::mem::size_of_val(&info) as u32,
            ) != 0
                && AssignProcessToJobObject(job, GetCurrentProcess()) != 0,
            "Cannot bind a process lifetime: {}",
            std::io::Error::last_os_error()
        );
        // The handle is deliberately never closed: the system closes it with this process, and
        // that is what ends the job.
    }
    Ok(())
}

#[cfg(not(windows))]
pub fn bind_lifetime() -> Result<()> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn touch(path: &Path) {
        std::fs::write(path, b"").unwrap();
    }

    #[test]
    fn a_bare_name_is_found_through_path_and_its_shim_before_the_file_no_one_can_run() {
        let (first, second) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        touch(&second.path().join("agent"));
        touch(&second.path().join("agent.cmd"));
        let path = std::env::join_paths([first.path(), second.path()]).unwrap();
        let windows = [".exe".to_owned(), ".cmd".to_owned()];
        assert_eq!(
            resolve_with("agent", Some(&path), &windows, first.path()),
            Some(second.path().join("agent.cmd"))
        );
        assert_eq!(
            resolve_with("agent", Some(&path), &[], first.path()),
            Some(second.path().join("agent"))
        );
        touch(&first.path().join("agent.exe"));
        assert_eq!(
            resolve_with("agent", Some(&path), &windows, first.path()),
            Some(first.path().join("agent.exe"))
        );
        assert_eq!(resolve_with("missing", Some(&path), &windows, first.path()), None);
        assert_eq!(resolve_with("agent", None, &windows, first.path()), None);
    }

    #[test]
    fn a_path_is_taken_as_given_with_or_without_its_extension() {
        let dir = tempfile::tempdir().unwrap();
        let shim = dir.path().join("tool.cmd");
        touch(&shim);
        let windows = [".exe".to_owned(), ".cmd".to_owned()];
        let full = shim.to_string_lossy().into_owned();
        let shouted = [".EXE".to_owned(), ".CMD".to_owned()];
        assert_eq!(resolve_with(&full, None, &shouted, dir.path()), Some(shim.clone()));
        let bare = dir.path().join("tool").to_string_lossy().into_owned();
        assert_eq!(resolve_with(&bare, None, &windows, dir.path()), Some(shim.clone()));
        assert_eq!(resolve_with("./tool.cmd", None, &[], dir.path()), Some(dir.path().join("./tool.cmd")));
        assert_eq!(resolve_with(&format!("{full}.missing"), None, &windows, dir.path()), None);
    }
}
