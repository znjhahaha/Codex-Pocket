//! Why opening or installing Pocket did not finish.
//!
//! The manager used to say only that something had gone wrong: the reason went to a console no one could see, so a
//! person had nothing to act on and nothing to send. A failure now carries the step it happened in, is written to
//! `setup.log` beside the exported diagnostics, and is put into words that name the step, a code and the first line
//! of what stopped it. Nothing here changes what the installer does; it only makes the outcome legible.

use crate::process::CommandFailure;
use anyhow::Result;
use std::{io::{Read, Seek, SeekFrom, Write}, path::{Path, PathBuf}};

/// The step a failure belongs to. Attach it with `.context(Stage::…)` where the step is called.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Stage {
    /// Reading and verifying what the installer carries.
    Payload,
    /// First installation: the installer script creates this computer's identity and background.
    InitialActivation,
    /// Reading the installation already on this computer.
    Installation,
    /// Copying and verifying the new version beside the installed one.
    StageUpdate,
    /// Handing the staged version to the background to switch to.
    DispatchUpdate,
    /// Pointing "run after sign-in" at the new version.
    LoginEntry,
    /// Opening the management window.
    OpenWindow,
}
impl Stage {
    pub fn code(self) -> &'static str {
        match self {
            Stage::Payload => "payload",
            Stage::InitialActivation => "initial_activation",
            Stage::Installation => "installation",
            Stage::StageUpdate => "stage_update",
            Stage::DispatchUpdate => "dispatch_update",
            Stage::LoginEntry => "login_entry",
            Stage::OpenWindow => "open_window",
        }
    }
}
impl std::fmt::Display for Stage {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { write!(f, "Setup step {}", self.code()) }
}

/// How the installer script ended when it did not finish.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScriptFailure { pub code: &'static str, pub exit_code: Option<i32>, pub line: String }
impl std::fmt::Display for ScriptFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Installer script did not finish ({}, exit {:?}): {}", self.code, self.exit_code, self.line)
    }
}
impl std::error::Error for ScriptFailure {}

/// What this computer's Windows PowerShell says about itself, asked only after the script failed to explain why.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ScriptHost { pub answered: bool, pub language_mode: String, pub machine_policy: String, pub user_policy: String }
impl ScriptHost {
    /// The three lines printed by [`HOST_PROBE`].
    pub fn parse(output: &[u8]) -> Self {
        let text = String::from_utf8_lossy(output);
        let mut lines = text.lines().map(str::trim).filter(|line| !line.is_empty());
        let mut next = || lines.next().unwrap_or_default().to_owned();
        let host = ScriptHost { answered: true, language_mode: next(), machine_policy: next(), user_policy: next() };
        if host.language_mode.is_empty() { ScriptHost::default() } else { host }
    }
}
/// Prints the language mode and the two policy scopes a command-line `-ExecutionPolicy Bypass` cannot override.
pub const HOST_PROBE: &str = "$ExecutionContext.SessionState.LanguageMode;Get-ExecutionPolicy -Scope MachinePolicy;Get-ExecutionPolicy -Scope UserPolicy";

/// The script could not even be started.
pub fn script_not_started(error: &std::io::Error) -> ScriptFailure {
    let code = match error.kind() {
        std::io::ErrorKind::NotFound => "script_host_missing",
        std::io::ErrorKind::PermissionDenied => "script_blocked",
        _ => "script_not_started",
    };
    ScriptFailure { code, exit_code: error.raw_os_error(), line: one_line(&error.to_string()) }
}

/// The script was started and ended with something other than success.
///
/// `left` is what the script wrote for Setup (`POCKET_SETUP_FAILURE`): nothing at all when it never ran, `started`
/// when it ran but ended without an error of its own, and `failed` followed by the error when one stopped it.
/// `host` is asked only when the script never ran.
pub fn script_failure(exit_code: Option<i32>, left: Option<&str>, host: impl FnOnce() -> ScriptHost) -> ScriptFailure {
    let failure = |code, line: &str| ScriptFailure { code, exit_code, line: one_line(line) };
    match left.map(str::trim) {
        Some(text) if text.starts_with("failed") => {
            let message = text.trim_start_matches("failed").trim();
            let code = if message.contains("ConstrainedLanguage") || message.contains("language mode") { "language_mode" } else { "script_error" };
            failure(code, message.lines().next().unwrap_or_default())
        }
        Some(_) => failure("script_stopped", "The installer script ended without reporting an error."),
        None => {
            let host = host();
            if !host.answered { return failure("script_blocked", "Windows PowerShell did not answer."); }
            let refuses = |policy: &str| matches!(policy, "Restricted" | "AllSigned");
            if refuses(&host.machine_policy) || refuses(&host.user_policy) {
                failure("script_policy", &format!("Execution policy set by policy: machine {}, user {}.", host.machine_policy, host.user_policy))
            } else if host.language_mode != "FullLanguage" {
                failure("language_mode", &format!("PowerShell language mode is {}.", host.language_mode))
            } else {
                failure("script_not_run", "The installer script did not run.")
            }
        }
    }
}

/// A failure as it is said and recorded.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure { pub stage: Option<Stage>, pub code: String, pub exit_code: Option<i32>, pub detail: Option<String> }

/// Reads the step, the code and the first line of the cause out of an error and the context attached to it.
pub fn classify(error: &anyhow::Error) -> Failure {
    let stage = error.downcast_ref::<Stage>().copied();
    if let Some(script) = error.downcast_ref::<ScriptFailure>() {
        return Failure { stage, code: script.code.into(), exit_code: script.exit_code, detail: Some(script.line.clone()).filter(|line| !line.is_empty()) };
    }
    if let Some(command) = error.downcast_ref::<CommandFailure>() {
        return Failure { stage, code: command.code.into(), exit_code: command.exit_code, detail: None };
    }
    let cause = one_line(&error.root_cause().to_string());
    Failure { stage, code: stage.map(Stage::code).unwrap_or("unexpected").into(), exit_code: None, detail: Some(cause).filter(|line| !line.is_empty()) }
}

/// What happened, in the reader's words. The code and the detail follow it in the dialog; this is the sentence.
pub fn sentence(failure: &Failure) -> &'static str {
    match failure.code.as_str() {
        "script_blocked" | "script_not_started" | "script_not_run" => "安装脚本没能运行：Windows PowerShell 可能被安全软件（如 360、火绒、电脑管家）或系统策略拦截了。请允许 Codex Pocket 后重试。",
        "script_host_missing" => "这台电脑上找不到 Windows PowerShell，安装脚本无法运行。",
        "script_policy" => "系统策略禁止运行安装脚本（PowerShell 执行策略）。这通常由公司或学校统一设置，需要管理员放行。",
        "language_mode" => "这台电脑的 PowerShell 处于受限语言模式，安装脚本无法运行。这通常由公司或学校的安全策略设置。",
        "control_timeout" => "这一步等了很久也没有完成。电脑较忙或安全软件正在检查时会这样，稍后重试通常就好。",
        _ => match failure.stage {
            Some(Stage::Payload) => "安装包里的文件没有通过校验，可能下载不完整。请重新下载安装包再试。",
            Some(Stage::InitialActivation) => "初始化这台电脑上的 Pocket 时出错，安装没有完成。",
            Some(Stage::Installation) => "读取这台电脑上已有的 Pocket 时出错。",
            Some(Stage::StageUpdate) => "准备新版本的文件时出错，现有版本没有改动。",
            Some(Stage::DispatchUpdate) => "新版本已准备好，但没能交给后台完成更新。现有版本仍在运行。",
            Some(Stage::LoginEntry) => "更新已安排，但“登录后自动运行”没有指向新版本。可在 Pocket 的设置里重新核验。",
            Some(Stage::OpenWindow) => "Pocket 的管理窗口没能按预期打开。如果窗口已经出现，可以在其中的“更新与修复”查看状态。",
            None => "打开或安装 Pocket 时出现问题。",
        },
    }
}

/// The whole text of the dialog. With a log, cancelling opens its folder; without one the installer is run again.
pub fn dialog_text(failure: &Failure, logged: bool) -> String {
    let mut text = format!("{}\n\n原因代码：{}", sentence(failure), failure.code);
    if failure.stage.is_some_and(|stage| stage.code() != failure.code) { text.push_str(&format!(" · {}", failure.stage.unwrap().code())); }
    if let Some(code) = failure.exit_code { text.push_str(&format!(" · 退出码 {code}")); }
    if let Some(detail) = &failure.detail { text.push_str(&format!("\n详细信息：{detail}")); }
    text.push_str(if logged {
        "\n\n点“重试”再试一次。点“取消”会打开保存了详细记录的文件夹；反馈问题时请附上其中的 setup.log。"
    } else {
        "\n\n点“重试”再试一次，或重新运行下载的安装包。"
    });
    text
}

const LOG_LIMIT: u64 = 256 * 1024;
/// Appends the failure to `setup.log` in `directory` and returns the file. The log keeps its newest half when it
/// grows past its limit. It is an ordinary file in an ordinary folder: writing it must not depend on anything the
/// installation itself may have failed at.
pub fn record(directory: &Path, version: &str, now: u64, failure: &Failure, error: &anyhow::Error) -> Result<PathBuf> {
    std::fs::create_dir_all(directory)?;
    let path = directory.join("setup.log");
    if std::fs::metadata(&path).map(|meta| meta.len() > LOG_LIMIT).unwrap_or(false) {
        let mut file = std::fs::File::open(&path)?;
        file.seek(SeekFrom::End(-((LOG_LIMIT / 2) as i64)))?;
        let mut tail = Vec::new();
        file.read_to_end(&mut tail)?;
        // Start at an entry, not in the middle of one.
        let from = tail.windows(2).position(|pair| pair == b"\n[").map(|at| at + 1).unwrap_or(0);
        std::fs::write(&path, &tail[from..])?;
    }
    let mut file = std::fs::OpenOptions::new().create(true).append(true).open(&path)?;
    writeln!(file, "[{}] Codex Pocket {} setup did not finish", utc(now), version)?;
    writeln!(file, "stage: {}  code: {}  exit: {}", failure.stage.map(Stage::code).unwrap_or("-"), failure.code,
        failure.exit_code.map(|code| code.to_string()).unwrap_or_else(|| "-".into()))?;
    if let Some(detail) = &failure.detail { writeln!(file, "detail: {detail}")?; }
    writeln!(file, "error: {error:#}")?;
    writeln!(file)?;
    Ok(path)
}

/// One line of at most 200 characters, for a dialog and a log header.
fn one_line(text: &str) -> String {
    let line = text.lines().map(str::trim).find(|line| !line.is_empty()).unwrap_or_default();
    let joined = line.split_whitespace().collect::<Vec<_>>().join(" ");
    if joined.chars().count() <= 200 { joined } else { joined.chars().take(199).chain(Some('…')).collect() }
}

/// Seconds since 1970 as `2026-12-13 07:04:05Z`.
fn utc(seconds: u64) -> String {
    let (days, rest) = (seconds / 86_400, seconds % 86_400);
    // Civil date from a day count (Howard Hinnant's algorithm).
    let z = days as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let (day, month) = (doy - (153 * mp + 2) / 5 + 1, if mp < 10 { mp + 3 } else { mp - 9 });
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02} {:02}:{:02}:{:02}Z", rest / 3600, rest % 3600 / 60, rest % 60)
}

#[cfg(test)]
mod tests {
    use super::*;
    use anyhow::Context;

    fn asked(host: ScriptHost) -> impl FnOnce() -> ScriptHost { move || host }
    fn full() -> ScriptHost { ScriptHost { answered: true, language_mode: "FullLanguage".into(), machine_policy: "Undefined".into(), user_policy: "Undefined".into() } }

    #[test]
    fn a_script_that_stopped_on_an_error_says_its_first_line() {
        let failure = script_failure(Some(1), Some("failed\nIdentity ACL requires current-user owner.\nat <ScriptBlock>, windows-install.ps1: line 77"), || panic!("the host is asked only when the script never ran"));
        assert_eq!(failure, ScriptFailure { code: "script_error", exit_code: Some(1), line: "Identity ACL requires current-user owner.".into() });
        let limited = script_failure(Some(1), Some("failed\nCannot invoke method. Method invocation is supported only on core types in this language mode."), || panic!());
        assert_eq!(limited.code, "language_mode");
    }

    #[test]
    fn a_script_that_ran_and_left_no_error_is_not_blamed_on_the_computer() {
        let failure = script_failure(Some(3), Some("started"), || panic!("it ran: nothing about the host explains this"));
        assert_eq!((failure.code, failure.exit_code), ("script_stopped", Some(3)));
    }

    #[test]
    fn a_script_that_never_ran_is_explained_by_what_the_host_says() {
        assert_eq!(script_failure(Some(1), None, asked(ScriptHost::default())).code, "script_blocked");
        assert_eq!(script_failure(Some(1), None, asked(ScriptHost { machine_policy: "AllSigned".into(), ..full() })).code, "script_policy");
        assert_eq!(script_failure(Some(1), None, asked(ScriptHost { user_policy: "Restricted".into(), ..full() })).code, "script_policy");
        assert_eq!(script_failure(Some(1), None, asked(ScriptHost { language_mode: "ConstrainedLanguage".into(), ..full() })).code, "language_mode");
        // A policy that allows scripts (or none) and a full language leave only "it did not run": something else stopped it.
        assert_eq!(script_failure(None, None, asked(ScriptHost { machine_policy: "RemoteSigned".into(), ..full() })).code, "script_not_run");
    }

    #[test]
    fn the_host_probe_is_read_line_by_line_and_silence_is_not_an_answer() {
        assert_eq!(ScriptHost::parse(b"FullLanguage\r\nUndefined\r\nRestricted\r\n"), ScriptHost { user_policy: "Restricted".into(), ..full() });
        assert_eq!(ScriptHost::parse(b"\r\n"), ScriptHost::default());
        assert!(!ScriptHost::parse(b"").answered);
    }

    #[test]
    fn a_script_that_could_not_be_started_names_why() {
        assert_eq!(script_not_started(&std::io::Error::from(std::io::ErrorKind::NotFound)).code, "script_host_missing");
        assert_eq!(script_not_started(&std::io::Error::from(std::io::ErrorKind::PermissionDenied)).code, "script_blocked");
        assert_eq!(script_not_started(&std::io::Error::other("x")).code, "script_not_started");
    }

    #[test]
    fn the_step_and_the_cause_are_read_from_the_error_and_its_context() {
        let script = anyhow::Error::new(ScriptFailure { code: "script_policy", exit_code: Some(1), line: "Execution policy set by policy.".into() }).context(Stage::InitialActivation);
        assert_eq!(classify(&script), Failure { stage: Some(Stage::InitialActivation), code: "script_policy".into(), exit_code: Some(1), detail: Some("Execution policy set by policy.".into()) });
        let timeout = anyhow::Error::new(CommandFailure { code: "control_timeout", exit_code: None }).context("Cannot migrate Pocket login entry").context(Stage::LoginEntry);
        assert_eq!(classify(&timeout), Failure { stage: Some(Stage::LoginEntry), code: "control_timeout".into(), exit_code: None, detail: None });
        let plain: anyhow::Error = Err::<(), _>(anyhow::anyhow!("Signed policy differs\nsecond line")).context("Verify payload").context(Stage::Payload).unwrap_err();
        assert_eq!(classify(&plain), Failure { stage: Some(Stage::Payload), code: "payload".into(), exit_code: None, detail: Some("Signed policy differs".into()) });
        assert_eq!(classify(&anyhow::anyhow!("boom")), Failure { stage: None, code: "unexpected".into(), exit_code: None, detail: Some("boom".into()) });
    }

    #[test]
    fn the_dialog_names_the_step_the_code_and_where_the_record_is() {
        let failure = Failure { stage: Some(Stage::InitialActivation), code: "script_error".into(), exit_code: Some(1), detail: Some("Identity ACL requires current-user owner.".into()) };
        let text = dialog_text(&failure, true);
        assert!(text.starts_with("初始化这台电脑上的 Pocket 时出错，安装没有完成。"));
        assert!(text.contains("原因代码：script_error · initial_activation · 退出码 1"));
        assert!(text.contains("详细信息：Identity ACL requires current-user owner."));
        assert!(text.contains("setup.log"));
        // A step whose code is the step itself is not said twice, and without a record nothing points at one.
        let bare = dialog_text(&Failure { stage: Some(Stage::OpenWindow), code: "open_window".into(), exit_code: None, detail: None }, false);
        assert!(bare.contains("原因代码：open_window\n"));
        assert!(!bare.contains("setup.log") && bare.contains("重新运行下载的安装包"));
        // Every code that has words of its own gets them whatever the step.
        for code in ["script_blocked", "script_host_missing", "script_policy", "language_mode", "control_timeout"] {
            let words = sentence(&Failure { stage: Some(Stage::InitialActivation), code: code.into(), exit_code: None, detail: None });
            assert_ne!(words, sentence(&Failure { stage: Some(Stage::InitialActivation), code: "script_error".into(), exit_code: None, detail: None }), "{code}");
        }
    }

    #[test]
    fn the_record_is_appended_and_keeps_its_newest_half_when_it_grows_long() {
        let directory = tempfile::tempdir().unwrap();
        let failure = Failure { stage: Some(Stage::StageUpdate), code: "stage_update".into(), exit_code: None, detail: Some("disk full".into()) };
        let error = anyhow::anyhow!("disk full").context("Copy payload").context(Stage::StageUpdate);
        let path = record(&directory.path().join("made-on-demand"), "1.0.9", 1_797_145_445, &failure, &error).unwrap();
        let text = std::fs::read_to_string(&path).unwrap();
        assert!(text.starts_with("[2026-12-13 "), "{text}");
        assert!(text.contains("Codex Pocket 1.0.9 setup did not finish\nstage: stage_update  code: stage_update  exit: -\ndetail: disk full\nerror: Setup step stage_update: Copy payload: disk full\n"), "{text}");
        record(path.parent().unwrap(), "1.0.9", 1_797_145_446, &failure, &error).unwrap();
        assert_eq!(std::fs::read_to_string(&path).unwrap().matches("setup did not finish").count(), 2);
        // Past the limit only whole, recent entries are kept.
        let mut long = String::new();
        while long.len() as u64 <= LOG_LIMIT { long.push_str("[2026-01-01 00:00:00Z] old entry\nerror: x\n\n"); }
        std::fs::write(&path, &long).unwrap();
        record(path.parent().unwrap(), "1.0.9", 1_797_145_447, &failure, &error).unwrap();
        let kept = std::fs::read_to_string(&path).unwrap();
        assert!((kept.len() as u64) < LOG_LIMIT && kept.starts_with("[2026-01-01"), "{}", &kept[..40]);
        assert!(kept.trim_end().ends_with("error: Setup step stage_update: Copy payload: disk full"));
    }

    #[test]
    fn dates_are_civil_dates() {
        assert_eq!(utc(0), "1970-01-01 00:00:00Z");
        assert_eq!(utc(951_782_400), "2000-02-29 00:00:00Z");
        assert_eq!(utc(1_797_145_445), "2026-12-13 07:04:05Z");
    }
}
