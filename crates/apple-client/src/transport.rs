use crate::{
    PocketWireError, Result,
    config::{Config, Route, lan_address, public_url},
};
use futures_util::{SinkExt, StreamExt};
use rustls::{
    ClientConfig, SignatureScheme,
    client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier},
    pki_types::{CertificateDer, ServerName, UnixTime},
};
use sha2::{Digest, Sha256};
use std::{sync::Arc, time::Duration};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio_tungstenite::tungstenite::{Message, client::IntoClientRequest};

pub trait Io: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> Io for T {}
pub type Stream = Box<dyn Io>;
pub struct Pump(Option<tokio::task::JoinHandle<()>>);
impl Pump {
    pub fn new(handle: tokio::task::JoinHandle<()>) -> Self {
        Self(Some(handle))
    }
    pub fn none() -> Self {
        Self(None)
    }
}
impl Drop for Pump {
    fn drop(&mut self) {
        if let Some(handle) = self.0.take() {
            handle.abort()
        }
    }
}
pub struct Opened {
    pub stream: Stream,
    pub pump: Pump,
    pub route_kind: String,
}
fn transport(code: &str) -> PocketWireError {
    PocketWireError::Transport { code: code.into() }
}

fn public_connector() -> Result<Option<tokio_tungstenite::Connector>> {
    #[cfg(target_os = "ios")]
    {
        // rustls-native-certs treats iOS as Unix and searches for PEM files.
        // iOS exposes its trust store through Security.framework instead.
        use rustls_platform_verifier::BuilderVerifierExt;
        let config =
            ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
                .with_safe_default_protocol_versions()
                .map_err(|_| transport("tls_configuration"))?
                .with_platform_verifier()
                .map_err(|_| transport("tls_configuration"))?
                .with_no_client_auth();
        Ok(Some(tokio_tungstenite::Connector::Rustls(Arc::new(config))))
    }
    #[cfg(not(target_os = "ios"))]
    {
        Ok(None)
    }
}

fn public_failure(error: tokio_tungstenite::tungstenite::Error) -> PocketWireError {
    use tokio_tungstenite::tungstenite::Error;
    transport(match error {
        Error::Tls(_) => "relay_tls",
        Error::Io(ref error)
            if error
                .get_ref()
                .is_some_and(|cause| cause.is::<rustls::Error>()) =>
        {
            "relay_tls"
        }
        Error::Http(response) if matches!(response.status().as_u16(), 401 | 403) => {
            "relay_unauthorized"
        }
        Error::Http(_) => "relay_unavailable",
        _ => "disconnected",
    })
}

#[cfg(test)]
mod public_error_tests {
    use super::*;
    use tokio_tungstenite::tungstenite::Error;

    #[test]
    fn rustls_handshake_error_wrapped_by_tokio_remains_a_tls_failure() {
        let cause = rustls::Error::InvalidCertificate(rustls::CertificateError::UnknownIssuer);
        let error = Error::Io(std::io::Error::new(std::io::ErrorKind::InvalidData, cause));
        assert!(
            matches!(public_failure(error), PocketWireError::Transport { code } if code == "relay_tls")
        );
    }

    #[test]
    fn connection_reset_does_not_claim_a_certificate_failure() {
        let error = Error::Io(std::io::ErrorKind::ConnectionReset.into());
        assert!(
            matches!(public_failure(error), PocketWireError::Transport { code } if code == "disconnected")
        );
    }
}

#[derive(Debug)]
struct PinVerifier {
    pin: String,
}
impl ServerCertVerifier for PinVerifier {
    fn verify_server_cert(
        &self,
        cert: &CertificateDer<'_>,
        intermediates: &[CertificateDer<'_>],
        name: &ServerName<'_>,
        ocsp: &[u8],
        now: UnixTime,
    ) -> std::result::Result<ServerCertVerified, rustls::Error> {
        let actual = hex::encode(Sha256::digest(cert.as_ref()));
        if !bool::from(actual.as_bytes().ct_eq(self.pin.as_bytes())) {
            return Err(rustls::Error::InvalidCertificate(
                rustls::CertificateError::ApplicationVerificationFailure,
            ));
        }
        // The QR contains a pin, not DER. Trust only the matching presented leaf,
        // then reuse Pocket's chain, validity, DNS name and signature verification.
        let verifier =
            pocket_tunnel::pinned_server_verifier(cert.as_ref(), &self.pin).map_err(|_| {
                rustls::Error::InvalidCertificate(rustls::CertificateError::BadEncoding)
            })?;
        verifier.verify_server_cert(cert, intermediates, name, ocsp, now)
    }
    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }
    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &rustls::DigitallySignedStruct,
    ) -> std::result::Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &rustls::crypto::ring::default_provider().signature_verification_algorithms,
        )
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        rustls::crypto::ring::default_provider()
            .signature_verification_algorithms
            .supported_schemes()
    }
}

pub async fn open(config: &Config) -> Result<Opened> {
    if let Some(target) = &config.ssh {
        let (outer, pump) = crate::ssh::tunnel(target).await?;
        let mut opened = pinned(config, outer, pump).await?;
        opened.route_kind = "ssh".into();
        return Ok(opened);
    }
    let candidates = config.candidates();
    if candidates.is_empty() {
        return Err(transport("route_unavailable"));
    }
    let mut failure = transport("disconnected");
    for route in candidates {
        match tokio::time::timeout(
            Duration::from_secs(if route.kind == "lan" { 5 } else { 15 }),
            open_route(config, &route),
        )
        .await
        {
            Ok(Ok(mut value)) => {
                value.route_kind = route.kind;
                return Ok(value);
            }
            Ok(Err(error)) => failure = error,
            Err(_) => failure = transport("timeout"),
        }
    }
    Err(failure)
}

async fn open_route(config: &Config, route: &Route) -> Result<Opened> {
    let (outer, pump): (Stream, Option<tokio::task::JoinHandle<()>>) = if route.kind == "lan" {
        let (host, port) = lan_address(&route.url)?;
        let tcp = tokio::net::TcpStream::connect((host.as_str(), port))
            .await
            .map_err(|_| transport("disconnected"))?;
        tcp.set_nodelay(true)
            .map_err(|_| transport("disconnected"))?;
        (Box::new(tcp), None)
    } else {
        public_url(&route.url)?;
        let mut request = route
            .url
            .as_str()
            .into_client_request()
            .map_err(|_| transport("invalid_transport"))?;
        request.headers_mut().insert(
            "Authorization",
            format!("Bearer {}", config.phone_token)
                .parse()
                .map_err(|_| transport("invalid_transport"))?,
        );
        let mut limits = tokio_tungstenite::tungstenite::protocol::WebSocketConfig::default();
        limits.max_message_size = Some(65536);
        limits.max_frame_size = Some(65536);
        let (websocket, _) = tokio_tungstenite::connect_async_tls_with_config(
            request,
            Some(limits),
            true,
            public_connector()?,
        )
        .await
        .map_err(public_failure)?;
        let (application, pipe) = tokio::io::duplex(256 * 1024);
        let pump = tokio::spawn(async move {
            let (mut output, mut input) = websocket.split();
            let (mut reader, mut writer) = tokio::io::split(pipe);
            let (pongs, mut pong_rx) = tokio::sync::mpsc::channel(8);
            let read = async {
                while let Some(message) = input.next().await {
                    match message {
                        Ok(Message::Binary(bytes)) if bytes.len() <= 65536 => {
                            writer.write_all(&bytes).await?;
                        }
                        Ok(Message::Ping(bytes)) => {
                            pongs.try_send(bytes).map_err(std::io::Error::other)?;
                        }
                        Ok(Message::Pong(_)) => {}
                        _ => break,
                    }
                }
                Ok::<_, std::io::Error>(())
            };
            let write = async {
                let mut bytes = vec![0; 16384];
                let mut heartbeat = tokio::time::interval(Duration::from_secs(45));
                heartbeat.tick().await;
                loop {
                    let message = tokio::select! {
                        read=reader.read(&mut bytes)=>{let n=read?;if n==0{break}Message::Binary(bytes[..n].to_vec().into())},
                        pong=pong_rx.recv()=>{let Some(pong)=pong else{break};Message::Pong(pong)},
                        _=heartbeat.tick()=>Message::Ping(Vec::new().into()),
                    };
                    output.send(message).await.map_err(std::io::Error::other)?;
                }
                Ok::<_, std::io::Error>(())
            };
            tokio::select! {_=read=>{},_=write=>{}}
        });
        (Box::new(application), Some(pump))
    };
    // The guard also aborts the WebSocket task if the route timeout cancels
    // this future while the inner TLS handshake is pending.
    pinned(config, outer, Pump(pump)).await
}
pub async fn pinned(config: &Config, outer: Stream, pump: Pump) -> Result<Opened> {
    let tls_config =
        ClientConfig::builder_with_provider(Arc::new(rustls::crypto::ring::default_provider()))
            .with_safe_default_protocol_versions()
            .map_err(|_| transport("tls_configuration"))?
            .dangerous()
            .with_custom_certificate_verifier(Arc::new(PinVerifier {
                pin: config.certificate_sha256.clone(),
            }))
            .with_no_client_auth();
    let name = ServerName::try_from(pocket_tunnel::SERVER_NAME).unwrap();
    match tokio_rustls::TlsConnector::from(Arc::new(tls_config))
        .connect(name, outer)
        .await
    {
        Ok(tls) => Ok(Opened {
            stream: Box::new(tls),
            pump,
            route_kind: String::new(),
        }),
        Err(_) => Err(transport("tls_handshake")),
    }
}
