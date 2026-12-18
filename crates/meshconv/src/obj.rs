//! Wavefront OBJ: `v` and `f` lines. Read for previews only; the slicer
//! takes OBJ as it is. Texture and normal indices (`f 1/2/3`) are ignored,
//! negative indices count back from the last vertex.

use crate::{bad, Mesh, Result};

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    // Read as bytes: every keyword, number and separator is ASCII, so the
    // whole-file UTF-8 check and copy the text route cost (a third of the
    // time on a big file) buy nothing. Bytes that aren't ASCII only ever
    // sit inside a token, where they make it not a number, as before.
    let mut mesh = Mesh::default();
    // A rough size: "v x y z" lines run about 30 bytes, "f a b c" about 20.
    mesh.vertices.reserve(bytes.len() / 80);
    mesh.triangles.reserve(bytes.len() / 50);
    let mut idx = Vec::new();
    for (n, line) in bytes.split(|&b| b == b'\n').enumerate() {
        let line = match line.iter().position(|&b| b == b'#') {
            Some(c) => &line[..c],
            None => line,
        };
        let mut parts = line.split(|b| b.is_ascii_whitespace()).filter(|t| !t.is_empty());
        match parts.next() {
            Some(b"v") => {
                let mut c = [0f32; 3];
                for slot in &mut c {
                    *slot = parts
                        .next()
                        .and_then(|t| std::str::from_utf8(t).ok())
                        .and_then(crate::num::f32)
                        .ok_or_else(|| bad(format!("line {}: a vertex needs three numbers", n + 1)))?;
                }
                mesh.vertices.push(c);
            }
            Some(b"f") => {
                idx.clear();
                let count = mesh.vertices.len() as i64;
                for p in parts {
                    let first = p.split(|&b| b == b'/').next().unwrap_or(b"");
                    let i = index(first).ok_or_else(|| {
                        bad(format!(
                            "line {}: bad face index {:?}",
                            n + 1,
                            String::from_utf8_lossy(p)
                        ))
                    })?;
                    let i = if i < 0 { count + i } else { i - 1 };
                    if i < 0 || i >= count {
                        return Err(bad(format!(
                            "line {}: face index {} is out of range",
                            n + 1,
                            String::from_utf8_lossy(first)
                        )));
                    }
                    idx.push(i as u32);
                }
                mesh.add_polygon(&idx)?;
            }
            _ => {}
        }
    }
    Ok(mesh)
}

/// A face index, the same as `str::parse::<i64>`: digits with an optional
/// sign, read without going through a string.
fn index(b: &[u8]) -> Option<i64> {
    let (neg, digits) = match b.first()? {
        b'-' => (true, &b[1..]),
        b'+' => (false, &b[1..]),
        _ => (false, b),
    };
    if digits.is_empty() || digits.len() > 18 || !digits.iter().all(u8::is_ascii_digit) {
        return None;
    }
    let v = digits.iter().fold(0i64, |v, &d| v * 10 + (d - b'0') as i64);
    Some(if neg { -v } else { v })
}
