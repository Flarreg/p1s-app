//! Paired iPads and the pairing ticket that adds one.
//!
//! `devices.json` holds each paired device's name, when it paired and the
//! SHA-256 of its token. The token itself is only ever on the iPad.
//!
//! `pairing.json` is written by `p1s-server pair` while the service runs and
//! read by the service when an iPad asks to pair. It holds the one-time
//! secret, when it runs out and how many wrong tries are left.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

/// A pairing code is good for this long.
pub const PAIRING_SECONDS: u64 = 10 * 60;
/// Wrong secrets allowed before the code stops working.
pub const PAIRING_TRIES: u32 = 5;
/// More than this many paired devices is a mistake.
pub const MAX_DEVICES: usize = 32;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Device {
    pub name: String,
    pub token_sha256: String,
    pub paired_unix: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct Pairing {
    pub secret: u64,
    pub expires_unix: u64,
    pub tries_left: u32,
}

pub fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

fn random_bytes<const N: usize>() -> std::io::Result<[u8; N]> {
    let mut b = [0u8; N];
    getrandom::getrandom(&mut b).map_err(|e| std::io::Error::other(e.to_string()))?;
    Ok(b)
}

/// Write a file that only this user can read, by writing a temporary file
/// and renaming it over the old one, so a crash never leaves half a file.
pub fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let dir = path.parent().unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;
    let tmp = path.with_extension("tmp");
    {
        let mut opts = std::fs::OpenOptions::new();
        opts.write(true).create(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        use std::io::Write;
        let mut f = opts.open(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
    }
    std::fs::rename(&tmp, path)
}

/// The paired devices, stored in `dir/devices.json`.
pub struct DeviceStore {
    dir: PathBuf,
    devices: Vec<Device>,
}

/// Why pairing failed, as the iPad is told.
#[derive(Debug, PartialEq, Eq)]
pub enum PairError {
    NoCode,
    Expired,
    Wrong { tries_left: u32 },
    TooMany,
    Io(String),
}

impl PairError {
    pub fn message(&self) -> String {
        match self {
            PairError::NoCode => "no pairing code is open. Run `p1s-server pair` on the computer first".into(),
            PairError::Expired => "that pairing code ran out. Run `p1s-server pair` again for a new one".into(),
            PairError::Wrong { tries_left: 0 } => {
                "wrong code, and that code no longer works. Run `p1s-server pair` again".into()
            }
            PairError::Wrong { tries_left } => format!("wrong code. {tries_left} tries left"),
            PairError::TooMany => {
                format!("{MAX_DEVICES} devices are paired already. Remove some with `p1s-server unpair`")
            }
            PairError::Io(e) => format!("the server couldn't save the pairing: {e}"),
        }
    }
}

impl DeviceStore {
    pub fn open(dir: &Path) -> Self {
        let devices = std::fs::read(dir.join("devices.json"))
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .unwrap_or_default();
        Self {
            dir: dir.to_path_buf(),
            devices,
        }
    }

    pub fn devices(&self) -> &[Device] {
        &self.devices
    }

    fn save(&self) -> std::io::Result<()> {
        let json = serde_json::to_vec_pretty(&self.devices).map_err(std::io::Error::other)?;
        write_private(&self.dir.join("devices.json"), &json)
    }

    /// Reload from disk, so `unpair` run from a terminal takes effect in the
    /// running service at once.
    pub fn reload(&mut self) {
        *self = Self::open(&self.dir);
    }

    /// The device this bearer token belongs to.
    pub fn check(&self, token: &str) -> Option<&Device> {
        let token = token.trim();
        if token.len() < 32 {
            return None;
        }
        let hash = sha256_hex(token.as_bytes());
        // Compare every entry in full so the time taken says nothing.
        let mut found = None;
        for d in &self.devices {
            if p1s_explore::pairing::constant_eq(d.token_sha256.as_bytes(), hash.as_bytes()) {
                found = Some(d);
            }
        }
        found
    }

    /// Open a pairing code. Returns the secret to put in the code.
    pub fn open_pairing(&self) -> std::io::Result<u64> {
        let secret = u64::from_le_bytes(random_bytes::<8>()?) & ((1 << p1s_explore::pairing::PREFIX_BITS) - 1);
        let p = Pairing {
            secret,
            expires_unix: now_unix() + PAIRING_SECONDS,
            tries_left: PAIRING_TRIES,
        };
        let json = serde_json::to_vec(&p).map_err(std::io::Error::other)?;
        write_private(&self.dir.join("pairing.json"), &json)?;
        Ok(secret)
    }

    pub fn close_pairing(&self) {
        let _ = std::fs::remove_file(self.dir.join("pairing.json"));
    }

    /// An iPad sent `secret`. On success the device is saved and its new
    /// token returned.
    pub fn pair(&mut self, secret: u64, device_name: &str) -> Result<String, PairError> {
        let path = self.dir.join("pairing.json");
        let mut p: Pairing = std::fs::read(&path)
            .ok()
            .and_then(|b| serde_json::from_slice(&b).ok())
            .ok_or(PairError::NoCode)?;
        if now_unix() > p.expires_unix || p.tries_left == 0 {
            self.close_pairing();
            return Err(PairError::Expired);
        }
        let ok = p1s_explore::pairing::constant_eq(&secret.to_le_bytes(), &p.secret.to_le_bytes());
        if !ok {
            p.tries_left -= 1;
            if p.tries_left == 0 {
                self.close_pairing();
            } else {
                let json = serde_json::to_vec(&p).map_err(|e| PairError::Io(e.to_string()))?;
                write_private(&path, &json).map_err(|e| PairError::Io(e.to_string()))?;
            }
            return Err(PairError::Wrong {
                tries_left: p.tries_left,
            });
        }
        // One use only, whatever happens next.
        self.close_pairing();
        self.reload();
        if self.devices.len() >= MAX_DEVICES {
            return Err(PairError::TooMany);
        }
        let token: String = random_bytes::<32>()
            .map_err(|e| PairError::Io(e.to_string()))?
            .iter()
            .map(|b| format!("{b:02x}"))
            .collect();
        let name = clean_name(device_name);
        self.devices.push(Device {
            name,
            token_sha256: sha256_hex(token.as_bytes()),
            paired_unix: now_unix(),
        });
        self.save().map_err(|e| PairError::Io(e.to_string()))?;
        Ok(token)
    }

    /// Remove devices whose name matches (case-insensitive), or all.
    pub fn unpair(&mut self, name: Option<&str>) -> std::io::Result<usize> {
        self.reload();
        let before = self.devices.len();
        match name {
            Some(n) => self.devices.retain(|d| !d.name.eq_ignore_ascii_case(n)),
            None => self.devices.clear(),
        }
        self.save()?;
        Ok(before - self.devices.len())
    }
}

/// A device name safe to print and store: printable, at most 60 characters.
pub fn clean_name(name: &str) -> String {
    let s: String = name
        .chars()
        .filter(|c| !c.is_control())
        .take(60)
        .collect::<String>()
        .trim()
        .to_string();
    if s.is_empty() {
        "iPad".into()
    } else {
        s
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing_is_one_use_and_limited() {
        let dir = tempfile::tempdir().unwrap();
        let mut store = DeviceStore::open(dir.path());
        assert_eq!(store.pair(1, "x"), Err(PairError::NoCode));

        let secret = store.open_pairing().unwrap();
        assert!(secret < 1 << 50);
        assert_eq!(store.pair(secret ^ 1, "x"), Err(PairError::Wrong { tries_left: 4 }));
        let token = store.pair(secret, "Kitchen iPad\n").unwrap();
        assert_eq!(token.len(), 64);
        assert_eq!(store.devices().len(), 1);
        assert_eq!(store.devices()[0].name, "Kitchen iPad");
        assert!(!store.devices()[0].token_sha256.contains(&token));
        // Used up.
        assert_eq!(store.pair(secret, "again"), Err(PairError::NoCode));
        // Saved and checkable from a fresh store.
        let fresh = DeviceStore::open(dir.path());
        assert_eq!(fresh.check(&token).map(|d| d.name.as_str()), Some("Kitchen iPad"));
        assert!(fresh.check("not the token at all, but long enough").is_none());
        assert!(fresh.check("").is_none());

        // Five wrong tries close a code.
        let secret = store.open_pairing().unwrap();
        for left in (0..5).rev() {
            assert_eq!(store.pair(secret ^ 2, "x"), Err(PairError::Wrong { tries_left: left }));
        }
        assert_eq!(store.pair(secret, "x"), Err(PairError::NoCode));

        // An expired code.
        store.open_pairing().unwrap();
        let path = dir.path().join("pairing.json");
        let mut p: Pairing = serde_json::from_slice(&std::fs::read(&path).unwrap()).unwrap();
        p.expires_unix = 1;
        std::fs::write(&path, serde_json::to_vec(&p).unwrap()).unwrap();
        assert_eq!(store.pair(p.secret, "x"), Err(PairError::Expired));

        assert_eq!(store.unpair(Some("kitchen ipad")).unwrap(), 1);
        assert!(DeviceStore::open(dir.path()).check(&token).is_none());
    }

    #[cfg(unix)]
    #[test]
    fn files_are_private() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let store = DeviceStore::open(dir.path());
        store.open_pairing().unwrap();
        let mode = std::fs::metadata(dir.path().join("pairing.json"))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o077, 0);
    }
}
