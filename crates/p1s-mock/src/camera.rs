//! Port 6000 camera server.

use std::net::SocketAddr;
use std::sync::Arc;

use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio_rustls::TlsAcceptor;

use crate::Shared;

const FRAME: &[u8] = include_bytes!("../assets/frame.jpg");

pub(crate) async fn serve(addr: SocketAddr, listener: TcpListener, acceptor: TlsAcceptor, shared: Arc<Shared>) {
    tracing::info!(%addr, "mock camera listening");
    loop {
        let Ok((tcp, _)) = listener.accept().await else {
            continue;
        };
        let acceptor = acceptor.clone();
        let shared = shared.clone();
        let conn_shared = shared.clone();
        conn_shared.spawn_conn(async move {
            let Ok(mut tls) = acceptor.accept(tcp).await else {
                return;
            };
            let mut auth = [0u8; 80];
            if tls.read_exact(&mut auth).await.is_err() {
                return;
            }
            let field = |r: std::ops::Range<usize>| -> String {
                String::from_utf8_lossy(&auth[r]).trim_end_matches('\0').to_string()
            };
            let ok = auth[0..4] == 0x40u32.to_le_bytes()
                && auth[4..8] == 0x3000u32.to_le_bytes()
                && field(16..48) == "bblp"
                && field(48..80) == shared.cfg.access_code;
            if !ok {
                let _ = tls.shutdown().await;
                return;
            }
            let mut interval = tokio::time::interval(shared.cfg.camera_interval);
            let mut n = 0u32;
            loop {
                interval.tick().await;
                n = n.wrapping_add(1);
                let drawn;
                let frame: &[u8] = if shared.cfg.demo {
                    let sim = shared.sim.lock().unwrap_or_else(|e| e.into_inner()).clone();
                    drawn = crate::frame::render(&sim, n);
                    &drawn
                } else {
                    FRAME
                };
                let mut header = [0u8; 16];
                header[0..4].copy_from_slice(&(frame.len() as u32).to_le_bytes());
                header[8..12].copy_from_slice(&1u32.to_le_bytes());
                if tls.write_all(&header).await.is_err()
                    || tls.write_all(frame).await.is_err()
                    || tls.flush().await.is_err()
                {
                    return;
                }
            }
        });
    }
}
