use crate::{PocketWireError, Result};
use serde::Deserialize;
use std::net::IpAddr;
use url::Url;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Config {
    pub relay_url: String,
    pub room: String,
    pub phone_token: String,
    pub certificate_sha256: String,
    #[serde(default)]
    pub routes: Vec<Route>,
    #[serde(default = "automatic")]
    pub policy: String,
    pub ssh: Option<crate::ssh::Target>,
}
fn automatic() -> String {
    "automatic".into()
}
#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Route {
    pub id: String,
    pub kind: String,
    pub url: String,
    pub priority: u32,
    pub expires_at: Option<u64>,
}
fn invalid() -> PocketWireError {
    PocketWireError::InvalidInput {
        code: "invalid_connection".into(),
    }
}
fn word(value: &str, max: usize) -> bool {
    !value.is_empty()
        && value.len() <= max
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}
pub fn public_url(raw: &str) -> Result<Url> {
    let url = Url::parse(raw).map_err(|_| invalid())?;
    if raw.len() > 8192
        || url.scheme() != "wss"
        || url.host_str().is_none()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(invalid());
    }
    Ok(url)
}
pub fn private_ip(host: &str) -> bool {
    match host.parse::<IpAddr>() {
        Ok(IpAddr::V4(ip)) => {
            let b = ip.octets();
            ip.is_private()
                || ip.is_loopback()
                || (b[0] == 169 && b[1] == 254 && (1..=254).contains(&b[2]))
        }
        Ok(IpAddr::V6(ip)) => ip.is_loopback() || (ip.segments()[0] & 0xfe00 == 0xfc00),
        Err(_) => false,
    }
}
pub fn lan_address(raw: &str) -> Result<(String, u16)> {
    let url = Url::parse(raw).map_err(|_| invalid())?;
    let host = url.host_str().ok_or_else(invalid)?.trim_matches(['[', ']']);
    let port = url.port().ok_or_else(invalid)?;
    if raw.len() > 8192
        || url.scheme() != "tls"
        || !private_ip(host)
        || port == 0
        || !url.path().is_empty()
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(invalid());
    }
    Ok((host.into(), port))
}
impl Config {
    pub fn parse(text: &str) -> Result<Self> {
        if text.len() > 65536 {
            return Err(invalid());
        }
        let mut c: Self = serde_json::from_str(text).map_err(|_| invalid())?;
        if !word(&c.room, 256)
            || c.phone_token.is_empty()
            || c.phone_token.len() > 4096
            || !c.phone_token.bytes().all(|b| (33..=126).contains(&b))
            || c.certificate_sha256.len() != 64
            || !c.certificate_sha256.bytes().all(|b| b.is_ascii_hexdigit())
            || c.routes.len() > 32
            || !matches!(c.policy.as_str(), "automatic" | "lan" | "public")
        {
            return Err(invalid());
        }
        c.certificate_sha256.make_ascii_lowercase();
        if let Some(target) = &c.ssh {
            target.validate()?;
        }
        if !c.relay_url.is_empty() {
            public_url(&c.relay_url)?;
        }
        let mut ids = std::collections::HashSet::new();
        for route in &c.routes {
            if !word(&route.id, 128) || !ids.insert(&route.id) {
                return Err(invalid());
            }
            match route.kind.as_str() {
                "lan" => {
                    lan_address(&route.url)?;
                }
                "relay" | "cloudflare" => {
                    public_url(&route.url)?;
                }
                _ => return Err(invalid()),
            }
        }
        if c.routes.is_empty() && c.relay_url.is_empty() {
            return Err(invalid());
        }
        Ok(c)
    }
    pub fn candidates(&self) -> Vec<Route> {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        let mut routes = self
            .routes
            .iter()
            .filter(|r| {
                r.expires_at.is_none_or(|e| e > now)
                    && (self.policy != "lan" || r.kind == "lan")
                    && (self.policy != "public" || r.kind != "lan")
            })
            .cloned()
            .collect::<Vec<_>>();
        if self.policy != "lan" && !self.relay_url.is_empty() {
            let url = format!(
                "{}/v1/tunnel/{}/phone",
                self.relay_url.trim_end_matches('/'),
                self.room
            );
            if !routes.iter().any(|r| r.url == url) {
                routes.push(Route {
                    id: "legacy".into(),
                    kind: "relay".into(),
                    url,
                    priority: u32::MAX,
                    expires_at: None,
                });
            }
        }
        routes.sort_by_key(|r| (r.kind != "lan", r.priority));
        routes
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn private_literal_only() {
        for host in ["127.0.0.1", "10.1.2.3", "192.168.0.2", "::1", "fd00::123"] {
            assert!(private_ip(host));
        }
        for host in [
            "example.com",
            "8.8.8.8",
            "0.0.0.0",
            "224.0.0.1",
            "::ffff:127.0.0.1",
        ] {
            assert!(!private_ip(host));
        }
    }
    #[test]
    fn rejects_untrusted_route_parts() {
        for url in [
            "tls://example.com:123",
            "tls://127.0.0.1:1/path",
            "tls://user@127.0.0.1:1",
            "tls://127.0.0.1:1?x=1",
        ] {
            assert!(lan_address(url).is_err());
        }
        for url in [
            "ws://example.com",
            "wss://u:p@example.com",
            "wss://example.com?token=a",
        ] {
            assert!(public_url(url).is_err());
        }
    }
}
