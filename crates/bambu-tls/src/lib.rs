//! TLS for a Bambu printer's local endpoints (MQTT 8883, FTPS 990, camera 6000).
//!
//! The printer presents a certificate issued by Bambu's own CA for its serial
//! number, so ordinary web PKI verification fails. Instead of turning
//! verification off, this crate *pins* the printer's certificate: the first
//! successful connection records its SHA-256 fingerprint (trust on first use),
//! and every later connection, on every port, must present the same one.
//! Persist [`CertPin::fingerprint`] and pass it back on the next launch.
//!
//! Handshake signatures are still verified against the presented certificate,
//! so a pinned connection can't be impersonated without the printer's key.

use std::sync::{Arc, Mutex};

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::{self, CryptoProvider, WebPkiSupportedAlgorithms};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{ClientConfig, DigitallySignedStruct, SignatureScheme};
use sha2::{Digest, Sha256};

pub use rustls;

/// SHA-256 fingerprint of a DER certificate.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct Fingerprint(pub [u8; 32]);

impl Fingerprint {
    pub fn of(der: &[u8]) -> Self {
        Self(Sha256::digest(der).into())
    }

    /// Lower-case hex, 64 characters.
    pub fn to_hex(&self) -> String {
        hex::encode(self.0)
    }

    /// Parse 64 hex digits, with or without `:` separators.
    pub fn from_hex(s: &str) -> Result<Self, PinError> {
        let clean: String = s
            .chars()
            .filter(|c| *c != ':' && !c.is_whitespace())
            .collect();
        let bytes = hex::decode(&clean).map_err(|_| PinError::BadFingerprint)?;
        let arr: [u8; 32] = bytes.try_into().map_err(|_| PinError::BadFingerprint)?;
        Ok(Self(arr))
    }
}

impl std::fmt::Debug for Fingerprint {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Fingerprint({})", self.to_hex())
    }
}

impl std::fmt::Display for Fingerprint {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.to_hex())
    }
}

#[derive(Debug, thiserror::Error)]
pub enum PinError {
    #[error("fingerprint must be 64 hexadecimal digits")]
    BadFingerprint,
}

/// The pinned certificate for one printer, shared by all its connections.
#[derive(Debug, Clone, Default)]
pub struct CertPin(Arc<Mutex<Option<Fingerprint>>>);

impl CertPin {
    /// No pin yet: the first certificate seen is trusted and recorded.
    pub fn trust_on_first_use() -> Self {
        Self::default()
    }

    /// Only this certificate is accepted.
    pub fn pinned(fp: Fingerprint) -> Self {
        Self(Arc::new(Mutex::new(Some(fp))))
    }

    /// The pinned fingerprint, once known. Save this.
    pub fn fingerprint(&self) -> Option<Fingerprint> {
        *self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn check_or_record(&self, presented: Fingerprint) -> Result<(), rustls::Error> {
        let mut guard = self.0.lock().unwrap_or_else(|e| e.into_inner());
        match *guard {
            Some(expected) if expected == presented => Ok(()),
            Some(expected) => {
                tracing::warn!(%expected, %presented, "printer certificate changed");
                Err(rustls::Error::General(format!(
                    "printer certificate changed (expected {expected}, got {presented}); \
                     if you replaced or reset the printer, forget the saved certificate and connect again"
                )))
            }
            None => {
                tracing::info!(fingerprint = %presented, "pinning printer certificate on first use");
                *guard = Some(presented);
                Ok(())
            }
        }
    }
}

#[derive(Debug)]
struct PinnedVerifier {
    pin: CertPin,
    algorithms: WebPkiSupportedAlgorithms,
}

impl ServerCertVerifier for PinnedVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp_response: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        self.pin
            .check_or_record(Fingerprint::of(end_entity.as_ref()))?;
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls12_signature(message, cert, dss, &self.algorithms)
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls13_signature(message, cert, dss, &self.algorithms)
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.algorithms.supported_schemes()
    }
}

// ring builds cleanly for iOS and Linux without cmake; the printer doesn't
// offer post-quantum key exchange, which is what the deprecation is about.
#[allow(deprecated)]
fn provider() -> Arc<CryptoProvider> {
    Arc::new(rustls::crypto::ring::default_provider())
}

/// A client config that pins the printer certificate, offering TLS 1.3 and 1.2.
pub fn client_config(pin: CertPin) -> Arc<ClientConfig> {
    build(pin, &[&rustls::version::TLS13, &rustls::version::TLS12])
}

/// A pinned config for FTPS that offers only TLS 1.2.
///
/// FTPS servers like the printer's require each data connection to resume
/// the control connection's TLS session. A TLS 1.2 session can be resumed
/// any number of times, while rustls uses each TLS 1.3 ticket once, so with
/// TLS 1.3 a session runs out of tickets after a couple of uploads. Use
/// [`client_config`] as a fallback for servers that refuse TLS 1.2.
pub fn ftps_client_config(pin: CertPin) -> Arc<ClientConfig> {
    build(pin, &[&rustls::version::TLS12])
}

/// True when a TLS handshake error means the server wants another protocol
/// version or cipher suite (worth retrying with a different config), as
/// opposed to a certificate or network problem.
pub fn is_version_mismatch(e: &std::io::Error) -> bool {
    use rustls::AlertDescription as A;
    match e.get_ref().and_then(|i| i.downcast_ref::<rustls::Error>()) {
        Some(rustls::Error::AlertReceived(
            A::ProtocolVersion | A::HandshakeFailure | A::InsufficientSecurity,
        )) => true,
        Some(rustls::Error::PeerIncompatible(_)) => true,
        _ => false,
    }
}

fn build(
    pin: CertPin,
    versions: &[&'static rustls::SupportedProtocolVersion],
) -> Arc<ClientConfig> {
    let provider = provider();
    let verifier = Arc::new(PinnedVerifier {
        pin,
        algorithms: provider.signature_verification_algorithms,
    });
    let config = ClientConfig::builder_with_provider(provider)
        .with_protocol_versions(versions)
        .expect("ring provider supports TLS 1.2 and 1.3")
        .dangerous()
        .with_custom_certificate_verifier(verifier)
        .with_no_client_auth();
    Arc::new(config)
}

/// The TLS server name to use for a printer host. Pinning ignores the name,
/// but rustls needs one; IP addresses are used as-is (no SNI is sent).
pub fn server_name(
    host: &str,
) -> Result<ServerName<'static>, rustls::pki_types::InvalidDnsNameError> {
    ServerName::try_from(host.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fingerprint_hex_roundtrip() {
        let fp = Fingerprint::of(b"hello");
        let hex = fp.to_hex();
        assert_eq!(hex.len(), 64);
        assert_eq!(Fingerprint::from_hex(&hex).unwrap(), fp);
        let colons: String = hex
            .as_bytes()
            .chunks(2)
            .map(|c| std::str::from_utf8(c).unwrap())
            .collect::<Vec<_>>()
            .join(":");
        assert_eq!(Fingerprint::from_hex(&colons).unwrap(), fp);
        assert!(Fingerprint::from_hex("abc").is_err());
    }

    #[test]
    fn tofu_then_reject_change() {
        let pin = CertPin::trust_on_first_use();
        assert!(pin.fingerprint().is_none());
        pin.check_or_record(Fingerprint::of(b"a")).unwrap();
        assert_eq!(pin.fingerprint(), Some(Fingerprint::of(b"a")));
        pin.check_or_record(Fingerprint::of(b"a")).unwrap();
        assert!(pin.check_or_record(Fingerprint::of(b"b")).is_err());
    }
}
