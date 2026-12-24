//! A long-lived MQTT connection to one Bambu printer.
//!
//! [`PrinterClient::connect`] spawns a task that keeps the connection up,
//! reconnecting with backoff, subscribes to the report topic, asks for a full
//! snapshot on every (re)connect and folds status into a [`StatusStore`].
//! Consumers watch [`PrinterClient::status`] and [`PrinterClient::connection`]
//! or subscribe to the raw [`Event`] stream.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use bambu_proto::{Ack, Command, ModuleVersion, PrinterStatus, Report, StatusStore, ValidationError};
use bambu_tls::CertPin;
use rumqttc::{
    AsyncClient, ConnectReturnCode, ConnectionError, EventLoop, MqttOptions, Packet, QoS, TlsConfiguration, Transport,
};
use serde_json::Value;
use tokio::sync::{broadcast, oneshot, watch, Notify};
use tokio::task::JoinHandle;

/// Everything needed to reach a printer on the local network.
#[derive(Debug, Clone)]
pub struct PrinterConfig {
    pub host: String,
    pub serial: String,
    pub access_code: String,
    pub port: u16,
    pub pin: CertPin,
}

impl PrinterConfig {
    pub fn new(host: impl Into<String>, serial: impl Into<String>, access_code: impl Into<String>) -> Self {
        Self {
            host: host.into(),
            serial: serial.into(),
            access_code: access_code.into(),
            port: bambu_proto::ports::MQTT,
            pin: CertPin::trust_on_first_use(),
        }
    }
}

/// State of the MQTT link.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Connection {
    Connecting,
    Connected,
    /// Lost the link; the client keeps retrying.
    Reconnecting {
        reason: String,
        attempt: u32,
    },
    /// Stopped for good: wrong access code, changed certificate, or closed.
    Failed(FatalReason),
    Closed,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FatalReason {
    /// The printer refused the user name or access code.
    BadAccessCode,
    /// The printer presented a different certificate from the pinned one.
    CertificateChanged(String),
}

impl std::fmt::Display for FatalReason {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::BadAccessCode => f.write_str(
                "the printer turned down the access code. It changes every time LAN Only Mode or Developer Mode is switched, so read it again on the printer's WLAN page and enter it here. If it matches, restart the printer",
            ),
            Self::CertificateChanged(msg) => f.write_str(msg),
        }
    }
}

/// Things that happen on the connection.
#[derive(Debug, Clone)]
pub enum Event {
    Connection(Connection),
    Status(Arc<PrinterStatus>),
    Ack(Ack),
    Version(Vec<ModuleVersion>),
    /// A message the protocol model doesn't know yet.
    Unknown(Value),
}

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    Invalid(#[from] ValidationError),
    #[error("not connected to the printer")]
    NotConnected,
    #[error("the printer didn't answer within {0:?}; the command may still have worked")]
    Timeout(Duration),
    #[error("the printer refused `{command}`: {reason}")]
    Refused { command: String, reason: String },
    #[error("MQTT client error: {0}")]
    Client(#[from] rumqttc::ClientError),
    #[error("connection closed")]
    Closed,
}

struct Shared {
    store: Mutex<StatusStore>,
    status_tx: watch::Sender<Arc<PrinterStatus>>,
    conn_tx: watch::Sender<Connection>,
    events: broadcast::Sender<Event>,
    pending: Mutex<HashMap<u64, (&'static str, oneshot::Sender<Ack>)>>,
    raw_tx: watch::Sender<Arc<Value>>,
    /// When the printer last sent anything on the report topic.
    last_message: Mutex<Option<Instant>>,
    /// Wakes the run loop: ends a backoff wait, or forces a fresh connection.
    kick: Notify,
}

/// Handle to a running connection. Cloning is cheap; the connection closes
/// when [`PrinterClient::close`] is called or every handle is dropped.
#[derive(Clone)]
pub struct PrinterClient {
    inner: Arc<Inner>,
}

struct Inner {
    client: AsyncClient,
    request_topic: String,
    shared: Arc<Shared>,
    seq: AtomicU64,
    task: Mutex<Option<JoinHandle<()>>>,
    status_rx: watch::Receiver<Arc<PrinterStatus>>,
    conn_rx: watch::Receiver<Connection>,
    raw_rx: watch::Receiver<Arc<Value>>,
}

impl Drop for Inner {
    fn drop(&mut self) {
        if let Some(t) = self.task.lock().unwrap_or_else(|e| e.into_inner()).take() {
            t.abort();
        }
    }
}

/// Status messages can be tens of kilobytes (AMS data, HMS lists).
const MAX_PACKET: usize = 1024 * 1024;
const KEEP_ALIVE: Duration = Duration::from_secs(30);

impl PrinterClient {
    /// Start connecting. Returns immediately; watch [`Self::connection`].
    pub fn connect(config: PrinterConfig) -> Self {
        let client_id = format!(
            "p1s-app-{:x}",
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_nanos() as u64)
                .unwrap_or(0)
        );
        let mut opts = MqttOptions::new(client_id, config.host.clone(), config.port);
        opts.set_credentials(bambu_proto::LAN_USERNAME, config.access_code.clone())
            .set_keep_alive(KEEP_ALIVE)
            .set_clean_session(true)
            .set_max_packet_size(MAX_PACKET, MAX_PACKET)
            .set_transport(Transport::tls_with_config(TlsConfiguration::Rustls(
                bambu_tls::client_config(config.pin.clone()),
            )));
        let (client, eventloop) = AsyncClient::new(opts, 64);

        let (status_tx, status_rx) = watch::channel(Arc::new(PrinterStatus::default()));
        let (conn_tx, conn_rx) = watch::channel(Connection::Connecting);
        let (raw_tx, raw_rx) = watch::channel(Arc::new(Value::Null));
        let (events, _) = broadcast::channel(256);
        let shared = Arc::new(Shared {
            store: Mutex::new(StatusStore::new()),
            status_tx,
            conn_tx,
            events,
            pending: Mutex::new(HashMap::new()),
            raw_tx,
            last_message: Mutex::new(None),
            kick: Notify::new(),
        });

        let report_topic = bambu_proto::report_topic(&config.serial);
        let request_topic = bambu_proto::request_topic(&config.serial);
        let task = tokio::spawn(run(
            eventloop,
            client.clone(),
            shared.clone(),
            report_topic,
            request_topic.clone(),
        ));

        Self {
            inner: Arc::new(Inner {
                client,
                request_topic,
                shared,
                seq: AtomicU64::new(1),
                task: Mutex::new(Some(task)),
                status_rx,
                conn_rx,
                raw_rx,
            }),
        }
    }

    /// Latest merged status; changes every time the printer reports.
    pub fn status(&self) -> watch::Receiver<Arc<PrinterStatus>> {
        self.inner.status_rx.clone()
    }

    /// Merged raw JSON, for debugging screens.
    pub fn raw_status(&self) -> watch::Receiver<Arc<Value>> {
        self.inner.raw_rx.clone()
    }

    pub fn connection(&self) -> watch::Receiver<Connection> {
        self.inner.conn_rx.clone()
    }

    pub fn events(&self) -> broadcast::Receiver<Event> {
        self.inner.shared.events.subscribe()
    }

    /// Wait until connected, or until the connection fails for good.
    pub async fn wait_connected(&self, timeout: Duration) -> Result<(), Connection> {
        let mut rx = self.connection();
        let res = tokio::time::timeout(timeout, async {
            loop {
                let c = rx.borrow_and_update().clone();
                match c {
                    Connection::Connected => return Ok(()),
                    Connection::Failed(_) | Connection::Closed => return Err(c),
                    _ => {}
                }
                if rx.changed().await.is_err() {
                    return Err(Connection::Closed);
                }
            }
        })
        .await;
        res.unwrap_or_else(|_| Err(rx.borrow().clone()))
    }

    /// Wait for the first full status after connecting.
    pub async fn wait_for_status(&self, timeout: Duration) -> Option<Arc<PrinterStatus>> {
        let mut rx = self.status();
        tokio::time::timeout(timeout, async {
            loop {
                if self
                    .inner
                    .shared
                    .store
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .update_count()
                    > 0
                {
                    return Some(rx.borrow_and_update().clone());
                }
                rx.changed().await.ok()?;
            }
        })
        .await
        .ok()
        .flatten()
    }

    /// Validate and send a command without waiting for the printer's answer.
    /// Returns the sequence id used.
    pub async fn send(&self, cmd: &Command) -> Result<u64, Error> {
        cmd.validate()?;
        let seq = self.inner.seq.fetch_add(1, Ordering::Relaxed);
        self.publish(cmd, seq).await?;
        Ok(seq)
    }

    async fn publish(&self, cmd: &Command, seq: u64) -> Result<(), Error> {
        if *self.inner.conn_rx.borrow() != Connection::Connected {
            return Err(Error::NotConnected);
        }
        if matches!(cmd, Command::PushAll) {
            self.inner
                .shared
                .store
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .expect_snapshot();
        }
        let payload = serde_json::to_vec(&cmd.to_json(seq)).expect("command JSON serializes");
        // At-most-once: a command queued while offline must not fire later.
        // try_publish, not publish: while the run loop waits out a backoff
        // it doesn't drain the request channel, and awaiting room in it
        // would leave the caller hanging with no timeout.
        self.inner
            .client
            .try_publish(&self.inner.request_topic, QoS::AtMostOnce, false, payload)?;
        tracing::debug!(seq, command = cmd.name(), "sent");
        Ok(())
    }

    /// Send a command and wait for the printer to acknowledge it.
    ///
    /// Not every firmware acknowledges every command; on [`Error::Timeout`]
    /// check the status instead of assuming failure.
    pub async fn send_and_confirm(&self, cmd: &Command, timeout: Duration) -> Result<Ack, Error> {
        cmd.validate()?;
        let (tx, rx) = oneshot::channel();
        // Register before publishing so a fast ack can't arrive unclaimed.
        let seq = self.inner.seq.fetch_add(1, Ordering::Relaxed);
        self.inner
            .shared
            .pending
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(seq, (cmd.name(), tx));
        if let Err(e) = self.publish(cmd, seq).await {
            self.inner
                .shared
                .pending
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .remove(&seq);
            return Err(e);
        }
        let res = tokio::time::timeout(timeout, rx).await;
        self.inner
            .shared
            .pending
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .remove(&seq);
        match res {
            Ok(Ok(ack)) if ack.success => Ok(ack),
            Ok(Ok(ack)) => Err(Error::Refused {
                command: ack.command,
                reason: ack.reason.unwrap_or_else(|| "no reason given".into()),
            }),
            Ok(Err(_)) => Err(Error::Closed),
            Err(_) => Err(Error::Timeout(timeout)),
        }
    }

    /// Ask for a fresh full snapshot.
    pub async fn refresh(&self) -> Result<(), Error> {
        self.send(&Command::PushAll).await.map(|_| ())
    }

    /// How long ago the printer last reported anything, if it ever did.
    pub fn last_message_age(&self) -> Option<Duration> {
        self.inner.shared.last_message().map(|t| t.elapsed())
    }

    /// Drop the current link and connect again straight away, skipping any
    /// backoff wait. Does nothing after a fatal failure or [`Self::close`].
    pub fn reconnect_now(&self) {
        if matches!(*self.inner.conn_rx.borrow(), Connection::Failed(_) | Connection::Closed) {
            return;
        }
        self.inner.shared.kick.notify_one();
    }

    /// Call when the app comes back to the foreground or the network changes.
    ///
    /// A link can die silently while a device sleeps, and keep-alive takes up
    /// to a minute to notice. This checks within `probe` instead: if nothing
    /// arrived for `stale_after`, it asks for a full report, and if that
    /// doesn't arrive within `probe` it reconnects at once. While already
    /// reconnecting it skips the backoff wait. Returns `true` when the link
    /// is known to be working afterwards.
    pub async fn wake(&self, stale_after: Duration, probe: Duration) -> bool {
        let conn = self.inner.conn_rx.borrow().clone();
        match conn {
            Connection::Failed(_) | Connection::Closed => return false,
            Connection::Connected => {}
            Connection::Connecting | Connection::Reconnecting { .. } => {
                self.inner.shared.kick.notify_one();
                return false;
            }
        }
        if self.last_message_age().is_some_and(|age| age < stale_after) {
            return true;
        }
        let before = self.inner.shared.last_message();
        if self.refresh().await.is_ok() {
            let deadline = Instant::now() + probe;
            while Instant::now() < deadline {
                if self.inner.shared.last_message() != before {
                    return true;
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        }
        tracing::info!("no answer from the printer; reconnecting");
        self.inner.shared.kick.notify_one();
        false
    }

    /// Disconnect and stop reconnecting.
    pub async fn close(&self) {
        // Bounded: if the connection task is stuck in a backoff wait, the
        // request channel isn't drained and this would never return.
        let _ = tokio::time::timeout(Duration::from_secs(1), self.inner.client.disconnect()).await;
        if let Some(t) = self.inner.task.lock().unwrap_or_else(|e| e.into_inner()).take() {
            t.abort();
        }
        self.inner.shared.set_connection(Connection::Closed);
    }
}

impl Shared {
    fn last_message(&self) -> Option<Instant> {
        *self.last_message.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn set_connection(&self, c: Connection) {
        if *self.conn_tx.borrow() != c {
            self.conn_tx.send_replace(c.clone());
            let _ = self.events.send(Event::Connection(c));
        }
    }

    fn handle_payload(&self, payload: &[u8]) {
        *self.last_message.lock().unwrap_or_else(|e| e.into_inner()) = Some(Instant::now());
        let reports = match Report::parse(payload) {
            Ok(r) => r,
            Err(e) => {
                tracing::warn!(error = %e, "ignoring non-JSON report");
                return;
            }
        };
        for report in reports {
            match report {
                Report::Status(body) => {
                    let (status, raw) = {
                        let mut store = self.store.lock().unwrap_or_else(|e| e.into_inner());
                        store.apply(&body);
                        (Arc::new(store.status()), Arc::new(store.raw().clone()))
                    };
                    self.status_tx.send_replace(status.clone());
                    self.raw_tx.send_replace(raw);
                    let _ = self.events.send(Event::Status(status));
                }
                Report::Ack(ack) => {
                    let waiter = {
                        let mut pending = self.pending.lock().unwrap_or_else(|e| e.into_inner());
                        let key = ack
                            .sequence_id
                            .filter(|s| pending.get(s).is_some_and(|(name, _)| *name == ack.command))
                            .or_else(|| {
                                pending
                                    .iter()
                                    .filter(|(_, (name, _))| *name == ack.command)
                                    .map(|(k, _)| *k)
                                    .min()
                            });
                        key.and_then(|k| pending.remove(&k))
                    };
                    if let Some((_, tx)) = waiter {
                        let _ = tx.send(ack.clone());
                    }
                    let _ = self.events.send(Event::Ack(ack));
                }
                Report::Version(v) => {
                    let _ = self.events.send(Event::Version(v));
                }
                Report::Other(v) => {
                    tracing::trace!(?v, "unknown report");
                    let _ = self.events.send(Event::Unknown(v));
                }
            }
        }
    }
}

async fn run(
    mut eventloop: EventLoop,
    client: AsyncClient,
    shared: Arc<Shared>,
    report_topic: String,
    request_topic: String,
) {
    let mut attempt: u32 = 0;
    loop {
        let polled = tokio::select! {
            r = eventloop.poll() => r,
            _ = shared.kick.notified() => {
                // Throw the link away; the next poll connects afresh. Nothing
                // queued may be sent on the new link (commands are at-most-once).
                eventloop.clean();
                eventloop.pending.clear();
                shared.set_connection(Connection::Reconnecting {
                    reason: "checking the connection".into(),
                    attempt: 0,
                });
                continue;
            }
        };
        match polled {
            Ok(rumqttc::Event::Incoming(Packet::ConnAck(_))) => {
                attempt = 0;
                tracing::info!("connected to printer");
                // try_ variants: this task is the one that drains the request
                // channel, so awaiting room in it here could wait forever.
                if let Err(e) = client.try_subscribe(&report_topic, QoS::AtMostOnce) {
                    tracing::warn!(error = %e, "subscribe failed");
                }
                shared.store.lock().unwrap_or_else(|e| e.into_inner()).expect_snapshot();
                let pushall = serde_json::to_vec(&Command::PushAll.to_json(0)).expect("serializes");
                if let Err(e) = client.try_publish(&request_topic, QoS::AtMostOnce, false, pushall) {
                    tracing::warn!(error = %e, "pushall failed");
                }
                shared.set_connection(Connection::Connected);
            }
            Ok(rumqttc::Event::Incoming(Packet::Publish(p))) if p.topic == report_topic => {
                shared.handle_payload(&p.payload);
            }
            Ok(_) => {}
            Err(e) => {
                if let Some(fatal) = classify_fatal(&e) {
                    tracing::error!(reason = %fatal, "giving up on printer connection");
                    shared.set_connection(Connection::Failed(fatal));
                    return;
                }
                if matches!(e, ConnectionError::RequestsDone) {
                    shared.set_connection(Connection::Closed);
                    return;
                }
                attempt = attempt.saturating_add(1);
                let reason = describe(&e);
                tracing::warn!(attempt, %reason, "printer connection lost");
                shared.set_connection(Connection::Reconnecting { reason, attempt });
                tokio::select! {
                    _ = tokio::time::sleep(backoff(attempt)) => {}
                    _ = shared.kick.notified() => {}
                }
                // A command that slipped into the request channel as the link
                // dropped (sent while the state still read Connected) would
                // otherwise go out on the next link, seconds later.
                discard_queued(&mut eventloop);
            }
        }
    }
}

/// Drops every request waiting to be sent, so nothing queued on a dead link
/// reaches the printer after a reconnect. Only call while disconnected:
/// `clean` also drops the network connection.
fn discard_queued(eventloop: &mut EventLoop) {
    eventloop.clean();
    eventloop.pending.clear();
}

/// 1 s, 2 s, 4 s … capped at 30 s.
fn backoff(attempt: u32) -> Duration {
    Duration::from_secs(1u64 << attempt.saturating_sub(1).min(5)).min(Duration::from_secs(30))
}

fn classify_fatal(e: &ConnectionError) -> Option<FatalReason> {
    if let ConnectionError::ConnectionRefused(code) = e {
        if matches!(
            code,
            ConnectReturnCode::BadUserNamePassword | ConnectReturnCode::NotAuthorized
        ) {
            return Some(FatalReason::BadAccessCode);
        }
    }
    let text = error_chain(e);
    text.contains("printer certificate changed").then(|| {
        let start = text.find("printer certificate changed").unwrap_or(0);
        FatalReason::CertificateChanged(text[start..].to_string())
    })
}

fn error_chain(e: &(dyn std::error::Error + 'static)) -> String {
    let mut s = e.to_string();
    let mut src = e.source();
    while let Some(inner) = src {
        s.push_str(": ");
        s.push_str(&inner.to_string());
        src = inner.source();
    }
    s
}

fn describe(e: &ConnectionError) -> String {
    match e {
        ConnectionError::Io(io) if io.kind() == std::io::ErrorKind::ConnectionRefused => {
            "the printer refused the connection; is LAN Only Mode on and the IP right?".into()
        }
        ConnectionError::NetworkTimeout => "the printer didn't answer in time".into(),
        _ => error_chain(e),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn commands_queued_while_offline_are_dropped_before_reconnecting() {
        let opts = MqttOptions::new("test", "127.0.0.1", 1);
        let (client, mut eventloop) = AsyncClient::new(opts, 8);
        client
            .try_publish("device/x/request", QoS::AtMostOnce, false, b"{\"print\":{}}".to_vec())
            .unwrap();
        client
            .try_publish("device/x/request", QoS::AtMostOnce, false, b"{}".to_vec())
            .unwrap();
        discard_queued(&mut eventloop);
        assert!(eventloop.pending.is_empty(), "nothing left to send");
        // The channel was drained too: a second clean finds nothing.
        eventloop.clean();
        assert!(eventloop.pending.is_empty(), "channel drained");
    }

    #[tokio::test]
    async fn publish_never_waits_for_room_in_a_full_channel() {
        let opts = MqttOptions::new("test", "127.0.0.1", 1);
        let (client, _eventloop) = AsyncClient::new(opts, 1);
        client.try_publish("t", QoS::AtMostOnce, false, vec![1]).unwrap();
        // The second fails at once instead of waiting forever.
        assert!(client.try_publish("t", QoS::AtMostOnce, false, vec![2]).is_err());
    }

    #[test]
    fn backoff_grows_and_caps() {
        assert_eq!(backoff(1), Duration::from_secs(1));
        assert_eq!(backoff(2), Duration::from_secs(2));
        assert_eq!(backoff(4), Duration::from_secs(8));
        assert_eq!(backoff(20), Duration::from_secs(30));
    }
}
