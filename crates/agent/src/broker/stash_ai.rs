use super::*;
use anyhow::ensure;
use std::path::Path;

pub(super) const CAPABILITY: &str = "stash/ai";
const MAX_TEXT: usize = 64 * 1024;
const MAX_IMAGES: usize = 8;
const MAX_REPLY: u64 = 256 * 1024;
const TIMEOUT: Duration = Duration::from_secs(150);
pub(super) static RUNNING: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(2);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Action {
    Clarify,
    Polish,
    Title,
}

#[derive(Debug, PartialEq, Eq)]
pub(super) struct Request {
    pub action: Action,
    pub text: String,
    pub images: Vec<String>,
    pub model: Option<String>,
    pub runtime: Option<String>,
}

pub(super) fn parse(p: &Value) -> Result<Request> {
    let object = p.as_object().context("Invalid stash request")?;
    ensure!(
        object.keys().all(|k| matches!(k.as_str(), "action" | "text" | "images" | "model" | "runtimeId")),
        "Unknown stash request field"
    );
    let action = match p["action"].as_str() {
        Some("clarify") => Action::Clarify,
        Some("polish") => Action::Polish,
        Some("title") => Action::Title,
        _ => anyhow::bail!("Unknown stash action"),
    };
    let text = p["text"].as_str().context("Missing stash text")?;
    ensure!(!text.trim().is_empty() && text.len() <= MAX_TEXT, "Stash text is empty or too long");
    let images = match p.get("images") {
        None | Some(Value::Null) => Vec::new(),
        Some(Value::Array(items)) => {
            ensure!(items.len() <= MAX_IMAGES, "Too many stash images");
            items.iter().map(|item| item.as_str().filter(|s| !s.is_empty() && s.len() <= 64)
                .map(str::to_owned).context("Invalid stash image")).collect::<Result<_>>()?
        }
        Some(_) => anyhow::bail!("Invalid stash images"),
    };
    let optional = |key: &str| -> Result<Option<String>> {
        match p.get(key) {
            None | Some(Value::Null) => Ok(None),
            Some(Value::String(s)) => {
                ensure!(!s.is_empty() && s.len() <= 256 && !s.starts_with('-') && !s.chars().any(char::is_control),
                    "Invalid stash {key}");
                Ok(Some(s.clone()))
            }
            Some(_) => anyhow::bail!("Invalid stash {key}"),
        }
    };
    Ok(Request { action, text: text.to_owned(), images, model: optional("model")?, runtime: optional("runtimeId")? })
}

pub(super) fn prompt(action: Action, text: &str, images: usize) -> String {
    let task = match action {
        Action::Clarify => "把下面这条随手记整理成一份清楚的需求说明：写明要做什么、为什么、怎样算做完。保留原文的全部信息，不要编造原文没有的事实。原文里形如 ![...](...) 的图片标记必须一字不差地保留在合适的位置。只输出整理后的 Markdown 正文，不要前言和解释。",
        Action::Polish => "只做校对：改正错别字、标点和明显的语病。不要扩写，不要删减，不要改变意思和结构。Markdown 格式和 ![...](...) 图片标记原样保留。只输出校对后的全文，不要解释。",
        Action::Title => "给下面这条便签起一个标题，不超过 20 个字，用便签本身的语言。只输出标题这一行，不要引号和标点结尾。",
    };
    let pictures = if images > 0 { format!("\n便签附带了 {images} 张图片，可以参考它们的内容。") } else { String::new() };
    format!("{task}\n不要运行命令，不要读写文件，直接回答。{pictures}\n<note>\n{text}\n</note>\n")
}

impl Broker {
    pub(super) async fn stash_ai(&self, device: &str, p: &Value) -> Result<Value> {
        let request = parse(p).map_err(|e| classify(e, Code::InvalidParams))?;
        let images = {
            let state = self.state.lock().await;
            let mut input = json!({"input": request.images.iter()
                .map(|id| json!({"type":"pocketImage","attachmentId":id})).collect::<Vec<_>>()});
            attachments::translate(&mut input, device, &state.attachments).map_err(|e| classify(e, Code::InvalidParams))?;
            input["input"].as_array().into_iter().flatten()
                .filter_map(|item| item["path"].as_str().map(PathBuf::from)).collect::<Vec<_>>()
        };
        let home = self.stash_home(request.runtime.as_deref()).await?;
        let profile = tokio::task::spawn_blocking(move || crate::managed_runtime::discovery::for_cli_home(&home)).await?
            .map_err(|e| classify(e.context("电脑上没有找到可用的 Codex CLI"), Code::RuntimeUnavailable))?;
        let _running = RUNNING.try_acquire().map_err(|_| classify(anyhow::anyhow!("电脑正在处理其他便签，请稍后再试"), Code::OperationInProgress))?;
        let scratch = tempfile::Builder::new().prefix("pocket-stash-").tempdir()?;
        let text = run(profile.native_binary(), profile.config_home(), scratch.path(), &request, &images).await?;
        Ok(json!({"text": text}))
    }

    pub(super) async fn stash_home(&self, runtime: Option<&str>) -> Result<PathBuf> {
        if let Some(id) = runtime {
            let state = self.state.lock().await;
            let r = state.runtimes.get(id).ok_or_else(|| classify(
                anyhow::anyhow!("所选 Codex 运行时不可用，请重新选择"), Code::RuntimeUnavailable,
            ))?;
            if r.role.is_auxiliary() || r.role.assistant_private() {
                return Err(classify(anyhow::anyhow!("所选运行时不能用于便签"), Code::Rejected));
            }
            if r.role.agent().is_some() {
                return Err(classify(anyhow::anyhow!("An agent's home is not a Codex profile"), Code::Unsupported));
            }
            return Ok(r.config_home.clone());
        }
        self.config.codex_homes.first().cloned()
            .ok_or_else(|| classify(anyhow::anyhow!("电脑上没有配置 Codex"), Code::RuntimeUnavailable))
    }
}

#[cfg(test)]
pub(super) fn arguments(scratch: &Path, request: &Request, images: &[PathBuf]) -> Vec<std::ffi::OsString> {
    cli_arguments(scratch, scratch, request.model.as_deref(), None, images)
}

/// One read-only, ephemeral `codex exec` that answers into `reply.md`. The prompt is never on the command line.
/// `cwd` is where it stands (the scratch directory itself, unless it has a project to read); its answer and its
/// errors are always written to `scratch`.
pub(super) fn cli_arguments(cwd: &Path, scratch: &Path, model: Option<&str>, effort: Option<&str>, images: &[PathBuf]) -> Vec<std::ffi::OsString> {
    let mut args: Vec<std::ffi::OsString> = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never"]
        .into_iter().map(Into::into).collect();
    args.push("--cd".into());
    args.push(cwd.into());
    args.push("--output-last-message".into());
    args.push(scratch.join("reply.md").into());
    if let Some(model) = model {
        args.push("--model".into());
        args.push(model.into());
    }
    // A word from a fixed list (the caller checks it): not valid TOML by itself, so Codex takes it as the string.
    if let Some(effort) = effort {
        args.push("-c".into());
        args.push(format!("model_reasoning_effort={effort}").into());
    }
    // `--image=` keeps each path bound to its own flag; the prompt itself arrives on stdin.
    for image in images {
        let mut flag = std::ffi::OsString::from("--image=");
        flag.push(image);
        args.push(flag);
    }
    args
}

async fn run(binary: &Path, home: &Path, scratch: &Path, request: &Request, images: &[PathBuf]) -> Result<String> {
    run_prompt(binary, home, scratch, scratch, TIMEOUT, request.model.as_deref(), None, images, prompt(request.action, &request.text, images.len())).await
}

#[allow(clippy::too_many_arguments)]
pub(super) async fn run_prompt(binary: &Path, home: &Path, cwd: &Path, scratch: &Path, limit: Duration, model: Option<&str>, effort: Option<&str>, images: &[PathBuf], prompt: String) -> Result<String> {
    use tokio::io::AsyncWriteExt;
    let errors = std::fs::File::create(scratch.join("stderr.txt"))?;
    let mut command = tokio::process::Command::new(binary);
    command.args(cli_arguments(cwd, scratch, model, effort, images)).current_dir(cwd)
        .env("CODEX_HOME", home).env_remove("CODEX_CLI_PATH")
        .stdin(std::process::Stdio::piped()).stdout(std::process::Stdio::null()).stderr(errors)
        .kill_on_drop(true);
    #[cfg(windows)]
    command.creation_flags(0x08000000);
    let mut child = command.spawn().map_err(|e| classify(anyhow::Error::new(e).context("无法启动 Codex CLI"), Code::RuntimeUnavailable))?;
    let status = match tokio::time::timeout(limit, async {
        let mut stdin = child.stdin.take().context("Codex CLI stdin unavailable")?;
        stdin.write_all(prompt.as_bytes()).await?;
        stdin.shutdown().await?;
        drop(stdin);
        Ok::<_, anyhow::Error>(child.wait().await?)
    }).await {
        Ok(status) => status?,
        Err(_) => {
            let _ = child.kill().await;
            return Err(classify(anyhow::anyhow!("电脑上的 Codex 超过 {} 秒没有回复", limit.as_secs()), Code::RequestTimeout));
        }
    };
    if !status.success() {
        let detail = std::fs::read_to_string(scratch.join("stderr.txt")).unwrap_or_default();
        let tail: String = detail.lines().filter(|l| !l.trim().is_empty()).last().unwrap_or("").chars().take(300).collect();
        return Err(classify(anyhow::anyhow!("电脑上的 Codex 没有完成：{}", if tail.is_empty() { status.to_string() } else { tail }), Code::Unknown));
    }
    let reply = scratch.join("reply.md");
    ensure!(std::fs::metadata(&reply).map(|m| m.len() <= MAX_REPLY).unwrap_or(false), "模型没有返回内容");
    let text = std::fs::read_to_string(reply)?.trim().to_owned();
    ensure!(!text.is_empty(), "模型没有返回内容");
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stash_request_accepts_only_known_fields_and_actions() {
        let ok = parse(&json!({"action":"polish","text":"你好","images":["a"],"model":"gpt-6-luna","runtimeId":"r"})).unwrap();
        assert_eq!(ok, Request { action: Action::Polish, text: "你好".into(), images: vec!["a".into()], model: Some("gpt-6-luna".into()), runtime: Some("r".into()) });
        assert!(parse(&json!({"action":"polish","text":"x","tools":true})).is_err());
        assert!(parse(&json!({"action":"search","text":"x"})).is_err());
        assert!(parse(&json!({"action":"title","text":"   "})).is_err());
        assert!(parse(&json!({"action":"title","text":"x","model":"--dangerously-bypass-approvals-and-sandbox"})).is_err());
        assert!(parse(&json!({"action":"title","text":"x","images":vec!["a";9]})).is_err());
    }

    #[test]
    fn stash_command_is_ephemeral_read_only_and_keeps_the_prompt_off_the_command_line() {
        let request = parse(&json!({"action":"clarify","text":"秘密内容","model":"m"})).unwrap();
        let args = arguments(Path::new("/tmp/s"), &request, &[PathBuf::from("/tmp/a.png")]);
        let args: Vec<String> = args.iter().map(|a| a.to_string_lossy().into_owned()).collect();
        assert!(args.windows(2).any(|w| w == ["--sandbox", "read-only"]));
        assert!(args.contains(&"--ephemeral".to_owned()));
        assert!(args.contains(&"--image=/tmp/a.png".to_owned()));
        assert!(args.iter().all(|a| !a.contains("秘密")));
        assert_eq!(args.last().unwrap(), "--image=/tmp/a.png");
    }

    #[test]
    fn stash_prompt_wraps_the_note_and_mentions_images() {
        let text = prompt(Action::Clarify, "![图](1/a.png) 修一下", 1);
        assert!(text.contains("<note>\n![图](1/a.png) 修一下\n</note>"));
        assert!(text.contains("1 张图片"));
        assert!(!prompt(Action::Title, "x", 0).contains("图片，可以"));
    }

    #[tokio::test]
    async fn stash_entry_advertises_capability_and_checks_device_and_params() {
        let (_dir, b) = super::super::tests::fixture().await;
        assert!(b.hello().await["capabilities"].as_array().unwrap().contains(&json!(CAPABILITY)));
        let error = b.request("absent", CAPABILITY, json!({"action":"title","text":"x"})).await.unwrap_err();
        assert_eq!(crate::error::code(&error), Code::Revoked);
        let error = b.request("phone", CAPABILITY, json!({"action":"title","text":"x","cwd":"/other"})).await.unwrap_err();
        assert_eq!(crate::error::code(&error), Code::InvalidParams);
    }

    #[tokio::test]
    async fn stash_entry_rejects_foreign_expired_and_unknown_images_before_cli_discovery() {
        let (dir, b) = super::super::tests::fixture().await;
        for (id, owner, expires) in [("foreign", "other-phone", u64::MAX), ("expired", "phone", 0)] {
            b.state.lock().await.attachments.insert(id.into(), Attachment {
                owner: owner.into(), path: dir.path().join("image.png"), expires,
            });
        }
        for id in ["foreign", "expired", "missing"] {
            let error = b.request("phone", CAPABILITY, json!({"action":"polish","text":"x","images":[id]})).await.unwrap_err();
            assert_eq!(crate::error::code(&error), Code::InvalidParams, "{id}");
        }
    }

    #[tokio::test]
    async fn stash_explicit_runtime_never_falls_back_to_another_account() {
        let (_dir, b) = super::super::tests::fixture().await;
        let error = b.stash_home(Some("missing-runtime")).await.unwrap_err();
        assert_eq!(crate::error::code(&error), Code::RuntimeUnavailable);
    }

    #[tokio::test]
    async fn stash_private_or_auxiliary_runtime_does_not_authorize_the_default_account() {
        let (_dir, b) = super::super::tests::fixture().await;
        let _peer = super::super::tests::peer(&b, "r", "cli").await;
        for role in [native::NativeRole::DesktopAuxiliary,
            native::NativeRole::ManagedHost { generation: "private".into(), reconciliation_required: false }] {
            b.state.lock().await.runtimes.get_mut("r").unwrap().role = role;
            let error = b.stash_home(Some("r")).await.unwrap_err();
            assert_eq!(crate::error::code(&error), Code::Rejected);
        }
    }

    #[tokio::test]
    async fn stash_retains_selected_account_and_default_without_a_selection() {
        let (dir, b) = super::super::tests::fixture().await;
        assert_eq!(b.stash_home(None).await.unwrap(), dir.path());
        let _peer = super::super::tests::peer(&b, "r", "cli").await;
        let selected = dir.path().join("selected-home");
        b.state.lock().await.runtimes.get_mut("r").unwrap().config_home = selected.clone();
        assert_eq!(b.stash_home(Some("r")).await.unwrap(), selected);
    }

    #[test]
    fn stash_request_enforces_byte_limits_and_optional_types() {
        for action in ["clarify", "polish", "title"] {
            assert!(parse(&json!({"action":action,"text":"x".repeat(MAX_TEXT),"images":null,"model":null,"runtimeId":null})).is_ok());
        }
        for text in ["x".repeat(MAX_TEXT + 1), "中".repeat(MAX_TEXT / 3 + 1)] {
            assert!(parse(&json!({"action":"title","text":text})).is_err());
        }
        for field in ["model", "runtimeId"] {
            for value in [json!(false), json!(""), json!("-flag"), json!("a\nb"), json!("x".repeat(257))] {
                let mut params = json!({"action":"title","text":"x"});
                params[field] = value;
                assert!(parse(&params).is_err(), "{field}");
            }
        }
        for images in [json!([null]), json!([""]), json!(["x".repeat(65)]), json!({})] {
            assert!(parse(&json!({"action":"title","text":"x","images":images})).is_err());
        }
    }

    // An isolated executable exercises the real process, pipe and file contracts.
    // It never discovers a real Codex install, opens credentials or calls a model.
    fn fake_cli() -> &'static Path {
        static FIXTURE: std::sync::OnceLock<(tempfile::TempDir, PathBuf)> = std::sync::OnceLock::new();
        &FIXTURE.get_or_init(|| {
            let dir = tempfile::tempdir().unwrap();
            let source = dir.path().join("fake_stash_cli.rs");
            let binary = dir.path().join(format!("fake-stash-cli{}", std::env::consts::EXE_SUFFIX));
            std::fs::write(&source, r#"
use std::{env, fs, io::{self, Read}, thread, time::Duration};
fn main() {
    let args: Vec<_> = env::args().skip(1).collect();
    fs::write("args.txt", args.join("\n")).unwrap();
    fs::write("home.txt", env::var("CODEX_HOME").unwrap()).unwrap();
    assert!(env::var_os("CODEX_CLI_PATH").is_none());
    let mode = fs::read_to_string("mode.txt").unwrap_or_default();
    fs::write("pid.txt", std::process::id().to_string()).unwrap();
    if mode == "blocked-input" { thread::sleep(Duration::from_secs(30)); return; }
    let mut input = String::new();
    io::stdin().read_to_string(&mut input).unwrap();
    fs::write("prompt.txt", input).unwrap();
    if mode == "blocked-exit" {
        fs::write("waiting.txt", "ready").unwrap();
        thread::sleep(Duration::from_secs(30)); return;
    }
    if mode == "fail" { eprintln!("fixture-private-diagnostic"); std::process::exit(7); }
    let output = &args[args.iter().position(|a| a == "--output-last-message").unwrap() + 1];
    match mode.as_str() {
        "missing" => {},
        "empty" => fs::write(output, " \n ").unwrap(),
        "oversize" => fs::write(output, vec![b'x'; 256 * 1024 + 1]).unwrap(),
        "invalid-utf8" => fs::write(output, [255]).unwrap(),
        _ => fs::write(output, "  校对完毕\n").unwrap(),
    }
}
"#).unwrap();
            let output = std::process::Command::new("rustc")
                .arg("--edition=2024").arg(&source).arg("-o").arg(&binary).output().unwrap();
            assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
            (dir, binary)
        }).1
    }

    #[tokio::test]
    async fn stash_process_passes_profile_images_model_and_stdin_without_shell_parsing() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("selected home");
        std::fs::create_dir(&home).unwrap();
        let request = parse(&json!({"action":"polish","text":"--flag\n便签 $(command)","model":"provider/model"})).unwrap();
        let image = dir.path().join("图片 with space.png");
        let text = run(fake_cli(), &home, dir.path(), &request, &[image.clone()]).await.unwrap();
        assert_eq!(text, "校对完毕");
        assert_eq!(std::fs::read_to_string(dir.path().join("home.txt")).unwrap(), home.to_str().unwrap());
        assert_eq!(std::fs::read_to_string(dir.path().join("prompt.txt")).unwrap(), prompt(Action::Polish, &request.text, 1));
        let args = std::fs::read_to_string(dir.path().join("args.txt")).unwrap();
        assert!(args.contains("--model\nprovider/model\n"));
        assert!(args.contains(&format!("--image={}", image.display())));
        assert!(!args.contains(&request.text));
        let default = parse(&json!({"action":"title","text":"x"})).unwrap();
        assert!(!arguments(dir.path(), &default, &[]).iter().any(|a| a == "--model"));
    }

    #[tokio::test]
    async fn stash_process_rejects_failed_empty_missing_oversized_and_invalid_replies() {
        let binary = fake_cli();
        let request = parse(&json!({"action":"title","text":"x"})).unwrap();
        for mode in ["fail", "missing", "empty", "oversize", "invalid-utf8"] {
            let dir = tempfile::tempdir().unwrap();
            std::fs::write(dir.path().join("mode.txt"), mode).unwrap();
            let error = run(binary, dir.path(), dir.path(), &request, &[]).await.unwrap_err();
            let wire = crate::session::reply(json!("test"), Err(error));
            assert_eq!(wire["error"]["code"], "unknown", "{mode}");
            assert!(!wire.to_string().contains("fixture-private-diagnostic"));
        }
        let dir = tempfile::tempdir().unwrap();
        let error = run(&dir.path().join("missing-cli.exe"), dir.path(), dir.path(), &request, &[]).await.unwrap_err();
        assert_eq!(crate::error::code(&error), Code::RuntimeUnavailable);
    }

    #[tokio::test]
    #[ignore = "Calls the locally configured model; requires POCKET_STASH_LIVE=1"]
    async fn stash_live_configured_cli_returns_bounded_text_for_all_actions() {
        assert_eq!(std::env::var("POCKET_STASH_LIVE").as_deref(), Ok("1"),
            "Explicitly opt in before calling the configured model");
        let profile = tokio::task::spawn_blocking(|| {
            let configured = crate::managed_runtime::discovery::from_environment()?;
            crate::managed_runtime::discovery::for_cli_home(configured.config_home())
        }).await.unwrap().expect("Configured native CLI discovery failed");
        for (action, input) in [
            ("title", "测试便签：周末把书桌上的书按类别整理，整理后桌面保持整洁。"),
            ("polish", "测试便签：今天天气很好，，我打算周末整理书桌，把书本按类别放好。"),
            ("clarify", "测试便签：想给家里的书架分区，方便找到书。完成标准是给已有的书分类，并贴上对应标签。"),
        ] {
            let request = parse(&json!({"action":action,"text":input})).unwrap();
            assert!(request.model.is_none());
            let scratch = tempfile::Builder::new().prefix("pocket-stash-live-").tempdir().unwrap();
            let started = std::time::Instant::now();
            eprintln!("STASH_LIVE action={action} model=config-default started");
            let text = match run(profile.native_binary(), profile.config_home(), scratch.path(), &request, &[]).await {
                Ok(text) => text,
                Err(error) => {
                    let code = crate::error::code(&error).as_str();
                    // Keep CLI diagnostics local on failure; never print configuration or credentials.
                    let diagnostics = scratch.keep();
                    panic!("STASH_LIVE action={action} code={code} elapsed_ms={} diagnostics={}",
                        started.elapsed().as_millis(), diagnostics.display());
                }
            };
            assert!(!text.trim().is_empty());
            assert!(text.len() as u64 <= MAX_REPLY);
            match request.action {
                Action::Title => {
                    assert_eq!(text.lines().count(), 1, "Title must be a single line");
                    assert!(text.chars().count() <= 20, "Title exceeds the requested 20 characters");
                }
                Action::Polish => assert!(text.encode_utf16().count() <= input.encode_utf16().count() * 3 / 2 + 40,
                    "Polish exceeds the client's accepted expansion limit"),
                Action::Clarify => {},
            }
            eprintln!("STASH_LIVE action={action} status=ok bytes={} chars={} elapsed_ms={}",
                text.len(), text.chars().count(), started.elapsed().as_millis());
        }
    }

    #[cfg(any(windows, target_os = "linux"))]
    async fn ready_process(scratch: &Path, marker: &str) -> NativeProcess {
        tokio::time::timeout(Duration::from_secs(5), async {
            while !scratch.join(marker).is_file() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        }).await.expect("fake CLI must reach the requested phase");
        NativeProcess::capture(std::fs::read_to_string(scratch.join("pid.txt")).unwrap().parse().unwrap()).unwrap()
    }

    #[cfg(any(windows, target_os = "linux"))]
    async fn process_ended(process: &NativeProcess) {
        tokio::time::timeout(Duration::from_secs(5), async {
            while !process.terminated() {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        }).await.expect("the stash child must exit after timeout or cancellation");
    }

    #[cfg(any(windows, target_os = "linux"))]
    async fn timed_out_process(mode: &str, marker: &str) {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("mode.txt"), mode).unwrap();
        let request = parse(&json!({"action":"title","text":"x".repeat(MAX_TEXT)})).unwrap();
        let mut running = Box::pin(run(fake_cli(), dir.path(), dir.path(), &request, &[]));
        let process = tokio::select! {
            result = &mut running => panic!("fake CLI completed before the deadline: {result:?}"),
            process = ready_process(dir.path(), marker) => process,
        };
        tokio::time::pause();
        tokio::time::advance(TIMEOUT + Duration::from_secs(1)).await;
        tokio::time::resume();
        let result = tokio::time::timeout(Duration::from_secs(2), &mut running).await;
        drop(running);
        process_ended(&process).await;
        let error = result.expect("150-second deadline must cover stdin and process exit").unwrap_err();
        assert_eq!(crate::error::code(&error), Code::RequestTimeout);
    }

    #[cfg(any(windows, target_os = "linux"))]
    #[tokio::test]
    async fn stash_timeout_covers_a_child_that_never_reads_stdin() {
        timed_out_process("blocked-input", "pid.txt").await;
    }

    #[cfg(any(windows, target_os = "linux"))]
    #[tokio::test]
    async fn stash_timeout_kills_a_child_that_never_exits() {
        timed_out_process("blocked-exit", "waiting.txt").await;
    }

    #[cfg(any(windows, target_os = "linux"))]
    #[tokio::test]
    async fn stash_dropping_the_backend_future_kills_its_child() {
        for (mode, marker) in [("blocked-input", "pid.txt"), ("blocked-exit", "waiting.txt")] {
            let dir = tempfile::tempdir().unwrap();
            std::fs::write(dir.path().join("mode.txt"), mode).unwrap();
            let request = parse(&json!({"action":"title","text":"x".repeat(MAX_TEXT)})).unwrap();
            let mut running = Box::pin(run(fake_cli(), dir.path(), dir.path(), &request, &[]));
            let process = tokio::select! {
                result = &mut running => panic!("fake CLI completed before cancellation: {result:?}"),
                process = ready_process(dir.path(), marker) => process,
            };
            drop(running);
            process_ended(&process).await;
        }
    }
}
