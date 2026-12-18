//! The server's own certificate: made once, kept in the data folder, and
//! pinned by every paired iPad.

use std::path::Path;
use std::sync::Arc;

use crate::devices::{sha256_hex, write_private};

pub struct Identity {
    pub cert_der: Vec<u8>,
    pub key_der: Vec<u8>,
}

impl Identity {
    /// Load `cert.der` and `key.der` from `dir`, or make and save new ones.
    /// A new certificate means every iPad has to pair again.
    pub fn load_or_create(dir: &Path, host_names: &[String]) -> std::io::Result<Self> {
        let (cert, key) = (dir.join("cert.der"), dir.join("key.der"));
        if let (Ok(cert_der), Ok(key_der)) = (std::fs::read(&cert), std::fs::read(&key)) {
            if !cert_der.is_empty() && !key_der.is_empty() {
                return Ok(Self { cert_der, key_der });
            }
        }
        let id = Self::generate(host_names)?;
        write_private(&key, &id.key_der)?;
        write_private(&cert, &id.cert_der)?;
        Ok(id)
    }

    pub fn generate(host_names: &[String]) -> std::io::Result<Self> {
        let mut names = vec!["p1s-server".to_string(), "localhost".to_string()];
        names.extend(host_names.iter().cloned());
        let ck = rcgen::generate_simple_self_signed(names).map_err(|e| std::io::Error::other(e.to_string()))?;
        Ok(Self {
            cert_der: ck.cert.der().to_vec(),
            key_der: ck.key_pair.serialize_der(),
        })
    }

    /// SHA-256 of the certificate, lower-case hex: what the iPad pins.
    pub fn fingerprint(&self) -> String {
        sha256_hex(&self.cert_der)
    }

    // ring builds without cmake on every platform; post-quantum key exchange,
    // which the deprecation is about, isn't needed on a home network.
    #[allow(deprecated)]
    pub fn acceptor(&self) -> std::io::Result<tokio_rustls::TlsAcceptor> {
        let provider = Arc::new(rustls::crypto::ring::default_provider());
        let cert = rustls::pki_types::CertificateDer::from(self.cert_der.clone());
        let key = rustls::pki_types::PrivateKeyDer::try_from(self.key_der.clone())
            .map_err(|e| std::io::Error::other(e.to_string()))?;
        let config = rustls::ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .map_err(|e| std::io::Error::other(e.to_string()))?
            .with_no_client_auth()
            .with_single_cert(vec![cert], key)
            .map_err(|e| std::io::Error::other(e.to_string()))?;
        Ok(tokio_rustls::TlsAcceptor::from(Arc::new(config)))
    }
}

/// This computer's address on the home network: the one the system would
/// use to reach the internet. Nothing is sent; a UDP socket is only
/// connected to read which local address it picked.
pub fn lan_address() -> Option<std::net::IpAddr> {
    let s = std::net::UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("192.0.2.1:9").ok()?;
    let ip = s.local_addr().ok()?.ip();
    (!ip.is_unspecified() && !ip.is_loopback()).then_some(ip)
}

/// The computer's host name, for the iPad to show.
pub fn host_name() -> String {
    std::fs::read_to_string("/etc/hostname")
        .ok()
        .or_else(|| std::env::var("HOSTNAME").ok())
        .or_else(|| std::env::var("COMPUTERNAME").ok())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "PC".into())
}
