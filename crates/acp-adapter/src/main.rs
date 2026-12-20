//! `pocket-acp-adapter app-server --listen stdio://` serves a helper on its standard streams;
//! `pocket-acp-adapter app-server generate-json-schema --experimental --out <DIR>` says what
//! it can be asked. Both are the command lines of Codex itself, which the helper already uses.
use pocket_acp_adapter::{Options, VERSION, launch, schema, serve};
use std::{path::PathBuf, process::ExitCode};

fn main() -> ExitCode {
    let arguments: Vec<String> = std::env::args().skip(1).collect();
    let arguments: Vec<&str> = arguments.iter().map(String::as_str).collect();
    let done = match arguments.as_slice() {
        ["app-server", "--listen", "stdio://"] => listen(),
        ["app-server", "generate-json-schema", rest @ ..] => {
            match rest.iter().position(|argument| *argument == "--out").and_then(|at| rest.get(at + 1)) {
                Some(directory) => schema::write(&PathBuf::from(directory)),
                None => Err(anyhow::anyhow!("--out <DIR> is required")),
            }
        }
        ["--version"] => {
            println!("pocket-acp-adapter {VERSION}");
            Ok(())
        }
        _ => Err(anyhow::anyhow!(
            "usage: pocket-acp-adapter app-server --listen stdio:// | app-server generate-json-schema --experimental --out <DIR>"
        )),
    };
    match done {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("pocket-acp-adapter: {error:#}");
            ExitCode::FAILURE
        }
    }
}

fn listen() -> anyhow::Result<()> {
    let home = std::env::var_os("CODEX_HOME")
        .filter(|home| !home.is_empty())
        .map(PathBuf::from)
        .ok_or_else(|| anyhow::anyhow!("CODEX_HOME is not set"))?;
    let home = std::path::absolute(&home)?;
    std::fs::create_dir_all(&home)?;
    if let Err(error) = launch::bind_lifetime() {
        eprintln!("pocket-acp-adapter: {error:#}");
    }
    let runtime = tokio::runtime::Builder::new_multi_thread().enable_all().build()?;
    let served = runtime.block_on(serve(Options::process(home), tokio::io::stdin(), tokio::io::stdout()));
    // A read of standard input that is still waiting would keep the runtime from stopping.
    runtime.shutdown_background();
    served
}
