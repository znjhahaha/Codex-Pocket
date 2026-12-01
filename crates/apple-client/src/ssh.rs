use crate::{
    PocketWireError, Result,
    transport::{Io, Pump},
};
use base64::Engine;
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    net::{TcpStream, ToSocketAddrs},
    path::{Path, PathBuf},
    time::Duration,
};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Target {
    pub version: u32,
    pub host: String,
    pub port: u16,
    pub username: String,
    pub host_key: String,
    pub authentication: Authentication,
    pub backend_port: u16,
}
#[derive(Clone, Deserialize)]
#[serde(tag = "kind")]
pub enum Authentication {
    #[serde(rename = "password")]
    Password { value: String },
    #[serde(rename = "private_key")]
    PrivateKey {
        pem: String,
        #[serde(default)]
        passphrase: String,
    },
}
fn fail(code: &str) -> PocketWireError {
    PocketWireError::Transport { code: code.into() }
}
impl Target {
    pub fn parse(raw: &str) -> Result<Self> {
        if raw.len() > 100_000 {
            return Err(fail("invalid_ssh_target"));
        }
        let target: Self = serde_json::from_str(raw).map_err(|_| fail("invalid_ssh_target"))?;
        target.validate()?;
        Ok(target)
    }
    pub fn validate(&self) -> Result<()> {
        validate_host(&self.host, self.port)?;
        if self.version != 1
            || self.backend_port == 0
            || self.username.is_empty()
            || self.username.len() > 128
            || self.username.chars().any(char::is_control)
            || !self.host_key.starts_with("SHA256:")
            || base64::engine::general_purpose::STANDARD_NO_PAD
                .decode(&self.host_key[7..])
                .map_or(true, |v| v.len() != 32)
        {
            return Err(fail("invalid_ssh_target"));
        }
        match &self.authentication {
            Authentication::Password { value }
                if !value.is_empty() && value.len() <= 16384 && !value.contains('\0') => {}
            Authentication::PrivateKey { pem, passphrase }
                if (32..=65536).contains(&pem.len())
                    && pem.starts_with("-----BEGIN ")
                    && passphrase.len() <= 16384
                    && !pem.contains('\0')
                    && !passphrase.contains('\0') => {}
            _ => return Err(fail("invalid_ssh_target")),
        }
        Ok(())
    }
}
fn validate_host(host: &str, port: u16) -> Result<()> {
    if host.is_empty()
        || host.len() > 253
        || port == 0
        || host
            .chars()
            .any(|c| c.is_whitespace() || c.is_control() || "/\\@".contains(c))
    {
        Err(fail("invalid_ssh_target"))
    } else {
        Ok(())
    }
}
fn handshake(host: &str, port: u16) -> Result<ssh2::Session> {
    validate_host(host, port)?;
    let addresses = (host, port)
        .to_socket_addrs()
        .map_err(|_| fail("ssh_unreachable"))?;
    let socket = addresses
        .filter_map(|address| TcpStream::connect_timeout(&address, Duration::from_secs(10)).ok())
        .next()
        .ok_or_else(|| fail("ssh_unreachable"))?;
    socket
        .set_read_timeout(Some(Duration::from_secs(15)))
        .map_err(|_| fail("ssh_unreachable"))?;
    socket
        .set_write_timeout(Some(Duration::from_secs(15)))
        .map_err(|_| fail("ssh_unreachable"))?;
    let mut session = ssh2::Session::new().map_err(|_| fail("ssh_unreachable"))?;
    session.set_tcp_stream(socket);
    session.set_timeout(15_000);
    session.handshake().map_err(|_| fail("ssh_unreachable"))?;
    Ok(session)
}
fn fingerprint(session: &ssh2::Session) -> Result<String> {
    let (key, _) = session.host_key().ok_or_else(|| fail("ssh_unreachable"))?;
    Ok(format!(
        "SHA256:{}",
        base64::engine::general_purpose::STANDARD_NO_PAD.encode(Sha256::digest(key))
    ))
}
fn open(target: &Target) -> Result<ssh2::Session> {
    target.validate()?;
    let session = handshake(&target.host, target.port)?;
    if !bool::from(
        fingerprint(&session)?
            .as_bytes()
            .ct_eq(target.host_key.as_bytes()),
    ) {
        return Err(fail("ssh_host_key_changed"));
    }
    match &target.authentication {
        Authentication::Password { value } => session.userauth_password(&target.username, value),
        Authentication::PrivateKey { pem, passphrase } => {
            #[cfg(unix)]
            {
                session.userauth_pubkey_memory(
                    &target.username,
                    None,
                    pem,
                    (!passphrase.is_empty()).then_some(passphrase.as_str()),
                )
            }
            #[cfg(not(unix))]
            {
                let _ = (pem, passphrase);
                return Err(fail("ssh_private_key_requires_apple"));
            }
        }
    }
    .map_err(|_| fail("ssh_authentication_failed"))?;
    if !session.authenticated() {
        return Err(fail("ssh_authentication_failed"));
    }
    Ok(session)
}
fn execute(session: &ssh2::Session, script: &str, timeout: u32) -> Result<String> {
    session.set_timeout(timeout);
    let mut channel = session
        .channel_session()
        .map_err(|_| fail("ssh_command_failed"))?;
    channel
        .handle_extended_data(ssh2::ExtendedData::Merge)
        .map_err(|_| fail("ssh_command_failed"))?;
    channel
        .exec("sh -s")
        .map_err(|_| fail("ssh_command_failed"))?;
    channel
        .write_all(script.as_bytes())
        .and_then(|_| channel.send_eof().map_err(std::io::Error::other))
        .map_err(|_| fail("ssh_command_failed"))?;
    let mut bytes = Vec::new();
    std::io::Read::by_ref(&mut channel)
        .take(512 * 1024 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| fail("ssh_command_failed"))?;
    if bytes.len() > 512 * 1024 {
        return Err(fail("ssh_output_too_large"));
    }
    channel
        .wait_close()
        .map_err(|_| fail("ssh_command_failed"))?;
    let code = channel
        .exit_status()
        .map_err(|_| fail("ssh_command_failed"))?;
    if code != 0 {
        return Err(fail(match code {
            61 => "ssh_platform_unsupported",
            62 => "ssh_remote_path_unsafe",
            63 => "ssh_host_start_failed",
            64 => "ssh_upgrade_rolled_back",
            65 => "ssh_host_missing",
            66 => "ssh_upload_failed",
            _ => "ssh_command_failed",
        }));
    }
    String::from_utf8(bytes).map_err(|_| fail("ssh_command_failed"))
}
fn quote(value: &str) -> Result<String> {
    if value.is_empty() || value.chars().any(char::is_control) {
        return Err(fail("ssh_remote_path_unsafe"));
    }
    Ok(format!("'{}'", value.replace('\'', "'\"'\"'")))
}

#[uniffi::export]
pub fn probe_ssh_host(host: String, port: u16) -> Result<String> {
    fingerprint(&handshake(&host, port)?)
}
#[uniffi::export]
pub fn inspect_ssh_host(target_json: String) -> Result<String> {
    let session = open(&Target::parse(&target_json)?)?;
    let (architecture, home) = inspect(&session)?;
    Ok(json!({"architecture":architecture,"home":home}).to_string())
}
fn inspect(session: &ssh2::Session) -> Result<(String, String)> {
    let result = execute(
        session,
        "set -eu\n[ \"$(uname -s)\" = Linux ] || exit 61\nuname -m\ncd -P -- \"$HOME\"\npwd -P\n",
        20_000,
    )?;
    let parts = result.trim().lines().collect::<Vec<_>>();
    if parts.len() != 2
        || !matches!(parts[0], "x86_64" | "aarch64")
        || !parts[1].starts_with('/')
        || parts[1].chars().any(char::is_control)
    {
        return Err(fail("ssh_platform_unsupported"));
    }
    Ok((parts[0].into(), parts[1].into()))
}

pub async fn tunnel(target: &Target) -> Result<(Box<dyn Io>, Pump)> {
    let target = target.clone();
    let (session, mut channel) = tokio::task::spawn_blocking(move || {
        let session = open(&target)?;
        execute(&session, include_str!("ssh_resume.sh"), 40_000)?;
        let channel = session
            .channel_direct_tcpip("127.0.0.1", target.backend_port, None)
            .map_err(|_| fail("ssh_connection_failed"))?;
        session.set_blocking(false);
        Ok::<_, PocketWireError>((session, channel))
    })
    .await
    .map_err(|_| fail("ssh_connection_failed"))??;
    let (app, pipe) = tokio::io::duplex(256 * 1024);
    let task = tokio::spawn(async move {
        let _session = session;
        let (mut input, mut output) = tokio::io::split(pipe);
        let mut pending = Vec::<u8>::new();
        let mut offset = 0;
        let mut incoming = [0u8; 16384];
        let mut outgoing = [0u8; 16384];
        let mut tick = tokio::time::interval(Duration::from_millis(8));
        loop {
            tokio::select! {
                result=input.read(&mut outgoing),if pending.is_empty()=>match result{Ok(0)|Err(_)=>break,Ok(n)=>{pending.extend_from_slice(&outgoing[..n]);offset=0;}},
                _=tick.tick()=>{},
            }
            if !pending.is_empty() {
                match channel.write(&pending[offset..]) {
                    Ok(0) => break,
                    Ok(n) => {
                        offset += n;
                        if offset == pending.len() {
                            pending.clear();
                        }
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
                    Err(_) => break,
                }
            }
            match channel.read(&mut incoming) {
                Ok(0) if channel.eof() => break,
                Ok(0) => {}
                Ok(n) => {
                    if !matches!(
                        tokio::time::timeout(
                            Duration::from_secs(5),
                            output.write_all(&incoming[..n])
                        )
                        .await,
                        Ok(Ok(()))
                    ) {
                        break;
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {}
                Err(_) => break,
            }
        }
        let _ = channel.close();
    });
    Ok((Box::new(app), Pump::new(task)))
}

struct Bundle {
    generation: String,
    files: Vec<(String, String)>,
    directory: PathBuf,
    architecture: String,
}
fn bundle(directory: &Path) -> Result<Bundle> {
    let key = base64::engine::general_purpose::STANDARD
        .decode("BYQSPxB4SIYDiqclmPaERfItHjDK4FP63vncq8usSgQ=")
        .unwrap();
    verify_bundle(directory, &key)
}
fn verify_bundle(directory: &Path, key: &[u8]) -> Result<Bundle> {
    let invalid = || fail("ssh_runtime_invalid");
    let read = |name: &str, limit: u64| -> Result<Vec<u8>> {
        let path = directory.join(name);
        let m = std::fs::symlink_metadata(&path).map_err(|_| invalid())?;
        if !m.is_file() || m.file_type().is_symlink() || m.len() == 0 || m.len() > limit {
            return Err(invalid());
        }
        std::fs::read(path).map_err(|_| invalid())
    };
    let manifest = read("runtime-manifest.json", 65536)?;
    let sealed = read("runtime-manifest.sig", 256)?;
    let signature = base64::engine::general_purpose::STANDARD
        .decode(std::str::from_utf8(&sealed).map_err(|_| invalid())?.trim())
        .map_err(|_| invalid())?;
    ring::signature::UnparsedPublicKey::new(&ring::signature::ED25519, key)
        .verify(&manifest, &signature)
        .map_err(|_| invalid())?;
    let value: Value = serde_json::from_slice(&manifest).map_err(|_| invalid())?;
    let architecture = value["architecture"]
        .as_str()
        .filter(|s| matches!(*s, "x86_64" | "aarch64"))
        .ok_or_else(invalid)?
        .to_owned();
    if value["schema"] != 1 || value["product"] != "Codex Pocket" {
        return Err(invalid());
    }
    let entries = value["files"]
        .as_array()
        .filter(|v| v.len() == 2)
        .ok_or_else(invalid)?;
    let mut files = Vec::new();
    for name in ["pocket-agent", "pocket-runtime-host"] {
        let entry = entries
            .iter()
            .find(|v| v["path"] == name)
            .ok_or_else(invalid)?;
        let bytes = read(name, 128 * 1024 * 1024)?;
        let hash = hex::encode(Sha256::digest(&bytes));
        let machine = if architecture == "aarch64" {
            183u16
        } else {
            62u16
        };
        if bytes.len() < 20
            || &bytes[..6] != b"\x7fELF\x02\x01"
            || u16::from_le_bytes([bytes[18], bytes[19]]) != machine
            || entry["bytes"].as_u64() != Some(bytes.len() as u64)
            || entry["sha256"].as_str() != Some(hash.as_str())
        {
            return Err(invalid());
        }
        files.push((name.into(), hash));
    }
    let generation = hex::encode(Sha256::digest(&manifest));
    files.push(("runtime-manifest.json".into(), generation.clone()));
    files.push((
        "runtime-manifest.sig".into(),
        hex::encode(Sha256::digest(&sealed)),
    ));
    Ok(Bundle {
        generation,
        files,
        directory: directory.to_owned(),
        architecture,
    })
}

#[uniffi::export]
pub fn prepare_ssh_host(target_json: String, bundle_directory: String) -> Result<String> {
    let target = Target::parse(&target_json)?;
    let bundle = bundle(Path::new(&bundle_directory))?;
    let session = open(&target)?;
    let (architecture, home) = inspect(&session)?;
    if architecture != bundle.architecture {
        return Err(fail("ssh_runtime_invalid"));
    }
    let root = format!("{home}/.local/share/codex-pocket");
    let state = format!("{home}/.local/state/codex-pocket/agent");
    let bin = format!("{root}/versions/{}", bundle.generation);
    let mut script = "set -eu\numask 077\n".to_owned();
    for path in [
        format!("{home}/.local"),
        format!("{home}/.local/share"),
        root.clone(),
        format!("{root}/versions"),
        bin.clone(),
    ] {
        let q = quote(&path)?;
        script.push_str(&format!("[ ! -L {q} ] || exit 62\nmkdir -p -- {q}\n"));
    }
    script.push_str(&format!("cd -- {}\n", quote(&bin)?));
    for (name, hash) in &bundle.files {
        script.push_str(&format!("[ ! -L '{name}' ] || exit 62\nprintf '%s  %s\\n' '{hash}' '{name}' | sha256sum -c >/dev/null 2>&1 || printf '%s\\n' '{name}'\n"));
    }
    let missing = execute(&session, &script, 20_000)?;
    let files = bundle
        .files
        .iter()
        .filter(|(name, _)| missing.lines().any(|line| line == name))
        .collect::<Vec<_>>();
    let sftp = session.sftp().map_err(|_| fail("ssh_upload_failed"))?;
    let upload = uuid::Uuid::new_v4().simple().to_string();
    for (name, _) in &files {
        let mut local = std::fs::File::open(bundle.directory.join(name))
            .map_err(|_| fail("ssh_runtime_invalid"))?;
        let mut remote = sftp
            .open_mode(
                Path::new(&format!("{bin}/{name}.{upload}")),
                ssh2::OpenFlags::WRITE | ssh2::OpenFlags::CREATE | ssh2::OpenFlags::EXCLUSIVE,
                0o600,
                ssh2::OpenType::File,
            )
            .map_err(|_| fail("ssh_upload_failed"))?;
        std::io::copy(&mut local, &mut remote).map_err(|_| fail("ssh_upload_failed"))?;
        remote.flush().map_err(|_| fail("ssh_upload_failed"))?;
    }
    let mut verify = format!("set -eu\ncd -- {}\n", quote(&bin)?);
    for (name, hash) in &files {
        verify.push_str(&format!("printf '%s  %s\\n' '{hash}' '{name}.{upload}' | sha256sum -c >/dev/null 2>&1 || exit 66\nmv -f -- '{name}.{upload}' '{name}'\n"));
    }
    verify.push_str("chmod 700 pocket-agent pocket-runtime-host\n");
    execute(&session, &verify, 30_000)?;
    let startup = include_str!("ssh_prepare.sh")
        .replace("@ROOT@", &quote(&root)?)
        .replace("@STATE@", &quote(&state)?)
        .replace("@GENERATION@", &quote(&bundle.generation)?)
        .replace("@PORT@", &target.backend_port.to_string());
    let raw = execute(&session, &startup, 150_000)?;
    let code: Value = serde_json::from_str(raw.trim()).map_err(|_| fail("ssh_pairing_invalid"))?;
    if code["v"] != 1
        || code["pairingToken"].as_str().is_none()
        || !code["routes"].as_array().is_some_and(|routes| {
            routes.iter().any(|r| {
                r["kind"] == "lan"
                    && r["url"]
                        .as_str()
                        .is_some_and(|s| s.starts_with("tls://127.0.0.1:"))
            })
        })
    {
        return Err(fail("ssh_pairing_invalid"));
    }
    Ok(raw.trim().into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn shell_words_do_not_interpolate() {
        assert_eq!(quote("/home/a'b/$x").unwrap(), "'/home/a'\"'\"'b/$x'");
        assert!(quote("a\nb").is_err());
    }
    #[test]
    fn wrong_signed_runtime_never_loads() {
        let temp = tempfile::tempdir().unwrap();
        std::fs::write(temp.path().join("runtime-manifest.json"), b"{}").unwrap();
        std::fs::write(
            temp.path().join("runtime-manifest.sig"),
            base64::engine::general_purpose::STANDARD.encode([0; 64]),
        )
        .unwrap();
        assert!(bundle(temp.path()).is_err());
    }
    #[test]
    fn signed_host_bytes_and_architecture_are_verified() {
        use ring::signature::KeyPair;
        let key = ring::signature::Ed25519KeyPair::from_seed_unchecked(&[7; 32]).unwrap();
        let temp = tempfile::tempdir().unwrap();
        let mut bytes = vec![0u8; 64];
        bytes[..6].copy_from_slice(b"\x7fELF\x02\x01");
        bytes[18..20].copy_from_slice(&183u16.to_le_bytes());
        let entries = ["pocket-agent", "pocket-runtime-host"].map(|name| {
            std::fs::write(temp.path().join(name), &bytes).unwrap();
            json!({"path":name,"bytes":bytes.len(),"sha256":hex::encode(Sha256::digest(&bytes))})
        });
        let write_manifest = |architecture: &str| {
            let manifest=serde_json::to_vec(&json!({"schema":1,"product":"Codex Pocket","architecture":architecture,"files":entries})).unwrap();
            std::fs::write(temp.path().join("runtime-manifest.json"), &manifest).unwrap();
            std::fs::write(
                temp.path().join("runtime-manifest.sig"),
                base64::engine::general_purpose::STANDARD.encode(key.sign(&manifest).as_ref()),
            )
            .unwrap();
        };
        write_manifest("aarch64");
        assert!(verify_bundle(temp.path(), key.public_key().as_ref()).is_ok());
        write_manifest("x86_64");
        assert!(verify_bundle(temp.path(), key.public_key().as_ref()).is_err());
        write_manifest("aarch64");
        std::fs::write(temp.path().join("pocket-agent"), b"changed").unwrap();
        assert!(verify_bundle(temp.path(), key.public_key().as_ref()).is_err());
    }
}
