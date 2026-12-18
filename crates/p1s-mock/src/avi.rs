//! MJPEG AVI, the format a P1S records timelapses in: a writer for the demo
//! printer and a reader for the app's timelapse player.

use std::ops::Range;

/// Frames of an MJPEG AVI, as byte ranges into the file, and its frame rate.
#[derive(Debug, Clone, PartialEq)]
pub struct AviFrames {
    pub frames: Vec<Range<usize>>,
    pub fps: f64,
    pub width: u32,
    pub height: u32,
}

fn u32_at(b: &[u8], at: usize) -> Option<u32> {
    Some(u32::from_le_bytes(b.get(at..at + 4)?.try_into().ok()?))
}

/// Read the frame index of an MJPEG AVI. Files cut off mid-recording (the
/// printer lost power) still give the frames written so far. A file with no
/// AVI structure falls back to a scan for JPEG start and end markers.
pub fn read(bytes: &[u8]) -> Option<AviFrames> {
    let mut out = AviFrames {
        frames: Vec::new(),
        fps: 30.0,
        width: 0,
        height: 0,
    };
    if bytes.get(..4) == Some(b"RIFF") && bytes.get(8..12) == Some(b"AVI ") {
        walk(bytes, 12, bytes.len(), &mut out, 0);
    }
    if out.frames.is_empty() {
        out.frames = scan_jpegs(bytes);
    }
    (!out.frames.is_empty()).then_some(out)
}

fn walk(b: &[u8], mut at: usize, end: usize, out: &mut AviFrames, depth: u32) {
    while at + 8 <= end && depth < 8 {
        let id = &b[at..at + 4];
        let Some(size) = u32_at(b, at + 4).map(|s| s as usize) else {
            return;
        };
        let body = at + 8;
        let body_end = body.saturating_add(size).min(end);
        match id {
            b"LIST" | b"RIFF" if body + 4 <= body_end => walk(b, body + 4, body_end, out, depth + 1),
            b"avih" if size >= 40 => {
                if let Some(us) = u32_at(b, body).filter(|us| *us > 0) {
                    out.fps = (1_000_000.0 / f64::from(us)).clamp(1.0, 120.0);
                }
                out.width = u32_at(b, body + 32).unwrap_or(0);
                out.height = u32_at(b, body + 36).unwrap_or(0);
            }
            [_, _, b'd', b'c' | b'b'] if body_end > body => {
                let frame = &b[body..body_end];
                if frame.starts_with(&[0xFF, 0xD8]) {
                    out.frames.push(body..body_end);
                }
            }
            _ => {}
        }
        // Chunks are padded to an even length.
        at = body.saturating_add(size).saturating_add(size & 1);
    }
}

fn scan_jpegs(b: &[u8]) -> Vec<Range<usize>> {
    let mut frames = Vec::new();
    let mut i = 0;
    while i + 1 < b.len() {
        if b[i] == 0xFF && b[i + 1] == 0xD8 {
            match b[i + 2..].windows(2).position(|w| w == [0xFF, 0xD9]) {
                Some(e) => {
                    let end = i + 2 + e + 2;
                    frames.push(i..end);
                    i = end;
                    continue;
                }
                None => break,
            }
        }
        i += 1;
    }
    frames
}

/// Write JPEG frames as an MJPEG AVI with an `idx1` index.
pub fn write_mjpeg(frames: &[Vec<u8>], width: u32, height: u32, fps: u32) -> Vec<u8> {
    fn chunk(out: &mut Vec<u8>, id: &[u8; 4], body: &[u8]) {
        out.extend_from_slice(id);
        out.extend_from_slice(&(body.len() as u32).to_le_bytes());
        out.extend_from_slice(body);
        if body.len() % 2 == 1 {
            out.push(0);
        }
    }
    fn list(out: &mut Vec<u8>, kind: &[u8; 4], body: &[u8]) {
        out.extend_from_slice(b"LIST");
        out.extend_from_slice(&(body.len() as u32 + 4).to_le_bytes());
        out.extend_from_slice(kind);
        out.extend_from_slice(body);
    }
    let le = |v: u32| v.to_le_bytes();
    let n = frames.len() as u32;
    let biggest = frames.iter().map(Vec::len).max().unwrap_or(0) as u32;
    let fps = fps.max(1);

    let mut avih = Vec::new();
    for v in [
        1_000_000 / fps,
        biggest * fps,
        0,
        0x10,
        n,
        0,
        1,
        biggest,
        width,
        height,
        0,
        0,
        0,
        0,
    ] {
        avih.extend_from_slice(&le(v));
    }
    let mut strh = Vec::new();
    strh.extend_from_slice(b"vidsMJPG");
    for v in [0, 0, 0, 1, fps, 0, n, biggest, u32::MAX, 0] {
        strh.extend_from_slice(&le(v));
    }
    for v in [0u16, 0, width as u16, height as u16] {
        strh.extend_from_slice(&v.to_le_bytes());
    }
    let mut strf = Vec::new();
    for v in [40, width, height] {
        strf.extend_from_slice(&le(v));
    }
    strf.extend_from_slice(&1u16.to_le_bytes());
    strf.extend_from_slice(&24u16.to_le_bytes());
    strf.extend_from_slice(b"MJPG");
    for v in [width * height * 3, 0, 0, 0, 0] {
        strf.extend_from_slice(&le(v));
    }
    let mut strl = Vec::new();
    chunk(&mut strl, b"strh", &strh);
    chunk(&mut strl, b"strf", &strf);
    let mut hdrl = Vec::new();
    chunk(&mut hdrl, b"avih", &avih);
    list(&mut hdrl, b"strl", &strl);

    let mut movi = Vec::new();
    let mut idx = Vec::new();
    for f in frames {
        idx.extend_from_slice(b"00dc");
        idx.extend_from_slice(&le(0x10));
        idx.extend_from_slice(&le(movi.len() as u32 + 4));
        idx.extend_from_slice(&le(f.len() as u32));
        chunk(&mut movi, b"00dc", f);
    }

    let mut body = Vec::with_capacity(movi.len() + 1024);
    body.extend_from_slice(b"AVI ");
    list(&mut body, b"hdrl", &hdrl);
    list(&mut body, b"movi", &movi);
    chunk(&mut body, b"idx1", &idx);
    let mut out = Vec::with_capacity(body.len() + 8);
    out.extend_from_slice(b"RIFF");
    out.extend_from_slice(&le(body.len() as u32));
    out.extend_from_slice(&body);
    out
}

/// `YYYY-MM-DD_HH-MM-SS` in UTC, as the printer names its recordings.
pub fn timestamp_now() -> String {
    let secs = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs()) as i64;
    let (days, rem) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
    // Howard Hinnant's days-to-civil.
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!(
        "{y:04}-{m:02}-{d:02}_{:02}-{:02}-{:02}",
        rem / 3600,
        rem / 60 % 60,
        rem % 60
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn jpeg(tag: u8) -> Vec<u8> {
        vec![0xFF, 0xD8, 0x01, tag, 0x02, 0xFF, 0xD9]
    }

    #[test]
    fn round_trip_and_damaged_files() {
        let frames: Vec<Vec<u8>> = (0..5).map(jpeg).collect();
        let avi = write_mjpeg(&frames, 640, 360, 25);
        let parsed = read(&avi).unwrap();
        assert_eq!(parsed.frames.len(), 5);
        assert_eq!((parsed.width, parsed.height), (640, 360));
        assert!((parsed.fps - 25.0).abs() < 0.01);
        for (i, r) in parsed.frames.iter().enumerate() {
            assert_eq!(&avi[r.clone()], frames[i].as_slice());
        }
        // Cut off mid-recording: the complete frames before the cut remain.
        let cut = &avi[..avi.len() - 60];
        assert!(read_frames(cut) >= 3);
        // No RIFF header at all: the JPEG scan finds them.
        let raw: Vec<u8> = frames.concat();
        assert_eq!(read_frames(&raw), 5);
        assert!(read(b"not a video").is_none());
        assert!(read(&[]).is_none());
    }

    fn read_frames(b: &[u8]) -> usize {
        read(b).map_or(0, |r| r.frames.len())
    }

    #[test]
    fn timestamp_shape() {
        let t = timestamp_now();
        assert_eq!(t.len(), 19);
        assert_eq!(&t[4..5], "-");
        assert_eq!(&t[10..11], "_");
    }
}
