//! FTPS client for the printer's SD card.
//!
//! Bambu printers run an implicit-TLS FTP server on port 990 (user `bblp`,
//! password = access code) and expect passive-mode data connections that are
//! TLS-protected and resume the control connection's TLS session, the way
//! `vsftpd` does with `require_ssl_reuse`. This client always reuses one
//! rustls config and server name, so data connections resume the session.
//!
//! The address in the `PASV` reply is ignored and the control connection's
//! host is used instead, which avoids printers that advertise an unreachable
//! address.

use std::sync::Arc;
use std::time::Duration;

use bambu_tls::rustls::pki_types::ServerName;
use bambu_tls::rustls::ClientConfig;
use bambu_tls::CertPin;
use tokio::io::{AsyncBufReadExt, AsyncRead, AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

/// How long to wait for any reply or data before giving up.
pub const IO_TIMEOUT: Duration = Duration::from_secs(30);
/// How long the printer may take to say a finished upload is saved. It
/// writes the file to its microSD card first, and on a worn card a large 3MF
/// took longer than [`IO_TIMEOUT`] (other LAN apps measured 25 to 45 seconds
/// for a whole P1S transfer, and raised their limits to 60 to 120).
pub const SAVE_TIMEOUT: Duration = Duration::from_secs(120);
const CHUNK: usize = 64 * 1024;
/// Limits on what the server can make the client hold in memory.
const MAX_LINE: u64 = 64 * 1024;
const MAX_REPLY_LINES: usize = 1000;
const MAX_LISTING: u64 = 16 * 1024 * 1024;
/// Largest file [`FtpsClient::download`] reads into memory. Sliced 3MFs are
/// tens of megabytes; this leaves room while refusing a timelapse video.
pub const MAX_DOWNLOAD: u64 = 512 * 1024 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("network error: {0}")]
    Io(#[from] std::io::Error),
    #[error("the printer's FTP server didn't answer within {0:?}")]
    Timeout(Duration),
    #[error("the printer turned down the access code for file transfer. It changes every time LAN Only Mode or Developer Mode is switched, so read it again on the printer's WLAN page")]
    BadAccessCode,
    #[error("FTP server said {code}: {message}")]
    Server { code: u16, message: String },
    #[error("unexpected FTP reply: {0}")]
    Protocol(String),
    #[error("invalid path {0:?}: paths can't contain line breaks or '..'")]
    BadPath(String),
    #[error("invalid host name: {0}")]
    BadHost(String),
    #[error("{0} is too big to transfer this way")]
    TooBig(String),
}

impl Error {
    /// True when the server reports that a file or directory doesn't exist.
    pub fn is_not_found(&self) -> bool {
        matches!(self, Error::Server { code: 550, .. })
    }

    /// The printer couldn't write the file to its microSD card: `452`/`552`
    /// (no space) or vsftpd's `451 Failure writing to local file`, which is
    /// what a full card gives.
    pub fn is_storage_full(&self) -> bool {
        match self {
            Error::Server { code: 452 | 552, .. } => true,
            Error::Server { code: 451, message } => message.to_ascii_lowercase().contains("writ"),
            _ => false,
        }
    }

    /// `522`: the server wanted the data connection to resume the TLS session.
    pub fn is_reuse_refused(&self) -> bool {
        matches!(self, Error::Server { code: 522, .. })
    }
}

pub type Result<T> = std::result::Result<T, Error>;

/// One entry of a directory listing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RemoteFile {
    pub name: String,
    pub size: u64,
    pub is_dir: bool,
    /// The date column as the server printed it, e.g. `Dec 14 10:02`.
    pub modified: String,
}

#[derive(Debug, Clone)]
struct Reply {
    code: u16,
    text: String,
}

/// An open FTPS session.
pub struct FtpsClient {
    ctrl: BufReader<TlsStream<TcpStream>>,
    connector: TlsConnector,
    server_name: ServerName<'static>,
    host: String,
    port: u16,
    access_code: String,
    /// The wait for each line of the next reply; [`IO_TIMEOUT`] except
    /// while the printer saves an upload.
    reply_wait: Duration,
}

impl FtpsClient {
    /// Connect and log in, preferring TLS 1.2 (see [`bambu_tls::ftps_client_config`]).
    pub async fn connect(host: &str, port: u16, access_code: &str, pin: CertPin) -> Result<Self> {
        Self::connect_with_configs(
            host,
            port,
            access_code,
            bambu_tls::ftps_client_config(pin.clone()),
            Some(bambu_tls::client_config(pin)),
        )
        .await
    }

    /// Connect with a primary config and an optional fallback used when the
    /// server refuses the primary's TLS version. Sharing configs (and their
    /// pin) with the MQTT and camera links keeps one printer identity.
    pub async fn connect_with_configs(
        host: &str,
        port: u16,
        access_code: &str,
        primary: Arc<ClientConfig>,
        fallback: Option<Arc<ClientConfig>>,
    ) -> Result<Self> {
        let server_name = bambu_tls::server_name(host).map_err(|_| Error::BadHost(host.to_string()))?;
        let mut connector = TlsConnector::from(primary);
        let tls = match open_ctrl(host, port, &connector, &server_name).await {
            Err(Error::Io(e)) if bambu_tls::is_version_mismatch(&e) && fallback.is_some() => {
                tracing::info!("FTPS server refused TLS 1.2; falling back to TLS 1.3");
                connector = TlsConnector::from(fallback.expect("checked"));
                open_ctrl(host, port, &connector, &server_name).await?
            }
            other => other?,
        };
        let mut client = Self {
            reply_wait: IO_TIMEOUT,
            ctrl: BufReader::new(tls),
            connector,
            server_name,
            host: host.to_string(),
            port,
            access_code: access_code.to_string(),
        };
        client.login().await?;
        Ok(client)
    }

    async fn login(&mut self) -> Result<()> {
        self.expect(&[220]).await?;
        let r = self.cmd(&format!("USER {}", bambu_proto::LAN_USERNAME)).await?;
        match r.code {
            230 => {}
            331 => {
                let r = self.cmd(&format!("PASS {}", self.access_code)).await?;
                match r.code {
                    230 => {}
                    530 => return Err(Error::BadAccessCode),
                    _ => return Err(server(r)),
                }
            }
            530 => return Err(Error::BadAccessCode),
            _ => return Err(server(r)),
        }
        self.ok(&["PBSZ 0"], &[200]).await?;
        self.ok(&["PROT P"], &[200]).await?;
        self.ok(&["TYPE I"], &[200]).await?;
        Ok(())
    }

    /// Open a fresh control connection (a full TLS handshake), for when the
    /// server refuses to resume the old session on a data connection.
    async fn reconnect(&mut self) -> Result<()> {
        tracing::info!("FTPS server refused TLS session reuse; reconnecting");
        let tls = open_ctrl(&self.host, self.port, &self.connector, &self.server_name).await?;
        let old = std::mem::replace(&mut self.ctrl, BufReader::new(tls));
        drop(old);
        self.login().await
    }

    /// List a directory (`/` for the SD card root).
    pub async fn list(&mut self, path: &str) -> Result<Vec<RemoteFile>> {
        match self.list_once(path).await {
            Err(e) if e.is_reuse_refused() => {
                self.reconnect().await?;
                self.list_once(path).await
            }
            r => r,
        }
    }

    async fn list_once(&mut self, path: &str) -> Result<Vec<RemoteFile>> {
        check_path(path)?;
        let data = self.open_data(&format!("LIST {path}")).await?;
        let (buf, data) = read_capped(data, MAX_LISTING).await?;
        close_data(data).await;
        if buf.len() as u64 > MAX_LISTING {
            return Err(Error::TooBig("the folder listing".into()));
        }
        self.expect(&[226, 250]).await?;
        Ok(parse_list(&String::from_utf8_lossy(&buf)))
    }

    /// Upload bytes from `src` to `remote`, overwriting it. `progress` gets
    /// (bytes sent, total) after each chunk.
    pub async fn upload<R: AsyncRead + Unpin>(
        &mut self,
        mut src: R,
        total: u64,
        remote: &str,
        mut progress: impl FnMut(u64, u64),
    ) -> Result<()> {
        check_path(remote)?;
        let mut data = self.open_data(&format!("STOR {remote}")).await?;
        let mut buf = vec![0u8; CHUNK];
        let mut sent = 0u64;
        loop {
            let n = timeout(src.read(&mut buf)).await?;
            if n == 0 {
                break;
            }
            timeout(data.write_all(&buf[..n])).await?;
            sent += n as u64;
            progress(sent, total.max(sent));
        }
        timeout(data.flush()).await?;
        close_data(data).await;
        self.reply_wait = SAVE_TIMEOUT;
        let saved = self.expect(&[226, 250]).await;
        self.reply_wait = IO_TIMEOUT;
        saved?;
        tracing::info!(remote, bytes = sent, "uploaded");
        Ok(())
    }

    /// Upload an in-memory file. Retries once on a fresh session if the
    /// server refuses TLS session reuse.
    pub async fn upload_bytes(&mut self, bytes: &[u8], remote: &str, mut progress: impl FnMut(u64, u64)) -> Result<()> {
        match self.upload(bytes, bytes.len() as u64, remote, &mut progress).await {
            Err(e) if e.is_reuse_refused() => {
                self.reconnect().await?;
                self.upload(bytes, bytes.len() as u64, remote, progress).await
            }
            r => r,
        }
    }

    /// Download a whole file.
    pub async fn download(&mut self, remote: &str) -> Result<Vec<u8>> {
        match self.download_once(remote).await {
            Err(e) if e.is_reuse_refused() => {
                self.reconnect().await?;
                self.download_once(remote).await
            }
            r => r,
        }
    }

    async fn download_once(&mut self, remote: &str) -> Result<Vec<u8>> {
        check_path(remote)?;
        let data = self.open_data(&format!("RETR {remote}")).await?;
        let (buf, data) = read_capped(data, MAX_DOWNLOAD).await?;
        close_data(data).await;
        if buf.len() as u64 > MAX_DOWNLOAD {
            // The server is still sending; this connection is unusable now.
            return Err(Error::TooBig(remote.to_string()));
        }
        self.expect(&[226, 250]).await?;
        Ok(buf)
    }

    pub async fn size(&mut self, remote: &str) -> Result<u64> {
        check_path(remote)?;
        let r = self.cmd(&format!("SIZE {remote}")).await?;
        if r.code != 213 {
            return Err(server(r));
        }
        r.text.trim().parse().map_err(|_| Error::Protocol(r.text))
    }

    pub async fn delete(&mut self, remote: &str) -> Result<()> {
        check_path(remote)?;
        self.ok(&[&format!("DELE {remote}")], &[250]).await
    }

    pub async fn mkdir(&mut self, remote: &str) -> Result<()> {
        check_path(remote)?;
        self.ok(&[&format!("MKD {remote}")], &[257]).await
    }

    /// Log out politely. Dropping the client also closes the connection.
    pub async fn quit(mut self) -> Result<()> {
        let _ = self.cmd("QUIT").await;
        let _ = self.ctrl.get_mut().shutdown().await;
        Ok(())
    }

    async fn open_data(&mut self, command: &str) -> Result<TlsStream<TcpStream>> {
        let r = self.cmd("PASV").await?;
        if r.code != 227 {
            return Err(server(r));
        }
        let port = parse_pasv_port(&r.text).ok_or_else(|| Error::Protocol(r.text.clone()))?;
        let tcp = timeout(TcpStream::connect((self.host.as_str(), port))).await?;
        tcp.set_nodelay(true)?;
        let r = self.cmd(command).await?;
        if !(r.code == 125 || r.code == 150) {
            return Err(server(r));
        }
        // TLS on the data channel resumes the control session.
        let tls = timeout(self.connector.connect(self.server_name.clone(), tcp)).await?;
        Ok(tls)
    }

    async fn ok(&mut self, cmds: &[&str], codes: &[u16]) -> Result<()> {
        for c in cmds {
            let r = self.cmd(c).await?;
            if !codes.contains(&r.code) {
                return Err(server(r));
            }
        }
        Ok(())
    }

    async fn cmd(&mut self, line: &str) -> Result<Reply> {
        let shown = if line.starts_with("PASS ") { "PASS ****" } else { line };
        tracing::trace!(cmd = shown, "ftp >");
        let stream = self.ctrl.get_mut();
        timeout(stream.write_all(format!("{line}\r\n").as_bytes())).await?;
        timeout(stream.flush()).await?;
        self.read_reply().await
    }

    async fn expect(&mut self, codes: &[u16]) -> Result<Reply> {
        let r = self.read_reply().await?;
        if codes.contains(&r.code) {
            Ok(r)
        } else {
            Err(server(r))
        }
    }

    /// One line of a reply, at most [`MAX_LINE`] bytes.
    async fn read_line(&mut self, line: &mut String) -> Result<usize> {
        let wait = self.reply_wait;
        let n = match tokio::time::timeout(wait, (&mut self.ctrl).take(MAX_LINE).read_line(line)).await {
            Ok(r) => r?,
            Err(_) => return Err(Error::Timeout(wait)),
        };
        if n as u64 >= MAX_LINE && !line.ends_with('\n') {
            return Err(Error::Protocol("reply line too long".into()));
        }
        Ok(n)
    }

    async fn read_reply(&mut self) -> Result<Reply> {
        let mut line = String::new();
        if self.read_line(&mut line).await? == 0 {
            return Err(Error::Protocol("connection closed".into()));
        }
        let (code, sep) = split_code(&line).ok_or_else(|| Error::Protocol(line.trim_end().to_string()))?;
        let mut text = line[4.min(line.len())..].trim_end().to_string();
        if sep == '-' {
            // Multi-line reply ends with "<code> ".
            for lines in 0.. {
                if lines >= MAX_REPLY_LINES {
                    return Err(Error::Protocol("reply too long".into()));
                }
                let mut next = String::new();
                if self.read_line(&mut next).await? == 0 {
                    return Err(Error::Protocol("connection closed mid-reply".into()));
                }
                let done = matches!(split_code(&next), Some((c, ' ')) if c == code);
                text.push('\n');
                text.push_str(next.get(if done { 4 } else { 0 }..).unwrap_or("").trim_end());
                if done {
                    break;
                }
            }
        }
        tracing::trace!(code, %text, "ftp <");
        Ok(Reply { code, text })
    }
}

async fn open_ctrl(
    host: &str,
    port: u16,
    connector: &TlsConnector,
    name: &ServerName<'static>,
) -> Result<TlsStream<TcpStream>> {
    let tcp = timeout(TcpStream::connect((host, port))).await?;
    tcp.set_nodelay(true)?;
    timeout(connector.connect(name.clone(), tcp)).await
}

/// Read a data connection to its end, or one byte past `limit`. The
/// timeout applies to each read, not the whole file, so a big file on slow
/// Wi-Fi isn't cut off while data is still arriving.
/// Read until the server closes the data connection or more than `limit`
/// bytes came. The timeout is per read, so a big file on slow Wi-Fi isn't
/// cut off as long as bytes keep arriving.
async fn read_capped<S: AsyncRead + Unpin>(mut data: S, limit: u64) -> Result<(Vec<u8>, S)> {
    let mut buf = Vec::new();
    let mut chunk = vec![0u8; CHUNK];
    loop {
        let n = timeout(data.read(&mut chunk)).await?;
        if n == 0 {
            break;
        }
        buf.extend_from_slice(&chunk[..n]);
        if buf.len() as u64 > limit {
            break;
        }
    }
    Ok((buf, data))
}

async fn close_data(mut data: TlsStream<TcpStream>) {
    // Send close_notify; some servers only report 226 once they see it.
    let _ = tokio::time::timeout(Duration::from_secs(5), data.shutdown()).await;
}

async fn timeout<T, E: Into<Error>>(fut: impl std::future::Future<Output = std::result::Result<T, E>>) -> Result<T> {
    match tokio::time::timeout(IO_TIMEOUT, fut).await {
        Ok(r) => r.map_err(Into::into),
        Err(_) => Err(Error::Timeout(IO_TIMEOUT)),
    }
}

fn server(r: Reply) -> Error {
    Error::Server {
        code: r.code,
        message: r.text,
    }
}

fn check_path(p: &str) -> Result<()> {
    if p.is_empty() || p.contains(['\r', '\n', '\0']) || p.split('/').any(|s| s == "..") {
        Err(Error::BadPath(p.to_string()))
    } else {
        Ok(())
    }
}

fn split_code(line: &str) -> Option<(u16, char)> {
    let code = line.get(..3)?.parse().ok()?;
    let sep = line[3..].chars().next().unwrap_or(' ');
    matches!(sep, ' ' | '-' | '\r' | '\n').then_some((code, if sep == '-' { '-' } else { ' ' }))
}

/// Port from `227 Entering Passive Mode (h1,h2,h3,h4,p1,p2)`.
fn parse_pasv_port(text: &str) -> Option<u16> {
    let start = text.find('(')?;
    let end = text[start..].find(')')? + start;
    let nums: Vec<u16> = text[start + 1..end]
        .split(',')
        .map(|n| n.trim().parse().ok())
        .collect::<Option<_>>()?;
    if nums.len() != 6 || nums[4] > 255 || nums[5] > 255 {
        return None;
    }
    Some(nums[4] * 256 + nums[5])
}

/// Parse a Unix `ls -l` style listing.
fn parse_list(text: &str) -> Vec<RemoteFile> {
    text.lines()
        .filter_map(|line| {
            let line = line.trim_end();
            let mut fields = line.split_whitespace();
            let perms = fields.next()?;
            if perms.len() < 10 || perms.starts_with("total") {
                return None;
            }
            let _links = fields.next()?;
            let _owner = fields.next()?;
            let _group = fields.next()?;
            let size = fields.next()?.parse().ok()?;
            let month = fields.next()?;
            let day = fields.next()?;
            let time = fields.next()?;
            // The name is everything after the eighth field, spaces included.
            let mut rest = line;
            for _ in 0..8 {
                rest = rest.trim_start();
                rest = &rest[rest.find(char::is_whitespace)?..];
            }
            let name = rest.trim_start().to_string();
            if name.is_empty() || name == "." || name == ".." {
                return None;
            }
            Some(RemoteFile {
                name,
                size,
                is_dir: perms.starts_with('d'),
                modified: format!("{month} {day} {time}"),
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn reads_stop_past_the_cap_instead_of_filling_memory() {
        let data = vec![7u8; CHUNK * 8];
        let (buf, _) = read_capped(&data[..], (CHUNK * 2) as u64).await.unwrap();
        assert!(buf.len() as u64 > (CHUNK * 2) as u64);
        assert!(buf.len() <= CHUNK * 3, "stopped one chunk past the cap: {}", buf.len());
        let (buf, _) = read_capped(&data[..], u64::MAX).await.unwrap();
        assert_eq!(buf.len(), data.len());
    }

    #[tokio::test(start_paused = true)]
    async fn a_slow_but_steady_download_is_not_cut_off() {
        // One byte every 20 s for 3 minutes: past the old 30 s limit for the
        // whole transfer, but every single read is well within it.
        let (mut tx, rx) = tokio::io::duplex(64);
        let writer = tokio::spawn(async move {
            use tokio::io::AsyncWriteExt;
            for _ in 0..9 {
                tokio::time::sleep(Duration::from_secs(20)).await;
                tx.write_all(b"x").await.unwrap();
            }
        });
        let (buf, _) = read_capped(rx, 1024).await.unwrap();
        assert_eq!(buf, b"xxxxxxxxx");
        writer.await.unwrap();
    }

    #[tokio::test(start_paused = true)]
    async fn a_stalled_download_times_out() {
        let (_tx, rx) = tokio::io::duplex(64);
        assert!(read_capped(rx, 1024).await.is_err());
    }

    #[test]
    fn pasv() {
        assert_eq!(
            parse_pasv_port("Entering Passive Mode (192,168,1,20,195,80)."),
            Some(50000)
        );
        assert_eq!(parse_pasv_port("Entering Passive Mode (0,0,0,0,4,1)"), Some(1025));
        assert_eq!(parse_pasv_port("garbage"), None);
        assert_eq!(parse_pasv_port("(1,2,3,4,999,1)"), None);
    }

    #[test]
    fn listing() {
        let text = "total 3\r\n\
            -rw-rw-rw-   1 root  root   1048576 Dec 14 10:02 benchy.gcode.3mf\r\n\
            drwxrwxrwx   2 root  root         0 Jan  1  2025 timelapse\r\n\
            -rw-r--r--   1 root  root        12 Dec 14 10:03 my part v2.3mf\r\n";
        let files = parse_list(text);
        assert_eq!(files.len(), 3);
        assert_eq!(
            files[0],
            RemoteFile {
                name: "benchy.gcode.3mf".into(),
                size: 1_048_576,
                is_dir: false,
                modified: "Dec 14 10:02".into()
            }
        );
        assert!(files[1].is_dir);
        assert_eq!(files[2].name, "my part v2.3mf");
    }

    #[test]
    fn paths() {
        assert!(check_path("/cube.3mf").is_ok());
        assert!(check_path("a\r\nDELE x").is_err());
        assert!(check_path("../x").is_err());
    }

    #[test]
    fn full_card_is_recognised() {
        let e = |code, m: &str| Error::Server {
            code,
            message: m.into(),
        };
        assert!(e(451, "Failure writing to local file.").is_storage_full());
        assert!(e(552, "Exceeded storage allocation").is_storage_full());
        assert!(e(452, "Insufficient storage").is_storage_full());
        assert!(!e(451, "Requested action aborted").is_storage_full());
        assert!(!e(550, "Failed to open file.").is_storage_full());
    }

    #[test]
    fn codes() {
        assert_eq!(split_code("220 ready\r\n"), Some((220, ' ')));
        assert_eq!(split_code("211-Features:\r\n"), Some((211, '-')));
        assert_eq!(split_code("hello"), None);
    }
}
