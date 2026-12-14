#![recursion_limit = "256"]
//! A simulated P1S for development and tests.
//!
//! [`MockPrinter::start`] opens three TLS servers with a self-signed
//! certificate, the way the real printer does in LAN Only + Developer Mode:
//!
//! - MQTT (default port 8883): login `bblp` / access code, `device/{serial}/report`
//!   and `device/{serial}/request`, a full snapshot on `pushall`, deltas on a
//!   timer, and acknowledgements for commands.
//! - FTPS (default 990): implicit TLS, passive mode, and like the real
//!   printer's server it refuses data connections that don't resume the
//!   control connection's TLS session.
//! - Camera (default 6000): the 80-byte auth packet, then JPEG frames.
//!
//! The simulation is approximate: temperatures drift toward their targets,
//! a started job advances a percent per tick and finishes. It exists to prove
//! the app's plumbing, not to reproduce every firmware behaviour.

mod camera;
mod ftps;
mod mqtt;
mod sim;

use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rustls::pki_types::{CertificateDer, PrivateKeyDer, PrivatePkcs8KeyDer};
use sha2::{Digest, Sha256};
use tokio::net::TcpListener;
use tokio::sync::broadcast;
use tokio::task::JoinHandle;
use tokio_rustls::TlsAcceptor;

pub use sim::SimState;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("I/O: {0}")]
    Io(#[from] std::io::Error),
    #[error("certificate: {0}")]
    Cert(String),
}

/// A certificate and key in DER form.
#[derive(Clone)]
pub struct Identity {
    pub cert_der: Vec<u8>,
    pub key_der: Vec<u8>,
}

impl Identity {
    /// A fresh self-signed certificate naming the serial, like the printer's.
    pub fn generate(serial: &str) -> Result<Self, Error> {
        let names = vec![serial.to_string(), "localhost".to_string()];
        let ck = rcgen::generate_simple_self_signed(names).map_err(|e| Error::Cert(e.to_string()))?;
        Ok(Self {
            cert_der: ck.cert.der().to_vec(),
            key_der: ck.key_pair.serialize_der(),
        })
    }

    pub fn fingerprint_hex(&self) -> String {
        hex::encode(Sha256::digest(&self.cert_der))
    }
}

#[derive(Clone)]
pub struct MockConfig {
    pub serial: String,
    pub access_code: String,
    pub bind: String,
    pub mqtt_port: u16,
    pub ftps_port: u16,
    pub camera_port: u16,
    /// Simulation step; tests use a few milliseconds.
    pub tick: Duration,
    /// Percent of a job done per tick.
    pub progress_per_tick: u32,
    pub camera_interval: Duration,
    /// Refuse FTPS data connections that don't resume the TLS session.
    pub require_tls_reuse: bool,
    /// Accept only TLS 1.3, to test clients' fallback paths.
    pub tls13_only: bool,
    pub identity: Option<Identity>,
}

impl MockConfig {
    /// Ephemeral ports on localhost, fast simulation: good for tests.
    pub fn for_tests() -> Self {
        Self {
            serial: "01P00A000000001".into(),
            access_code: "12345678".into(),
            bind: "127.0.0.1".into(),
            mqtt_port: 0,
            ftps_port: 0,
            camera_port: 0,
            tick: Duration::from_millis(20),
            progress_per_tick: 5,
            camera_interval: Duration::from_millis(50),
            require_tls_reuse: true,
            tls13_only: false,
            identity: None,
        }
    }
}

/// Shared between the servers.
pub(crate) struct Shared {
    pub cfg: MockConfig,
    pub sim: Mutex<SimState>,
    /// Payloads published on the report topic.
    pub reports: broadcast::Sender<Vec<u8>>,
    /// Set when the printer "powers off", ending every open connection.
    pub shutdown: tokio::sync::watch::Sender<bool>,
    /// MQTT sessions numbered below this go silent: they stay open but
    /// nothing is read or written, like a link that died while an iPad slept.
    pub silent_below: std::sync::atomic::AtomicU64,
    pub next_session: std::sync::atomic::AtomicU64,
}

impl Shared {
    /// Run a connection handler until it ends or the printer shuts down.
    pub(crate) fn spawn_conn<F>(self: &Arc<Self>, fut: F)
    where
        F: std::future::Future<Output = ()> + Send + 'static,
    {
        let mut off = self.shutdown.subscribe();
        tokio::spawn(async move {
            tokio::select! {
                _ = fut => {}
                _ = off.wait_for(|v| *v) => {}
            }
        });
    }
}

/// A running simulated printer. Stops when dropped.
pub struct MockPrinter {
    pub serial: String,
    pub access_code: String,
    pub mqtt_addr: SocketAddr,
    pub ftps_addr: SocketAddr,
    pub camera_addr: SocketAddr,
    /// SHA-256 of the certificate, hex.
    pub fingerprint: String,
    shared: Arc<Shared>,
    tasks: Vec<JoinHandle<()>>,
}

impl Drop for MockPrinter {
    fn drop(&mut self) {
        self.shared.shutdown.send_replace(true);
        for t in &self.tasks {
            t.abort();
        }
    }
}

impl MockPrinter {
    pub async fn start(mut cfg: MockConfig) -> Result<Self, Error> {
        let identity = match cfg.identity.take() {
            Some(i) => i,
            None => Identity::generate(&cfg.serial)?,
        };
        let fingerprint = identity.fingerprint_hex();
        let acceptor = acceptor(&identity, cfg.tls13_only)?;

        let mqtt = TcpListener::bind((cfg.bind.as_str(), cfg.mqtt_port)).await?;
        let ftps = TcpListener::bind((cfg.bind.as_str(), cfg.ftps_port)).await?;
        let cam = TcpListener::bind((cfg.bind.as_str(), cfg.camera_port)).await?;
        let (mqtt_addr, ftps_addr, camera_addr) = (mqtt.local_addr()?, ftps.local_addr()?, cam.local_addr()?);
        let (reports, _) = broadcast::channel(512);
        let (shutdown, _) = tokio::sync::watch::channel(false);
        let shared = Arc::new(Shared {
            cfg: cfg.clone(),
            sim: Mutex::new(SimState::new()),
            reports,
            shutdown,
            silent_below: std::sync::atomic::AtomicU64::new(0),
            next_session: std::sync::atomic::AtomicU64::new(0),
        });

        let tasks = vec![
            tokio::spawn(mqtt::serve(mqtt_addr, mqtt, acceptor.clone(), shared.clone())),
            tokio::spawn(ftps::serve(ftps, acceptor.clone(), shared.clone())),
            tokio::spawn(camera::serve(camera_addr, cam, acceptor, shared.clone())),
            tokio::spawn(sim::run(shared.clone())),
        ];
        Ok(Self {
            serial: cfg.serial.clone(),
            access_code: cfg.access_code.clone(),
            mqtt_addr,
            ftps_addr,
            camera_addr,
            fingerprint,
            shared,
            tasks,
        })
    }

    /// Make every open MQTT connection go silent without closing it, as when
    /// a Wi-Fi link dies under a sleeping device. New connections work.
    pub fn silence_open_connections(&self) {
        use std::sync::atomic::Ordering;
        let next = self.shared.next_session.load(Ordering::SeqCst);
        self.shared.silent_below.store(next, Ordering::SeqCst);
    }

    /// Number of MQTT connections accepted so far.
    pub fn mqtt_sessions(&self) -> u64 {
        self.shared.next_session.load(std::sync::atomic::Ordering::SeqCst)
    }

    /// A copy of the simulated printer state.
    pub fn state(&self) -> SimState {
        self.shared.sim.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }

    /// Put a file on the simulated SD card.
    pub fn put_file(&self, name: &str, bytes: Vec<u8>) {
        self.shared
            .sim
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .files
            .insert(name.trim_start_matches('/').to_string(), bytes);
    }

    /// Change the simulated state directly, e.g. to inject an error.
    pub fn with_state<R>(&self, f: impl FnOnce(&mut SimState) -> R) -> R {
        f(&mut self.shared.sim.lock().unwrap_or_else(|e| e.into_inner()))
    }
}

const TLS13_ONLY: &[&rustls::SupportedProtocolVersion] = &[&rustls::version::TLS13];
const BOTH: &[&rustls::SupportedProtocolVersion] = &[&rustls::version::TLS13, &rustls::version::TLS12];

fn acceptor(id: &Identity, tls13_only: bool) -> Result<TlsAcceptor, Error> {
    #[allow(deprecated)]
    let provider = Arc::new(rustls::crypto::ring::default_provider());
    let cert = CertificateDer::from(id.cert_der.clone());
    let key = PrivateKeyDer::Pkcs8(PrivatePkcs8KeyDer::from(id.key_der.clone()));
    let config = rustls::ServerConfig::builder_with_provider(provider)
        .with_protocol_versions(if tls13_only { TLS13_ONLY } else { BOTH })
        .map_err(|e| Error::Cert(e.to_string()))?
        .with_no_client_auth()
        .with_single_cert(vec![cert], key)
        .map_err(|e| Error::Cert(e.to_string()))?;
    Ok(TlsAcceptor::from(Arc::new(config)))
}
