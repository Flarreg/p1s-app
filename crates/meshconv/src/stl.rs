//! STL, ASCII and binary.

use crate::{bad, Mesh, Result, MAX_TRIANGLES};

/// Binary STL: 80-byte header, u32 count, 50 bytes a triangle. Some
/// exporters write "solid" at the start of a binary header, so the size is
/// what decides.
pub fn is_binary(bytes: &[u8]) -> bool {
    if bytes.len() < 84 {
        return false;
    }
    let n = u32::from_le_bytes([bytes[80], bytes[81], bytes[82], bytes[83]]) as usize;
    n.checked_mul(50).and_then(|b| b.checked_add(84)) == Some(bytes.len())
}

pub fn looks_like(bytes: &[u8]) -> bool {
    if is_binary(bytes) {
        return true;
    }
    let head = &bytes[..bytes.len().min(1024)];
    head.starts_with(b"solid") && head.windows(5).any(|w| w == b"facet")
}

/// Text STL: `solid` and then `facet` lines. Binary files often start
/// with `solid` too, so the word alone isn't enough.
fn is_ascii(bytes: &[u8]) -> bool {
    let head = &bytes[..bytes.len().min(1024)];
    let start = head.iter().position(|b| !b.is_ascii_whitespace()).unwrap_or(head.len());
    // Valid text, allowing a character cut off at the end of the sample.
    let text = match std::str::from_utf8(head) {
        Ok(_) => true,
        Err(e) => e.error_len().is_none(),
    };
    text && head[start..].starts_with(b"solid")
        && (head.windows(5).any(|w| w == b"facet") || head.windows(8).any(|w| w == b"endsolid"))
}

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    if is_binary(bytes) {
        let n = u32::from_le_bytes([bytes[80], bytes[81], bytes[82], bytes[83]]) as usize;
        read_binary(bytes, n)
    } else if is_ascii(bytes) || bytes.len() < 84 {
        read_ascii(bytes)
    } else {
        // Binary with a count that doesn't match the length: padding after
        // the last triangle, or a count the exporter never filled in, are
        // read. A count bigger than the file holds means the file was cut
        // off (a download that stopped): refuse it rather than print part
        // of the model.
        let fit = (bytes.len() - 84) / 50;
        let n = u32::from_le_bytes([bytes[80], bytes[81], bytes[82], bytes[83]]) as usize;
        if n > fit {
            return Err(bad(format!(
                "the STL is cut off: it says {n} triangles but holds {fit}; download it again"
            )));
        }
        let n = if n == 0 { fit } else { n };
        if n == 0 {
            return read_ascii(bytes);
        }
        read_binary(bytes, n)
    }
}

fn read_binary(bytes: &[u8], n: usize) -> Result<Mesh> {
    if n > MAX_TRIANGLES {
        return Err(crate::Error::TooBig("the STL".into()));
    }
    // Sized up front (the count was checked against the file's length), so
    // a million-triangle file is three allocations, not sixty regrowths.
    let mut vertices = Vec::with_capacity(n * 3);
    let mut triangles = Vec::with_capacity(n);
    let f = |b: &[u8]| f32::from_le_bytes([b[0], b[1], b[2], b[3]]);
    for (t, rec) in bytes[84..84 + n * 50].as_chunks::<50>().0.iter().enumerate() {
        // Skip the 12-byte normal; the corners follow, then 2 spare bytes.
        let c = &rec[12..48];
        for k in 0..3 {
            let v = &c[k * 12..k * 12 + 12];
            vertices.push([f(&v[0..4]), f(&v[4..8]), f(&v[8..12])]);
        }
        let first = (t * 3) as u32;
        triangles.push([first, first + 1, first + 2]);
    }
    Ok(Mesh { vertices, triangles })
}

fn read_ascii(bytes: &[u8]) -> Result<Mesh> {
    let text = std::str::from_utf8(bytes).map_err(|_| bad("the STL is neither binary nor text"))?;
    let mut mesh = Mesh::default();
    let mut corners: Vec<u32> = Vec::with_capacity(3);
    let mut tokens = text.split_ascii_whitespace();
    while let Some(tok) = tokens.next() {
        match tok {
            "vertex" => {
                let mut v = [0f32; 3];
                for c in &mut v {
                    *c = tokens
                        .next()
                        .and_then(crate::num::f32)
                        .ok_or_else(|| bad("an STL vertex has a coordinate that isn't a number"))?;
                }
                corners.push(mesh.vertices.len() as u32);
                mesh.vertices.push(v);
            }
            "endloop" => {
                mesh.add_polygon(&corners)?;
                corners.clear();
            }
            _ => {}
        }
    }
    Ok(mesh)
}
