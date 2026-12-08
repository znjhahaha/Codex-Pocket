use super::{verify_offer, TrustPolicy, VerifiedOffer};
use anyhow::{ensure, Result};

const LATEST: &str = "https://github.com/znjhahaha/Codex-Pocket/releases/latest/download/windows-update.json";

/// Migrate only Pocket's former pinned GitHub URL. Custom update policies keep
/// their original endpoint; the caller still verifies the same key and hosts.
pub(super) fn feed_url(feed: &str) -> &str {
    let Some(tail) = feed.strip_prefix("https://github.com/znjhahaha/Codex-Pocket/releases/download/") else { return feed };
    let Some((tag, file)) = tail.split_once('/') else { return feed };
    if file == "windows-update.json" && tag.strip_prefix('v').is_some_and(|v| semver::Version::parse(v).is_ok()) {
        LATEST
    } else { feed }
}

/// Reading an older published version is harmless, but no unverified offer can
/// be treated as current and an equal version cannot replace another build.
pub(super) fn candidate(policy: &TrustPolicy, bytes: &[u8], installed: &str, generation: &str, now: u64) -> Result<Option<VerifiedOffer>> {
    let verified = verify_offer(policy, bytes, "0.0.0", now)?;
    let version = semver::Version::parse(&verified.version)?;
    let installed = semver::Version::parse(installed)?;
    if version < installed { return Ok(None); }
    if version == installed {
        ensure!(verified.generation == generation, "Same version has a different signed build identity");
        return Ok(None);
    }
    Ok(Some(verified))
}

#[derive(Debug)]
pub(super) struct HttpFailure { pub status: u16, pub limited: bool }
impl std::fmt::Display for HttpFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { write!(f, "Update HTTP {}", self.status) }
}
impl std::error::Error for HttpFailure {}

pub(crate) fn failure_code(error: &anyhow::Error) -> &'static str {
    if let Some(http) = error.chain().find_map(|e| e.downcast_ref::<HttpFailure>()) {
        return if http.limited { "update_rate_limited" } else { "update_service_unavailable" };
    }
    if let Some(http) = error.chain().find_map(|e| e.downcast_ref::<reqwest::Error>()) {
        return if http.is_timeout() { "update_check_timeout" }
            else if http.is_connect() || http.is_body() { "update_network_failed" }
            else if http.status().is_some() { "update_service_unavailable" }
            else { "update_check_failed" };
    }
    "update_check_failed"
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::{engine::general_purpose::STANDARD, Engine};
    use ring::signature::{Ed25519KeyPair, KeyPair};
    use serde_json::json;
    use sha2::{Digest, Sha256};

    #[test]
    fn pinned_pocket_feed_follows_stable_without_changing_custom_policies() {
        assert_eq!(feed_url("https://github.com/znjhahaha/Codex-Pocket/releases/download/v1.0.1/windows-update.json"), LATEST);
        assert_eq!(feed_url(LATEST), LATEST);
        for custom in ["https://updates.example.test/stable.json",
            "https://github.com/other/project/releases/download/v1.0.1/windows-update.json",
            "https://github.com/znjhahaha/Codex-Pocket/releases/download/not-a-version/windows-update.json",
            "https://github.com/znjhahaha/Codex-Pocket/releases/download/v1.0.1/windows-update.json?x=1"] {
            assert_eq!(feed_url(custom),custom);
        }
    }

    fn signed() -> (TrustPolicy, Vec<u8>, String) {
        let key = Ed25519KeyPair::from_seed_unchecked(&[19; 32]).unwrap();
        let policy = TrustPolicy { schema:1,feed:LATEST.into(),public_key:STANDARD.encode(key.public_key().as_ref()),allowed_hosts:vec!["github.com".into()] };
        let files:Vec<_>=["pocket-agent.exe","pocket-supervisor.exe","pocket-bridge.exe","pocket-desktop.exe","pocket-upgrade.exe"].iter()
            .map(|name| json!({"path":name,"bytes":4,"sha256":format!("{:x}",Sha256::digest(b"test"))})).collect();
        let manifest=serde_json::to_vec(&json!({"version":"1.0.4","files":files})).unwrap();
        let payload=serde_json::to_vec(&json!({"schema":1,"version":"1.0.4","publishedAt":90,"expiresAt":200,
            "windowsManifest":STANDARD.encode(&manifest),"files":files.iter().map(|f|json!({"path":f["path"],
                "url":format!("https://github.com/znjhahaha/Codex-Pocket/releases/download/v1.0.4/{}",f["path"].as_str().unwrap())})).collect::<Vec<_>>()})).unwrap();
        let bytes=serde_json::to_vec(&json!({"payload":STANDARD.encode(&payload),"signature":STANDARD.encode(key.sign(&payload).as_ref())})).unwrap();
        (policy,bytes,format!("{:x}",Sha256::digest(&manifest)))
    }

    #[test]
    fn an_older_signed_release_never_stages_a_downgrade_or_overwrites_the_current_build() {
        let (policy,bytes,generation)=signed();
        assert!(candidate(&policy,&bytes,"1.0.5","current-generation",100).unwrap().is_none());
        assert!(candidate(&policy,&bytes,"1.0.4",&generation,100).unwrap().is_none());
        assert!(candidate(&policy,&bytes,"1.0.4","different-generation",100).is_err());
        assert_eq!(candidate(&policy,&bytes,"1.0.1","old-generation",100).unwrap().unwrap().version,"1.0.4");
        assert!(candidate(&policy,&bytes,"1.0.5","current-generation",201).is_err());
        let mut tampered:serde_json::Value=serde_json::from_slice(&bytes).unwrap();
        tampered["signature"]=json!(STANDARD.encode([0u8;64]));
        assert!(candidate(&policy,&serde_json::to_vec(&tampered).unwrap(),"1.0.5","current-generation",100).is_err());
        assert!(verify_offer(&policy,&bytes,"1.0.5",100).is_err(),"the staging verifier still rejects downgrades");
    }

    #[test]
    fn throttling_and_forbidden_are_distinct_and_never_expose_response_text() {
        assert_eq!(failure_code(&HttpFailure{status:403,limited:true}.into()),"update_rate_limited");
        assert_eq!(failure_code(&HttpFailure{status:403,limited:false}.into()),"update_service_unavailable");
        assert_eq!(failure_code(&anyhow::anyhow!("PRIVATE signature details")),"update_check_failed");
    }
}
