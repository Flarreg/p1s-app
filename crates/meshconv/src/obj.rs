//! Wavefront OBJ: `v` and `f` lines. Read for previews only; the slicer
//! takes OBJ as it is. Texture and normal indices (`f 1/2/3`) are ignored,
//! negative indices count back from the last vertex.

use crate::{bad, Mesh, Result};

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    let text = String::from_utf8_lossy(bytes);
    let mut mesh = Mesh::default();
    let mut idx = Vec::new();
    for (n, line) in text.lines().enumerate() {
        let line = line.split('#').next().unwrap_or("").trim();
        let mut parts = line.split_whitespace();
        match parts.next() {
            Some("v") => {
                let mut c = [0f32; 3];
                for slot in &mut c {
                    *slot = parts
                        .next()
                        .and_then(|s| s.parse().ok())
                        .ok_or_else(|| bad(format!("line {}: a vertex needs three numbers", n + 1)))?;
                }
                mesh.vertices.push(c);
            }
            Some("f") => {
                idx.clear();
                let count = mesh.vertices.len() as i64;
                for p in parts {
                    let first = p.split('/').next().unwrap_or("");
                    let i: i64 = first
                        .parse()
                        .map_err(|_| bad(format!("line {}: bad face index {p:?}", n + 1)))?;
                    let i = if i < 0 { count + i } else { i - 1 };
                    if i < 0 || i >= count {
                        return Err(bad(format!("line {}: face index {first} is out of range", n + 1)));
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
