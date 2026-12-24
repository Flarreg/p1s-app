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
        let clean: String = s.chars().filter(|c| *c != ':' && !c.is_whitespace()).collect();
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
        self.pin.check_or_record(Fingerprint::of(end_entity.as_ref()))?;
        Ok(ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls12_signature(message, cert, dss, &self.algorithms)
            .or_else(|e| verify_with_cert_key(message, cert, dss, &self.algorithms, false, e))
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        crypto::verify_tls13_signature(message, cert, dss, &self.algorithms)
            .or_else(|e| verify_with_cert_key(message, cert, dss, &self.algorithms, true, e))
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.algorithms.supported_schemes()
    }
}

/// Checks a handshake signature with the key from the certificate, read
/// directly. Bambu printers (the P1S among them) present X.509 version 1
/// certificates, and the web-PKI parser rustls checks signatures with only
/// accepts version 3, so a real printer's handshake failed with
/// `UnsupportedCertVersion` though its signature was good. Used only after
/// that check fails; the signature itself is still verified, with the same
/// algorithms, so a pinned printer still can't be impersonated.
fn verify_with_cert_key(
    message: &[u8],
    cert: &CertificateDer<'_>,
    dss: &DigitallySignedStruct,
    algorithms: &WebPkiSupportedAlgorithms,
    tls13: bool,
    original: rustls::Error,
) -> Result<HandshakeSignatureValid, rustls::Error> {
    use SignatureScheme as S;
    let tls13_scheme = matches!(
        dss.scheme,
        S::ECDSA_NISTP256_SHA256
            | S::ECDSA_NISTP384_SHA384
            | S::ECDSA_NISTP521_SHA512
            | S::RSA_PSS_SHA256
            | S::RSA_PSS_SHA384
            | S::RSA_PSS_SHA512
            | S::ED25519
            | S::ED448
    );
    if tls13 && !tls13_scheme {
        return Err(original);
    }
    let Some((alg_id, key)) = spki(cert.as_ref()) else {
        return Err(original);
    };
    let Some(&(_, algs)) = algorithms.mapping.iter().find(|(s, _)| *s == dss.scheme) else {
        return Err(original);
    };
    // TLS 1.3 allows only the scheme's first algorithm, as rustls does.
    let algs = if tls13 { &algs[..algs.len().min(1)] } else { algs };
    let ok = algs
        .iter()
        .filter(|a| a.public_key_alg_id().as_ref() == alg_id)
        .any(|a| a.verify_signature(key, message, dss.signature()).is_ok());
    if ok {
        Ok(HandshakeSignatureValid::assertion())
    } else {
        Err(original)
    }
}

/// One DER element: (tag, contents, rest). Definite lengths only, as DER
/// requires.
fn der(input: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let (&tag, rest) = input.split_first()?;
    let (&first, rest) = rest.split_first()?;
    let (len, rest) = if first < 0x80 {
        (first as usize, rest)
    } else {
        let n = (first & 0x7F) as usize;
        if n == 0 || n > 4 || rest.len() < n {
            return None;
        }
        let len = rest[..n].iter().fold(0usize, |acc, b| (acc << 8) | *b as usize);
        (len, &rest[n..])
    };
    (rest.len() >= len).then(|| (tag, &rest[..len], &rest[len..]))
}

/// The certificate's public key: its algorithm identifier (the contents of
/// the AlgorithmIdentifier sequence) and the subjectPublicKey bits. Works
/// for version 1 and version 3 certificates alike.
fn spki(cert: &[u8]) -> Option<(&[u8], &[u8])> {
    const SEQUENCE: u8 = 0x30;
    let (SEQUENCE, cert, _) = der(cert)? else { return None };
    let (SEQUENCE, tbs, _) = der(cert)? else { return None };
    let mut rest = tbs;
    // [0] version, present in v2 and v3, absent in v1.
    if rest.first() == Some(&0xA0) {
        rest = der(rest)?.2;
    }
    // serialNumber, signature, issuer, validity, subject.
    for _ in 0..5 {
        rest = der(rest)?.2;
    }
    let (SEQUENCE, info, _) = der(rest)? else { return None };
    let (SEQUENCE, alg_id, after) = der(info)? else {
        return None;
    };
    let (0x03, bits, _) = der(after)? else { return None };
    // A BIT STRING starts with its count of unused bits, 0 for a key.
    let (&0, key) = bits.split_first()? else { return None };
    Some((alg_id, key))
}

/// The same certificate in the shape of an X.509 version 1 certificate:
/// its version field and extensions taken out, the key kept. A real P1S
/// presents a v1 certificate, so the fake printer uses this to be like one.
/// The CA signature no longer matches, which pinning doesn't look at.
pub fn as_version_1(v3: &[u8]) -> Option<Vec<u8>> {
    fn tlv(tag: u8, body: &[u8]) -> Vec<u8> {
        let mut out = vec![tag];
        let n = body.len();
        if n < 0x80 {
            out.push(n as u8);
        } else if n < 0x100 {
            out.extend([0x81, n as u8]);
        } else {
            out.extend([0x82, (n >> 8) as u8, n as u8]);
        }
        out.extend_from_slice(body);
        out
    }
    let (0x30, cert, _) = der(v3)? else { return None };
    let (0x30, tbs, after_tbs) = der(cert)? else {
        return None;
    };
    let mut body = Vec::new();
    let mut rest = tbs;
    while !rest.is_empty() {
        let (tag, contents, next) = der(rest)?;
        if tag != 0xA0 && tag != 0xA3 {
            body.extend(tlv(tag, contents));
        }
        rest = next;
    }
    let mut whole = tlv(0x30, &body);
    whole.extend_from_slice(after_tbs);
    Some(tlv(0x30, &whole))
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
    matches!(
        e.get_ref().and_then(|i| i.downcast_ref::<rustls::Error>()),
        Some(rustls::Error::AlertReceived(
            A::ProtocolVersion | A::HandshakeFailure | A::InsufficientSecurity
        )) | Some(rustls::Error::PeerIncompatible(_))
    )
}

fn build(pin: CertPin, versions: &[&'static rustls::SupportedProtocolVersion]) -> Arc<ClientConfig> {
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
pub fn server_name(host: &str) -> Result<ServerName<'static>, rustls::pki_types::InvalidDnsNameError> {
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

/// A printer's version 1 certificate, end to end: an in-memory handshake
/// between this crate's client config and a rustls server presenting a v1
/// certificate, the kind a real P1S has. Before the fallback, this failed
/// with `UnsupportedCertVersion`.
#[cfg(test)]
mod v1_cert_tests {
    use super::*;
    use rustls::pki_types::{PrivateKeyDer, PrivatePkcs8KeyDer};
    use rustls::server::{ClientHello, ResolvesServerCert};
    use rustls::sign::CertifiedKey;
    use rustls::{ClientConnection, ServerConfig, ServerConnection};

    #[derive(Debug)]
    struct Fixed(Arc<CertifiedKey>);
    impl ResolvesServerCert for Fixed {
        fn resolve(&self, _: ClientHello<'_>) -> Option<Arc<CertifiedKey>> {
            Some(self.0.clone())
        }
    }

    fn handshake(
        cert_der: Vec<u8>,
        signing_key_pkcs8: Vec<u8>,
        client: Arc<ClientConfig>,
    ) -> Result<(), rustls::Error> {
        let provider = provider();
        let key = provider
            .key_provider
            .load_private_key(PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(signing_key_pkcs8)))
            .unwrap();
        let certified = Arc::new(CertifiedKey::new(vec![CertificateDer::from(cert_der)], key));
        let server_config = ServerConfig::builder_with_provider(provider)
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_cert_resolver(Arc::new(Fixed(certified)));
        let mut c = ClientConnection::new(client, server_name("192.168.1.50").unwrap()).unwrap();
        let mut s = ServerConnection::new(Arc::new(server_config)).unwrap();
        for _ in 0..20 {
            let mut buf = Vec::new();
            while c.wants_write() {
                c.write_tls(&mut buf).unwrap();
            }
            let mut slice = &buf[..];
            while !slice.is_empty() {
                s.read_tls(&mut slice).unwrap();
            }
            s.process_new_packets()?;
            let mut buf = Vec::new();
            while s.wants_write() {
                s.write_tls(&mut buf).unwrap();
            }
            let mut slice = &buf[..];
            while !slice.is_empty() {
                c.read_tls(&mut slice).unwrap();
            }
            c.process_new_packets()?;
            if !c.is_handshaking() && !s.is_handshaking() {
                return Ok(());
            }
        }
        Err(rustls::Error::General("handshake didn't finish".into()))
    }

    #[test]
    fn spki_is_found_in_v1_and_v3_certificates_alike() {
        let k = rcgen::generate_simple_self_signed(vec!["printer".into()]).unwrap();
        let v3 = k.cert.der().to_vec();
        let v1 = as_version_1(&v3).unwrap();
        assert_ne!(v1, v3);
        assert!(spki(&v1).is_some());
        assert_eq!(spki(&v1), spki(&v3));
        assert_eq!(
            spki(&[0x30, 0x05, 1, 2]),
            None,
            "junk is refused, not read past its end"
        );
    }

    #[test]
    fn a_version_1_printer_certificate_connects_over_tls_12_and_13() {
        let k = rcgen::generate_simple_self_signed(vec!["printer".into()]).unwrap();
        let v1 = as_version_1(k.cert.der()).unwrap();
        let key = k.key_pair.serialize_der();
        handshake(v1.clone(), key.clone(), client_config(CertPin::trust_on_first_use())).expect("TLS 1.3");
        handshake(
            v1.clone(),
            key.clone(),
            ftps_client_config(CertPin::trust_on_first_use()),
        )
        .expect("TLS 1.2");
        // Still pinned: a different certificate after the first is refused.
        let pin = CertPin::pinned(Fingerprint::of(k.cert.der()));
        assert!(handshake(v1, key, client_config(pin)).is_err());
    }

    #[test]
    fn a_wrong_key_still_fails() {
        let a = rcgen::generate_simple_self_signed(vec!["printer".into()]).unwrap();
        let b = rcgen::generate_simple_self_signed(vec!["impostor".into()]).unwrap();
        let v1 = as_version_1(a.cert.der()).unwrap();
        let wrong = b.key_pair.serialize_der();
        assert!(handshake(v1.clone(), wrong.clone(), client_config(CertPin::trust_on_first_use())).is_err());
        assert!(handshake(v1, wrong, ftps_client_config(CertPin::trust_on_first_use())).is_err());
    }
}
