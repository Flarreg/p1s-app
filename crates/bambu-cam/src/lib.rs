//! P1-series camera stream.
//!
//! The P1S doesn't serve RTSP like the X1. Instead it streams JPEG frames
//! over a TLS socket on port 6000: the client sends an 80-byte auth packet
//! (`0x40`, `0x3000`, two zero words, then the user name and access code
//! each NUL-padded to 32 bytes), and the printer answers with frames of a
//! 16-byte header (little-endian payload length first) followed by a JPEG.
//! The stream runs at roughly one frame per second.

use std::sync::Arc;
use std::time::Duration;

use bambu_tls::rustls::ClientConfig;
use bambu_tls::CertPin;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use tokio_rustls::TlsConnector;

/// Frames bigger than this are treated as a corrupt stream.
pub const MAX_FRAME: usize = 8 * 1024 * 1024;
/// The printer sends about a frame a second; allow for hiccups.
pub const FRAME_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error("network error: {0}")]
    Io(#[from] std::io::Error),
    #[error("the camera didn't send a frame within {0:?}")]
    Timeout(Duration),
    #[error("the camera closed the stream; check the access code and that LAN Only Mode is on")]
    Closed,
    #[error("frame of {0} bytes is too large")]
    TooLarge(usize),
    #[error("frame isn't a JPEG")]
    NotJpeg,
    #[error("access code must be at most 32 bytes")]
    BadAccessCode,
    #[error("invalid host name: {0}")]
    BadHost(String),
}

pub type Result<T> = std::result::Result<T, Error>;

/// Build the 80-byte authentication packet.
pub fn auth_packet(username: &str, access_code: &str) -> Result<[u8; 80]> {
    if username.len() > 32 || access_code.len() > 32 {
        return Err(Error::BadAccessCode);
    }
    let mut p = [0u8; 80];
    p[0..4].copy_from_slice(&0x40u32.to_le_bytes());
    p[4..8].copy_from_slice(&0x3000u32.to_le_bytes());
    p[16..16 + username.len()].copy_from_slice(username.as_bytes());
    p[48..48 + access_code.len()].copy_from_slice(access_code.as_bytes());
    Ok(p)
}

/// One camera frame.
#[derive(Debug, Clone)]
pub struct Frame {
    pub jpeg: Vec<u8>,
    pub index: u64,
}

pub struct CameraStream {
    stream: TlsStream<TcpStream>,
    index: u64,
}

impl CameraStream {
    pub async fn connect(host: &str, port: u16, access_code: &str, pin: CertPin) -> Result<Self> {
        Self::connect_with_config(host, port, access_code, bambu_tls::client_config(pin)).await
    }

    pub async fn connect_with_config(
        host: &str,
        port: u16,
        access_code: &str,
        config: Arc<ClientConfig>,
    ) -> Result<Self> {
        let packet = auth_packet(bambu_proto::LAN_USERNAME, access_code)?;
        let server_name =
            bambu_tls::server_name(host).map_err(|_| Error::BadHost(host.to_string()))?;
        let tcp = with_timeout(TcpStream::connect((host, port))).await?;
        tcp.set_nodelay(true)?;
        let mut stream = with_timeout(TlsConnector::from(config).connect(server_name, tcp)).await?;
        with_timeout(stream.write_all(&packet)).await?;
        with_timeout(stream.flush()).await?;
        Ok(Self { stream, index: 0 })
    }

    /// Wait for the next frame.
    pub async fn next_frame(&mut self) -> Result<Frame> {
        let mut header = [0u8; 16];
        read_exact(&mut self.stream, &mut header).await?;
        let len = u32::from_le_bytes(header[0..4].try_into().expect("4 bytes")) as usize;
        if len > MAX_FRAME {
            return Err(Error::TooLarge(len));
        }
        let mut jpeg = vec![0u8; len];
        read_exact(&mut self.stream, &mut jpeg).await?;
        if !(jpeg.starts_with(&[0xFF, 0xD8]) && jpeg.ends_with(&[0xFF, 0xD9])) {
            return Err(Error::NotJpeg);
        }
        self.index += 1;
        Ok(Frame {
            jpeg,
            index: self.index,
        })
    }
}

async fn read_exact(s: &mut TlsStream<TcpStream>, buf: &mut [u8]) -> Result<()> {
    match tokio::time::timeout(FRAME_TIMEOUT, s.read_exact(buf)).await {
        Ok(Ok(_)) => Ok(()),
        Ok(Err(e)) if e.kind() == std::io::ErrorKind::UnexpectedEof => Err(Error::Closed),
        Ok(Err(e)) => Err(e.into()),
        Err(_) => Err(Error::Timeout(FRAME_TIMEOUT)),
    }
}

async fn with_timeout<T>(fut: impl std::future::Future<Output = std::io::Result<T>>) -> Result<T> {
    match tokio::time::timeout(Duration::from_secs(10), fut).await {
        Ok(r) => Ok(r?),
        Err(_) => Err(Error::Timeout(Duration::from_secs(10))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn auth_layout() {
        let p = auth_packet("bblp", "12345678").unwrap();
        assert_eq!(&p[0..4], &[0x40, 0, 0, 0]);
        assert_eq!(&p[4..8], &[0x00, 0x30, 0, 0]);
        assert_eq!(&p[8..16], &[0; 8]);
        assert_eq!(&p[16..20], b"bblp");
        assert!(p[20..48].iter().all(|b| *b == 0));
        assert_eq!(&p[48..56], b"12345678");
        assert!(p[56..80].iter().all(|b| *b == 0));
        assert!(auth_packet("bblp", &"x".repeat(33)).is_err());
    }
}
