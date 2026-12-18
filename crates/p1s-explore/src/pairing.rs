//! Pairing the iPad with `p1s-server` on the person's own computer.
//!
//! The server makes a self-signed TLS certificate once and keeps it. To pair,
//! the person runs `p1s-server pair` on the computer, which shows a QR code
//! and a 20-character code, good for 10 minutes and one use:
//!
//! ```text
//! 7K2QF-9XWBD-M3T8C-RP4VA
//! ```
//!
//! The code is 100 bits in Crockford base32. The first 50 bits are the start
//! of the SHA-256 fingerprint of the server's certificate, so the iPad can
//! tell it reached the right computer before it sends anything. The last 50
//! bits are a one-time secret that proves to the server the person is in
//! front of it. The QR code also carries the whole fingerprint and the
//! address: `p1spair://192.168.1.20:8766/7K2QF-9XWBD-M3T8C-RP4VA?fp=<hex>`.
//!
//! After pairing the iPad keeps the full fingerprint and refuses any other
//! certificate, and the server gives it a random 256-bit device token that
//! it stores only as a hash.

use crate::{Error, Result};

/// The server's default port. The plain slice server used 8765.
pub const DEFAULT_PORT: u16 = 8766;
pub const PAIR_PATH: &str = "/v1/pair";
pub const DETECT_PATH: &str = "/v1/detect/frame";
pub const SCHEME: &str = "p1spair";
/// Characters in a pairing code, not counting the dashes.
pub const CODE_LEN: usize = 20;
/// Bits of the fingerprint the code carries.
pub const PREFIX_BITS: u32 = 50;

const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";

/// What the iPad knows after reading a QR code or a typed code.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Ticket {
    /// From the QR code, or `None` when the person typed only the code.
    pub host: Option<String>,
    pub port: Option<u16>,
    /// The code, upper case with dashes, as the server printed it.
    pub code: String,
    /// The first 50 bits of the certificate fingerprint.
    pub prefix: u64,
    /// The one-time secret.
    pub secret: u64,
    /// The whole fingerprint, lower-case hex, from a QR code.
    pub fingerprint: Option<String>,
}

impl Ticket {
    /// The certificate the iPad sees during pairing is the one the code was
    /// made for.
    pub fn accepts(&self, fingerprint_hex: &str) -> bool {
        let fp = fingerprint_hex.to_ascii_lowercase();
        if let Some(full) = &self.fingerprint {
            return constant_eq(full.as_bytes(), fp.as_bytes());
        }
        match fingerprint_prefix(&fp) {
            Some(p) => p == self.prefix,
            None => false,
        }
    }

    /// `https://host:port`, when the address is known.
    pub fn url(&self) -> Option<String> {
        let host = self.host.as_ref()?;
        let port = self.port.unwrap_or(DEFAULT_PORT);
        Some(if host.contains(':') {
            format!("https://[{host}]:{port}")
        } else {
            format!("https://{host}:{port}")
        })
    }
}

/// Compare without stopping at the first difference.
pub fn constant_eq(a: &[u8], b: &[u8]) -> bool {
    let mut diff = u8::from(a.len() != b.len());
    for (x, y) in a.iter().zip(b) {
        diff |= x ^ y;
    }
    diff == 0
}

/// The first 50 bits of a hex fingerprint.
pub fn fingerprint_prefix(hex: &str) -> Option<u64> {
    let hex = hex.trim();
    if hex.len() < 16 || !hex.is_ascii() {
        return None;
    }
    let top = u64::from_str_radix(&hex[..16], 16).ok()?;
    Some(top >> (64 - PREFIX_BITS))
}

/// The code for a fingerprint and a secret (the low 50 bits are used).
pub fn make_code(fingerprint_hex: &str, secret: u64) -> Option<String> {
    let prefix = fingerprint_prefix(fingerprint_hex)?;
    let mask = (1u64 << PREFIX_BITS) - 1;
    let value: u128 = (u128::from(prefix) << PREFIX_BITS) | u128::from(secret & mask);
    let mut chars = Vec::with_capacity(CODE_LEN + 3);
    for i in 0..CODE_LEN {
        if i > 0 && i % 5 == 0 {
            chars.push(b'-');
        }
        let shift = 5 * (CODE_LEN - 1 - i);
        chars.push(ALPHABET[((value >> shift) & 31) as usize]);
    }
    Some(String::from_utf8(chars).unwrap())
}

/// Split a code into (fingerprint prefix, secret). Accepts lower case,
/// spaces or dashes anywhere, and the usual look-alikes (O for 0, I and L
/// for 1).
pub fn decode_code(input: &str) -> Option<(u64, u64)> {
    let mut value: u128 = 0;
    let mut n = 0;
    for c in input.chars() {
        if c == '-' || c.is_whitespace() {
            continue;
        }
        let c = match c.to_ascii_uppercase() {
            'O' => '0',
            'I' | 'L' => '1',
            other => other,
        };
        let digit = ALPHABET.iter().position(|&a| a as char == c)? as u128;
        n += 1;
        if n > CODE_LEN {
            return None;
        }
        value = (value << 5) | digit;
    }
    if n != CODE_LEN {
        return None;
    }
    let mask = (1u128 << PREFIX_BITS) - 1;
    Some(((value >> PREFIX_BITS) as u64, (value & mask) as u64))
}

/// Read what the person scanned or typed: a `p1spair://` link, or a bare
/// code (the address then comes from a separate field).
pub fn parse(input: &str) -> Result<Ticket> {
    let s = input.trim();
    let bad = || {
        Error::Invalid(
            "that isn't a pairing code. Run `p1s-server pair` on your computer and scan the QR code or type the 20 characters"
                .into(),
        )
    };
    let (host, port, code_part, fingerprint) = match s.split_once("://") {
        Some((scheme, rest)) => {
            if !scheme.eq_ignore_ascii_case(SCHEME) {
                return Err(bad());
            }
            let (path, query) = rest.split_once('?').unwrap_or((rest, ""));
            let (authority, code) = path.split_once('/').ok_or_else(bad)?;
            let (host, port) = split_host_port(authority).ok_or_else(bad)?;
            let mut fp = None;
            for pair in query.split('&') {
                if let Some(v) = pair.strip_prefix("fp=") {
                    let v = v.to_ascii_lowercase();
                    if v.len() != 64 || !v.bytes().all(|b| b.is_ascii_hexdigit()) {
                        return Err(bad());
                    }
                    fp = Some(v);
                }
            }
            (Some(host), Some(port), code.to_string(), fp)
        }
        None => (None, None, s.to_string(), None),
    };
    let (prefix, secret) = decode_code(&code_part).ok_or_else(bad)?;
    if let Some(fp) = &fingerprint {
        if fingerprint_prefix(fp) != Some(prefix) {
            return Err(bad());
        }
    }
    let code = make_code_from_parts(prefix, secret);
    Ok(Ticket {
        host,
        port,
        code,
        prefix,
        secret,
        fingerprint,
    })
}

fn make_code_from_parts(prefix: u64, secret: u64) -> String {
    // Re-encode through a fake fingerprint that has the same top bits.
    let top = prefix << (64 - PREFIX_BITS);
    make_code(&format!("{top:016x}"), secret).unwrap()
}

fn split_host_port(authority: &str) -> Option<(String, u16)> {
    let (host, port) = if let Some(rest) = authority.strip_prefix('[') {
        let (h, after) = rest.split_once(']')?;
        let port = match after.strip_prefix(':') {
            Some(p) => p.parse().ok()?,
            None if after.is_empty() => DEFAULT_PORT,
            None => return None,
        };
        (h.to_string(), port)
    } else {
        match authority.rsplit_once(':') {
            Some((h, p)) => (h.to_string(), p.parse().ok()?),
            None => (authority.to_string(), DEFAULT_PORT),
        }
    };
    let ok = !host.is_empty()
        && host.len() <= 253
        && host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | ':' | '%'));
    ok.then_some((host, port))
}

/// The link a QR code carries.
pub fn qr_link(host: &str, port: u16, code: &str, fingerprint_hex: &str) -> String {
    let host = if host.contains(':') {
        format!("[{host}]")
    } else {
        host.to_string()
    };
    format!(
        "{SCHEME}://{host}:{port}/{code}?fp={}",
        fingerprint_hex.to_ascii_lowercase()
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    const FP: &str = "9f3a6c01d2e4b5a69788796a5b4c3d2e1f00112233445566778899aabbccddee";

    #[test]
    fn codes_round_trip() {
        let code = make_code(FP, 0x2_dead_beef_cafe).unwrap();
        assert_eq!(code.len(), 23);
        assert_eq!(code.matches('-').count(), 3);
        let (prefix, secret) = decode_code(&code).unwrap();
        assert_eq!(prefix, fingerprint_prefix(FP).unwrap());
        assert_eq!(secret, 0x2_dead_beef_cafe & ((1 << 50) - 1));
        // Typed sloppily.
        let sloppy = code
            .to_lowercase()
            .replace('-', " ")
            .replace('0', "o")
            .replace('1', "l");
        assert_eq!(decode_code(&sloppy), Some((prefix, secret)));
        assert_eq!(decode_code(&code[..20]), None);
        assert_eq!(decode_code(&format!("{code}A")), None);
        assert_eq!(decode_code("UUUUU-UUUUU-UUUUU-UUUUU"), None, "U isn't in the alphabet");
    }

    #[test]
    fn tickets_check_the_certificate() {
        let code = make_code(FP, 12345).unwrap();
        let typed = parse(&code).unwrap();
        assert_eq!(typed.host, None);
        assert!(typed.accepts(FP));
        assert!(typed.accepts(&FP.to_uppercase()));
        let mut other = FP.to_string();
        other.replace_range(..1, "8");
        assert!(!typed.accepts(&other));
        // The prefix covers 50 bits: a change in bit 51 isn't seen by a typed
        // code, but is by the QR code's full fingerprint.
        let mut late = FP.to_string();
        late.replace_range(20..21, "0");
        assert!(typed.accepts(&late));

        let link = qr_link("192.168.1.20", 8766, &code, FP);
        let scanned = parse(&link).unwrap();
        assert_eq!(scanned.host.as_deref(), Some("192.168.1.20"));
        assert_eq!(scanned.port, Some(8766));
        assert_eq!(scanned.url().as_deref(), Some("https://192.168.1.20:8766"));
        assert_eq!(scanned.code, code);
        assert!(scanned.accepts(FP));
        assert!(!scanned.accepts(&late));

        let v6 = parse(&qr_link("fe80::1", 9000, &code, FP)).unwrap();
        assert_eq!(v6.url().as_deref(), Some("https://[fe80::1]:9000"));
    }

    #[test]
    fn bad_input_is_refused() {
        let code = make_code(FP, 7).unwrap();
        for bad in [
            "".to_string(),
            "hello".into(),
            format!("https://1.2.3.4/{code}"),
            format!("p1spair://1.2.3.4:8766/{code}?fp=abc"),
            format!("p1spair://bad host:1/{code}"),
            // The fingerprint and the code disagree.
            format!("p1spair://1.2.3.4:8766/{code}?fp={}", "0".repeat(64)),
        ] {
            assert!(parse(&bad).is_err(), "{bad}");
        }
    }
}
