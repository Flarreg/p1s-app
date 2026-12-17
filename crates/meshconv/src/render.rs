//! A small software renderer for library thumbnails.
//!
//! A slice server running OrcaSlicer or Bambu Studio without a screen
//! writes blank plate pictures, so models sliced that way had empty tiles.
//! This draws the mesh itself: orthographic, from the front right and 30°
//! above (the angle Bambu Studio uses for its plate pictures), one key light
//! and an ambient term, both sides of every face lit, 2× supersampled, on a
//! transparent background so it sits on light and dark tiles alike.

use std::io::Write;

use crate::Mesh;

/// Base colour: a light grey, like unpainted PLA.
const BASE: [f32; 3] = [0.84, 0.85, 0.87];
const AMBIENT: f32 = 0.34;
/// Key light from the upper left, a weaker fill from the right so the
/// shaded side keeps its detail.
const KEY: f32 = 0.56;
const FILL: f32 = 0.22;
/// Supersampling per axis.
const SS: usize = 2;

/// An RGBA PNG `size` pixels square, or `None` for an empty mesh.
pub fn png(mesh: &Mesh, size: u32) -> Option<Vec<u8>> {
    let size = size.clamp(16, 2048) as usize;
    let rgba = draw(mesh, size)?;
    Some(encode_png(&rgba, size as u32, size as u32))
}

fn dot(a: [f32; 3], b: [f32; 3]) -> f32 {
    a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
}

fn cross(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
    [
        a[1] * b[2] - a[2] * b[1],
        a[2] * b[0] - a[0] * b[2],
        a[0] * b[1] - a[1] * b[0],
    ]
}

fn unit(v: [f32; 3]) -> [f32; 3] {
    let l = dot(v, v).sqrt();
    if l > 0.0 {
        [v[0] / l, v[1] / l, v[2] / l]
    } else {
        v
    }
}

/// Straight (not premultiplied) RGBA, `size` × `size`.
fn draw(mesh: &Mesh, size: usize) -> Option<Vec<u8>> {
    if mesh.triangles.is_empty() {
        return None;
    }
    let (az, el) = (35f32.to_radians(), 30f32.to_radians());
    // Toward the camera, screen right, screen up.
    let cam = [az.sin() * el.cos(), -az.cos() * el.cos(), el.sin()];
    let right = [az.cos(), az.sin(), 0.0];
    let up = cross(cam, right);
    let mix = |a: f32, b: f32, c: f32| {
        unit([
            a * cam[0] + b * right[0] + c * up[0],
            a * cam[1] + b * right[1] + c * up[1],
            a * cam[2] + b * right[2] + c * up[2],
        ])
    };
    let key = mix(1.0, -0.45, 0.55);
    let fill = mix(0.6, 1.0, -0.1);

    // Project every vertex once: (x, y, depth), depth larger is nearer.
    let proj: Vec<[f32; 3]> = mesh
        .vertices
        .iter()
        .map(|&v| [dot(v, right), dot(v, up), dot(v, cam)])
        .collect();
    let (mut lo, mut hi) = ([f32::INFINITY; 2], [f32::NEG_INFINITY; 2]);
    for t in &mesh.triangles {
        for &i in t {
            let p = proj[i as usize];
            for k in 0..2 {
                lo[k] = lo[k].min(p[k]);
                hi[k] = hi[k].max(p[k]);
            }
        }
    }
    let span = (hi[0] - lo[0]).max(hi[1] - lo[1]);
    if !span.is_finite() || span <= 0.0 {
        return None;
    }
    let n = size * SS;
    let scale = n as f32 * 0.86 / span;
    let (cx, cy) = ((lo[0] + hi[0]) / 2.0, (lo[1] + hi[1]) / 2.0);
    let half = n as f32 / 2.0;
    let to_px = |p: [f32; 3]| [(p[0] - cx) * scale + half, half - (p[1] - cy) * scale, p[2]];

    let mut depth = vec![f32::NEG_INFINITY; n * n];
    let mut shade = vec![0f32; n * n];
    for t in &mesh.triangles {
        let [a, b, c] = t.map(|i| mesh.vertices[i as usize]);
        let mut nrm = unit(cross(
            [b[0] - a[0], b[1] - a[1], b[2] - a[2]],
            [c[0] - a[0], c[1] - a[1], c[2] - a[2]],
        ));
        if dot(nrm, cam) < 0.0 {
            nrm = [-nrm[0], -nrm[1], -nrm[2]];
        }
        let lit = (AMBIENT + KEY * dot(nrm, key).max(0.0) + FILL * dot(nrm, fill).max(0.0)).min(1.0);
        let [p0, p1, p2] = t.map(|i| to_px(proj[i as usize]));
        let area = (p1[0] - p0[0]) * (p2[1] - p0[1]) - (p1[1] - p0[1]) * (p2[0] - p0[0]);
        if area.abs() < 1e-12 || !area.is_finite() {
            continue;
        }
        let x0 = p0[0].min(p1[0]).min(p2[0]).floor().max(0.0) as usize;
        let x1 = (p0[0].max(p1[0]).max(p2[0]).ceil() as isize).clamp(0, n as isize - 1) as usize;
        let y0 = p0[1].min(p1[1]).min(p2[1]).floor().max(0.0) as usize;
        let y1 = (p0[1].max(p1[1]).max(p2[1]).ceil() as isize).clamp(0, n as isize - 1) as usize;
        if x0 > x1 || y0 > y1 {
            continue;
        }
        let inv = 1.0 / area;
        for y in y0..=y1 {
            let py = y as f32 + 0.5;
            for x in x0..=x1 {
                let px = x as f32 + 0.5;
                let w0 = ((p1[0] - px) * (p2[1] - py) - (p1[1] - py) * (p2[0] - px)) * inv;
                let w1 = ((p2[0] - px) * (p0[1] - py) - (p2[1] - py) * (p0[0] - px)) * inv;
                let w2 = 1.0 - w0 - w1;
                if w0 < 0.0 || w1 < 0.0 || w2 < 0.0 {
                    continue;
                }
                let z = w0 * p0[2] + w1 * p1[2] + w2 * p2[2];
                let k = y * n + x;
                if z > depth[k] {
                    depth[k] = z;
                    shade[k] = lit;
                }
            }
        }
    }

    // Average each SS × SS block into one pixel.
    let mut out = vec![0u8; size * size * 4];
    for y in 0..size {
        for x in 0..size {
            let (mut sum, mut covered) = (0f32, 0usize);
            for dy in 0..SS {
                for dx in 0..SS {
                    let k = (y * SS + dy) * n + x * SS + dx;
                    if depth[k] > f32::NEG_INFINITY {
                        sum += shade[k];
                        covered += 1;
                    }
                }
            }
            if covered == 0 {
                continue;
            }
            let s = sum / covered as f32;
            let o = (y * size + x) * 4;
            for ch in 0..3 {
                out[o + ch] = (BASE[ch] * s * 255.0).round().clamp(0.0, 255.0) as u8;
            }
            out[o + 3] = (covered * 255 / (SS * SS)) as u8;
        }
    }
    Some(out)
}

fn crc32(chunks: &[&[u8]]) -> u32 {
    let mut table = [0u32; 256];
    for (i, slot) in table.iter_mut().enumerate() {
        let mut c = i as u32;
        for _ in 0..8 {
            c = if c & 1 != 0 { 0xedb8_8320 ^ (c >> 1) } else { c >> 1 };
        }
        *slot = c;
    }
    let mut crc = !0u32;
    for data in chunks {
        for &b in *data {
            crc = table[((crc ^ u32::from(b)) & 0xff) as usize] ^ (crc >> 8);
        }
    }
    !crc
}

fn chunk(out: &mut Vec<u8>, kind: &[u8; 4], data: &[u8]) {
    out.extend_from_slice(&(data.len() as u32).to_be_bytes());
    out.extend_from_slice(kind);
    out.extend_from_slice(data);
    out.extend_from_slice(&crc32(&[kind, data]).to_be_bytes());
}

/// 8-bit RGBA PNG with no row filters, zlib-compressed.
fn encode_png(rgba: &[u8], w: u32, h: u32) -> Vec<u8> {
    let mut raw = Vec::with_capacity((w as usize * 4 + 1) * h as usize);
    for row in rgba.chunks(w as usize * 4) {
        raw.push(0);
        raw.extend_from_slice(row);
    }
    let mut z = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    // Writing to a Vec can't fail.
    z.write_all(&raw).expect("in-memory write");
    let idat = z.finish().expect("in-memory write");

    let mut out = b"\x89PNG\r\n\x1a\n".to_vec();
    let mut ihdr = Vec::with_capacity(13);
    ihdr.extend_from_slice(&w.to_be_bytes());
    ihdr.extend_from_slice(&h.to_be_bytes());
    ihdr.extend_from_slice(&[8, 6, 0, 0, 0]);
    chunk(&mut out, b"IHDR", &ihdr);
    chunk(&mut out, b"IDAT", &idat);
    chunk(&mut out, b"IEND", &[]);
    out
}

#[cfg(test)]
pub(crate) fn draw_for_test(mesh: &Mesh, size: usize) -> Option<Vec<u8>> {
    draw(mesh, size)
}

#[cfg(test)]
pub(crate) fn crc_for_test(data: &[u8]) -> u32 {
    crc32(&[data])
}
