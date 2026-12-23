//! Implicit-TLS FTP server for the simulated SD card.

use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use rustls::HandshakeKind;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio_rustls::server::TlsStream;
use tokio_rustls::TlsAcceptor;

use crate::Shared;

pub(crate) async fn serve(listener: TcpListener, acceptor: TlsAcceptor, shared: Arc<Shared>) {
    if let Ok(addr) = listener.local_addr() {
        tracing::info!(%addr, "mock FTPS listening");
    }
    loop {
        let Ok((tcp, peer)) = listener.accept().await else {
            continue;
        };
        let acceptor = acceptor.clone();
        let shared = shared.clone();
        let conn_shared = shared.clone();
        conn_shared.spawn_conn(async move {
            let local_ip = tcp.local_addr().map(|a| a.ip()).ok();
            let Ok(tls) = acceptor.accept(tcp).await else {
                return;
            };
            if let Err(e) = session(tls, acceptor, shared, local_ip).await {
                tracing::debug!(%peer, error = %e, "ftp session ended");
            }
        });
    }
}

async fn reply<W: AsyncWrite + Unpin>(w: &mut W, line: &str) -> std::io::Result<()> {
    w.write_all(format!("{line}\r\n").as_bytes()).await?;
    w.flush().await
}

/// One folder of the flat file map: `dir/name` keys are files in `dir`.
fn listing(files: &std::collections::BTreeMap<String, Vec<u8>>, dir: &str, names_only: bool) -> String {
    let dir = dir.trim_end_matches('/');
    let prefix = if dir.is_empty() {
        String::new()
    } else {
        format!("{dir}/")
    };
    let mut dirs = std::collections::BTreeSet::new();
    let mut out = String::new();
    for (key, bytes) in files.range(prefix.clone()..) {
        let Some(rest) = key.strip_prefix(&prefix) else { break };
        match rest.split_once('/') {
            Some((sub, _)) => {
                dirs.insert(sub.to_string());
            }
            None if names_only => out.push_str(&format!("{rest}\r\n")),
            None => out.push_str(&format!(
                "-rw-rw-rw-   1 root     root     {:>10} Dec 14 10:02 {rest}\r\n",
                bytes.len()
            )),
        }
    }
    // The card always has these folders, as a real P1S does.
    if dir.is_empty() {
        dirs.insert("timelapse".into());
    }
    for d in dirs {
        if names_only {
            out.push_str(&format!("{d}\r\n"));
        } else {
            out.push_str(&format!(
                "drwxrwxrwx   1 root     root              0 Dec 14 10:02 {d}\r\n"
            ));
        }
    }
    out
}

fn clean(path: &str) -> String {
    path.trim().trim_start_matches('/').to_string()
}

async fn session(
    tls: TlsStream<TcpStream>,
    acceptor: TlsAcceptor,
    shared: Arc<Shared>,
    local_ip: Option<IpAddr>,
) -> std::io::Result<()> {
    let mut ctrl = BufReader::new(tls);
    reply(&mut ctrl, "220 Welcome to the mock P1S FTP server").await?;
    let mut user_ok = false;
    let mut logged_in = false;
    let mut passive: Option<TcpListener> = None;

    loop {
        let mut line = String::new();
        if ctrl.read_line(&mut line).await? == 0 {
            return Ok(());
        }
        let line = line.trim_end();
        let (cmd, arg) = line.split_once(' ').unwrap_or((line, ""));
        let cmd = cmd.to_ascii_uppercase();

        if !logged_in && !matches!(cmd.as_str(), "USER" | "PASS" | "QUIT" | "FEAT" | "SYST") {
            reply(&mut ctrl, "530 Please login with USER and PASS.").await?;
            continue;
        }
        match cmd.as_str() {
            "USER" => {
                user_ok = arg == "bblp";
                reply(&mut ctrl, "331 Please specify the password.").await?;
            }
            "PASS" => {
                if user_ok && arg == shared.cfg.access_code {
                    logged_in = true;
                    reply(&mut ctrl, "230 Login successful.").await?;
                } else {
                    reply(&mut ctrl, "530 Login incorrect.").await?;
                }
            }
            "PBSZ" => reply(&mut ctrl, "200 PBSZ set to 0.").await?,
            "PROT" => reply(&mut ctrl, "200 PROT now Private.").await?,
            "TYPE" => reply(&mut ctrl, "200 Switching to Binary mode.").await?,
            "SYST" => reply(&mut ctrl, "215 UNIX Type: L8").await?,
            "FEAT" => reply(&mut ctrl, "211-Features:\r\n PASV\r\n SIZE\r\n UTF8\r\n211 End").await?,
            "PWD" => reply(&mut ctrl, "257 \"/\" is the current directory").await?,
            "CWD" => reply(&mut ctrl, "250 Directory successfully changed.").await?,
            "NOOP" => reply(&mut ctrl, "200 NOOP ok.").await?,
            "PASV" => {
                let ip = local_ip.unwrap_or(IpAddr::from([127, 0, 0, 1]));
                let l = TcpListener::bind((ip, 0)).await?;
                let port = l.local_addr()?.port();
                let octets = match ip {
                    IpAddr::V4(v4) => v4.octets(),
                    IpAddr::V6(_) => [127, 0, 0, 1],
                };
                passive = Some(l);
                reply(
                    &mut ctrl,
                    &format!(
                        "227 Entering Passive Mode ({},{},{},{},{},{}).",
                        octets[0],
                        octets[1],
                        octets[2],
                        octets[3],
                        port >> 8,
                        port & 0xFF
                    ),
                )
                .await?;
            }
            "LIST" | "NLST" | "STOR" | "RETR" => {
                let Some(listener) = passive.take() else {
                    reply(&mut ctrl, "425 Use PASV first.").await?;
                    continue;
                };
                let path = clean(arg);
                if cmd == "RETR"
                    && !shared
                        .sim
                        .lock()
                        .unwrap_or_else(|e| e.into_inner())
                        .files
                        .contains_key(&path)
                {
                    reply(&mut ctrl, "550 Failed to open file.").await?;
                    continue;
                }
                reply(&mut ctrl, "150 Here comes the data.").await?;
                let accepted = tokio::time::timeout(Duration::from_secs(10), listener.accept()).await;
                let Ok(Ok((tcp, _))) = accepted else {
                    reply(&mut ctrl, "425 Failed to establish connection.").await?;
                    continue;
                };
                let mut data = match acceptor.accept(tcp).await {
                    Ok(d) => d,
                    Err(_) => {
                        reply(&mut ctrl, "522 SSL connection failed.").await?;
                        continue;
                    }
                };
                let resumed = data.get_ref().1.handshake_kind() == Some(HandshakeKind::Resumed);
                if shared.cfg.require_tls_reuse && !resumed {
                    let _ = data.shutdown().await;
                    reply(&mut ctrl, "522 SSL connection failed: session reuse required").await?;
                    continue;
                }
                match cmd.as_str() {
                    "STOR" => {
                        // Like vsftpd: whatever arrived is written to the
                        // card even when the transfer fails part way.
                        let room = {
                            let cap = *shared.sd_capacity.lock().unwrap_or_else(|e| e.into_inner());
                            let sim = shared.sim.lock().unwrap_or_else(|e| e.into_inner());
                            let used: usize = sim
                                .files
                                .iter()
                                .filter(|(k, _)| **k != path)
                                .map(|(_, v)| v.len())
                                .sum();
                            cap.map(|c| c.saturating_sub(used))
                        };
                        let cut = shared
                            .cut_next_upload_after
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .take();
                        let mut buf = Vec::new();
                        let mut chunk = vec![0u8; 16 * 1024];
                        let outcome = loop {
                            if cut.is_some_and(|n| buf.len() >= n) {
                                break "cut";
                            }
                            if room.is_some_and(|r| buf.len() > r) {
                                buf.truncate(room.unwrap_or(0));
                                break "full";
                            }
                            match data.read(&mut chunk).await {
                                Ok(0) => break "ok",
                                Ok(n) => buf.extend_from_slice(&chunk[..n]),
                                // The client vanished without closing TLS.
                                Err(_) => break "lost",
                            }
                        };
                        shared
                            .sim
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .files
                            .insert(path, buf);
                        match outcome {
                            "ok" => {}
                            "full" => {
                                drop(data);
                                reply(&mut ctrl, "451 Failure writing to local file.").await?;
                                continue;
                            }
                            "cut" => {
                                // Drop both connections, as a Wi-Fi loss does.
                                drop(data);
                                return Ok(());
                            }
                            _ => {
                                reply(&mut ctrl, "426 Failure reading network stream.").await?;
                                continue;
                            }
                        }
                    }
                    "RETR" => {
                        let bytes = shared
                            .sim
                            .lock()
                            .unwrap_or_else(|e| e.into_inner())
                            .files
                            .get(&path)
                            .cloned()
                            .unwrap_or_default();
                        data.write_all(&bytes).await?;
                    }
                    _ => {
                        let listing: String = {
                            let sim = shared.sim.lock().unwrap_or_else(|e| e.into_inner());
                            listing(&sim.files, &path, cmd == "NLST")
                        };
                        data.write_all(listing.as_bytes()).await?;
                    }
                }
                let _ = data.shutdown().await;
                reply(&mut ctrl, "226 Transfer complete.").await?;
            }
            "SIZE" => {
                let size = shared
                    .sim
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .files
                    .get(&clean(arg))
                    .map(Vec::len);
                match size {
                    Some(n) => reply(&mut ctrl, &format!("213 {n}")).await?,
                    None => reply(&mut ctrl, "550 Could not get file size.").await?,
                }
            }
            "DELE" => {
                let removed = shared
                    .sim
                    .lock()
                    .unwrap_or_else(|e| e.into_inner())
                    .files
                    .remove(&clean(arg));
                match removed {
                    Some(_) => reply(&mut ctrl, "250 Delete operation successful.").await?,
                    None => reply(&mut ctrl, "550 Delete operation failed.").await?,
                }
            }
            "MKD" => reply(&mut ctrl, &format!("257 \"/{}\" created", clean(arg))).await?,
            "QUIT" => {
                reply(&mut ctrl, "221 Goodbye.").await?;
                return Ok(());
            }
            _ => reply(&mut ctrl, "502 Command not implemented.").await?,
        }
    }
}
