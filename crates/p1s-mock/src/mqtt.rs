//! A tiny MQTT 3.1.1 broker that behaves like the printer's.

use std::net::SocketAddr;
use std::sync::Arc;

use bytes::BytesMut;
use rumqttc::mqttbytes::v4::{ConnAck, Packet, Publish, SubAck, SubscribeReasonCode};
use rumqttc::mqttbytes::{Error as MqttError, QoS};
use rumqttc::ConnectReturnCode;
use serde_json::Value;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::broadcast::error::RecvError;
use tokio_rustls::TlsAcceptor;

use crate::Shared;

const MAX: usize = 4 * 1024 * 1024;

pub(crate) async fn serve(addr: SocketAddr, listener: TcpListener, acceptor: TlsAcceptor, shared: Arc<Shared>) {
    tracing::info!(%addr, "mock MQTT listening");
    loop {
        let Ok((tcp, peer)) = listener.accept().await else {
            continue;
        };
        let acceptor = acceptor.clone();
        let shared = shared.clone();
        let conn_shared = shared.clone();
        conn_shared.spawn_conn(async move {
            match acceptor.accept(tcp).await {
                Ok(tls) => {
                    if let Err(e) = session(tls, shared).await {
                        tracing::debug!(%peer, error = %e, "mqtt session ended");
                    }
                }
                Err(e) => tracing::debug!(%peer, error = %e, "mqtt TLS handshake failed"),
            }
        });
    }
}

async fn read_packet<S: AsyncRead + Unpin>(s: &mut S, buf: &mut BytesMut) -> std::io::Result<Option<Packet>> {
    loop {
        match Packet::read(buf, MAX) {
            Ok(p) => return Ok(Some(p)),
            Err(MqttError::InsufficientBytes(_)) => {
                if s.read_buf(buf).await? == 0 {
                    return Ok(None);
                }
            }
            Err(e) => return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, format!("{e:?}"))),
        }
    }
}

async fn write_packet<S: AsyncWrite + Unpin>(s: &mut S, p: Packet) -> std::io::Result<()> {
    let mut out = BytesMut::new();
    p.write(&mut out, MAX)
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, format!("{e:?}")))?;
    s.write_all(&out).await?;
    s.flush().await
}

async fn session<S: AsyncRead + AsyncWrite + Unpin>(mut s: S, shared: Arc<Shared>) -> std::io::Result<()> {
    use std::sync::atomic::Ordering;
    let id = shared.next_session.fetch_add(1, Ordering::SeqCst);
    let silent = || id < shared.silent_below.load(Ordering::SeqCst);
    let mut buf = BytesMut::with_capacity(4096);
    let Some(Packet::Connect(connect)) = read_packet(&mut s, &mut buf).await? else {
        return Ok(());
    };
    let ok = connect
        .login
        .as_ref()
        .is_some_and(|l| l.username == "bblp" && l.password == shared.cfg.access_code);
    if !ok {
        write_packet(
            &mut s,
            Packet::ConnAck(ConnAck::new(ConnectReturnCode::BadUserNamePassword, false)),
        )
        .await?;
        return Ok(());
    }
    write_packet(&mut s, Packet::ConnAck(ConnAck::new(ConnectReturnCode::Success, false))).await?;

    let report_topic = format!("device/{}/report", shared.cfg.serial);
    let request_topic = format!("device/{}/request", shared.cfg.serial);
    let mut reports = shared.reports.subscribe();
    let mut subscribed = false;

    loop {
        tokio::select! {
            pkt = read_packet(&mut s, &mut buf) => {
                let Some(pkt) = pkt? else { return Ok(()) };
                if silent() {
                    continue;
                }
                match pkt {
                    Packet::Subscribe(sub) => {
                        let codes = sub.filters.iter().map(|f| {
                            if f.path == report_topic {
                                subscribed = true;
                                SubscribeReasonCode::Success(QoS::AtMostOnce)
                            } else {
                                SubscribeReasonCode::Failure
                            }
                        }).collect();
                        write_packet(&mut s, Packet::SubAck(SubAck::new(sub.pkid, codes))).await?;
                    }
                    Packet::Publish(p) if p.topic == request_topic => {
                        if p.qos == QoS::AtLeastOnce {
                            write_packet(&mut s, Packet::PubAck(rumqttc::mqttbytes::v4::PubAck::new(p.pkid))).await?;
                        }
                        let Ok(req) = serde_json::from_slice::<Value>(&p.payload) else { continue };
                        let replies = shared.sim.lock().unwrap_or_else(|e| e.into_inner()).handle(&req);
                        for r in replies {
                            let _ = shared.reports.send(serde_json::to_vec(&r).expect("serializes"));
                        }
                    }
                    Packet::PingReq => write_packet(&mut s, Packet::PingResp).await?,
                    Packet::Disconnect => return Ok(()),
                    _ => {}
                }
            }
            msg = reports.recv() => {
                match msg {
                    Ok(_) if silent() => {}
                    Ok(payload) if subscribed => {
                        write_packet(&mut s, Packet::Publish(Publish::new(report_topic.clone(), QoS::AtMostOnce, payload))).await?;
                    }
                    Ok(_) | Err(RecvError::Lagged(_)) => {}
                    Err(RecvError::Closed) => return Ok(()),
                }
            }
        }
    }
}
