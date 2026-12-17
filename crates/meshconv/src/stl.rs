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

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    if is_binary(bytes) {
        read_binary(bytes)
    } else {
        read_ascii(bytes)
    }
}

fn read_binary(bytes: &[u8]) -> Result<Mesh> {
    let n = u32::from_le_bytes([bytes[80], bytes[81], bytes[82], bytes[83]]) as usize;
    if n > MAX_TRIANGLES {
        return Err(crate::Error::TooBig("the STL".into()));
    }
    let mut mesh = Mesh::default();
    for t in 0..n {
        let base = 84 + t * 50 + 12;
        let f = |o: usize| {
            let o = base + o * 4;
            f32::from_le_bytes([bytes[o], bytes[o + 1], bytes[o + 2], bytes[o + 3]])
        };
        let first = mesh.vertices.len() as u32;
        for c in 0..3 {
            mesh.vertices.push([f(c * 3), f(c * 3 + 1), f(c * 3 + 2)]);
        }
        mesh.triangles.push([first, first + 1, first + 2]);
    }
    Ok(mesh)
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
                        .and_then(|t| t.parse().ok())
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
