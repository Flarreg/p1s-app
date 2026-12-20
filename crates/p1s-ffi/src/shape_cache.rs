//! Prepared 3D shapes kept on disk next to the library, so opening a saved
//! model a second time reads two buffers instead of unzipping and parsing
//! the whole 3MF again. A kept shape is only used when the model file's
//! size and change time still match and every field checks out; anything
//! else reads the file as usual.

use std::fs;
use std::io::Write;
use std::path::Path;

use crate::shape::ModelShape;

const MAGIC: &[u8; 8] = b"P1SSHAPE";
/// Bumped whenever the shape reader or this layout changes.
const VERSION: u32 = 1;

fn put_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put_u64(out: &mut Vec<u8>, v: u64) {
    out.extend_from_slice(&v.to_le_bytes());
}
fn put_f32(out: &mut Vec<u8>, v: f32) {
    out.extend_from_slice(&v.to_le_bytes());
}

struct Cursor<'a> {
    b: &'a [u8],
    at: usize,
}

impl<'a> Cursor<'a> {
    fn take(&mut self, n: usize) -> Option<&'a [u8]> {
        let end = self.at.checked_add(n)?;
        let s = self.b.get(self.at..end)?;
        self.at = end;
        Some(s)
    }
    fn u32(&mut self) -> Option<u32> {
        Some(u32::from_le_bytes(self.take(4)?.try_into().ok()?))
    }
    fn u64(&mut self) -> Option<u64> {
        Some(u64::from_le_bytes(self.take(8)?.try_into().ok()?))
    }
    fn f32(&mut self) -> Option<f32> {
        Some(f32::from_le_bytes(self.take(4)?.try_into().ok()?))
    }
}

/// Saves `shape`, written to a temporary file first so a crash never
/// leaves half a shape behind. Failure only means the next open parses.
pub(crate) fn save(path: &Path, shape: &ModelShape, file_len: u64, file_modified: u64) {
    let mut out = Vec::with_capacity(shape.positions.len() + shape.indices.len() + 128);
    out.extend_from_slice(MAGIC);
    put_u32(&mut out, VERSION);
    put_u64(&mut out, meshconv::PREVIEW_TRIANGLES as u64);
    put_u64(&mut out, file_len);
    put_u64(&mut out, file_modified);
    put_u32(&mut out, shape.vertex_count);
    put_u32(&mut out, shape.triangle_count);
    put_u64(&mut out, shape.source_triangles);
    for v in [
        shape.width_mm,
        shape.depth_mm,
        shape.height_mm,
        shape.center_x_mm,
        shape.center_y_mm,
    ] {
        put_f32(&mut out, v);
    }
    out.push(shape.fits_build_volume as u8);
    let colour = shape.color_hex.as_deref().unwrap_or("").as_bytes();
    out.push(colour.len().min(32) as u8);
    out.extend_from_slice(&colour[..colour.len().min(32)]);
    put_u64(&mut out, shape.positions.len() as u64);
    out.extend_from_slice(&shape.positions);
    put_u64(&mut out, shape.indices.len() as u64);
    out.extend_from_slice(&shape.indices);
    let tmp = path.with_extension("tmp");
    let ok = fs::File::create(&tmp)
        .and_then(|mut f| f.write_all(&out))
        .and_then(|_| fs::rename(&tmp, path));
    if ok.is_err() {
        let _ = fs::remove_file(&tmp);
    }
}

/// The kept shape, when it matches the model file and holds together.
pub(crate) fn load(path: &Path, file_len: u64, file_modified: u64) -> Option<ModelShape> {
    let bytes = fs::read(path).ok()?;
    let shape = parse(&bytes, file_len, file_modified);
    if shape.is_none() {
        // Stale or damaged: drop it so it's rebuilt from the file.
        let _ = fs::remove_file(path);
    }
    shape
}

fn parse(bytes: &[u8], file_len: u64, file_modified: u64) -> Option<ModelShape> {
    let mut c = Cursor { b: bytes, at: 0 };
    if c.take(8)? != MAGIC || c.u32()? != VERSION || c.u64()? != meshconv::PREVIEW_TRIANGLES as u64 {
        return None;
    }
    if c.u64()? != file_len || c.u64()? != file_modified {
        return None;
    }
    let vertex_count = c.u32()?;
    let triangle_count = c.u32()?;
    let source_triangles = c.u64()?;
    let (width_mm, depth_mm, height_mm, center_x_mm, center_y_mm) = (c.f32()?, c.f32()?, c.f32()?, c.f32()?, c.f32()?);
    let fits_build_volume = c.take(1)?[0] != 0;
    let colour_len = c.take(1)?[0] as usize;
    let colour = std::str::from_utf8(c.take(colour_len)?).ok()?.to_string();
    let positions_len = c.u64()? as usize;
    let positions = c.take(positions_len)?.to_vec();
    let indices_len = c.u64()? as usize;
    let indices = c.take(indices_len)?.to_vec();
    if c.at != bytes.len()
        || positions.len() != vertex_count as usize * 12
        || indices.len() != triangle_count as usize * 12
        || vertex_count == 0
        || triangle_count == 0
    {
        return None;
    }
    // A bad corner number would make the GPU read past the buffer.
    if indices
        .chunks_exact(4)
        .any(|i| u32::from_le_bytes([i[0], i[1], i[2], i[3]]) >= vertex_count)
    {
        return None;
    }
    Some(ModelShape {
        positions,
        indices,
        vertex_count,
        triangle_count,
        source_triangles,
        width_mm,
        depth_mm,
        height_mm,
        center_x_mm,
        center_y_mm,
        fits_build_volume,
        color_hex: (!colour.is_empty()).then_some(colour),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample() -> ModelShape {
        let s = p1s_mock::demo::samples().remove(0);
        crate::shape::read(&s.file_name, &s.bytes, 1).unwrap().unwrap()
    }

    #[test]
    fn a_kept_shape_comes_back_the_same() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("m1-1.bin");
        let shape = sample();
        save(&path, &shape, 100, 7);
        let back = load(&path, 100, 7).expect("kept shape");
        assert_eq!(back.positions, shape.positions);
        assert_eq!(back.indices, shape.indices);
        assert_eq!(back.triangle_count, shape.triangle_count);
        assert_eq!(back.color_hex, shape.color_hex);
        assert_eq!(back.width_mm, shape.width_mm);
    }

    #[test]
    fn a_changed_or_damaged_file_is_not_used() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("m1-1.bin");
        let shape = sample();
        save(&path, &shape, 100, 7);
        assert!(load(&path, 101, 7).is_none(), "the model file changed size");
        assert!(!path.exists(), "a stale shape is removed");
        save(&path, &shape, 100, 7);
        let mut bytes = fs::read(&path).unwrap();
        let n = bytes.len();
        // A corner number far past the end.
        bytes[n - 4..].copy_from_slice(&u32::MAX.to_le_bytes());
        fs::write(&path, &bytes).unwrap();
        assert!(load(&path, 100, 7).is_none());
        fs::write(&path, &bytes[..40]).unwrap();
        assert!(load(&path, 100, 7).is_none());
    }
}
