//! glTF 2.0, as `.gltf` (JSON with embedded or separate buffers) or `.glb`
//! (one binary file). Every triangle primitive of every mesh reachable from
//! the default scene is placed with its node transforms, then the result is
//! turned from glTF's metres and Y-up into millimetres and Z-up.

use serde_json::Value;

use crate::{bad, Error, Mesh, Result, MAX_TRIANGLES};

const GLB_JSON: u32 = 0x4E4F_534A;
const GLB_BIN: u32 = 0x004E_4942;

/// Most node visits while walking a scene. Real files have thousands of
/// nodes at most.
const MAX_NODE_VISITS: usize = 1_000_000;

type Mat = [f64; 16];
const IDENTITY: Mat = [1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1., 0., 0., 0., 0., 1.];

pub fn read(bytes: &[u8], glb: bool, resolve: &dyn Fn(&str) -> Option<Vec<u8>>) -> Result<Mesh> {
    let (json, bin) = if glb { split_glb(bytes)? } else { (bytes, None) };
    let doc: Value = serde_json::from_slice(json).map_err(|e| bad(format!("the glTF JSON is damaged: {e}")))?;

    for ext in arr(&doc, "extensionsRequired").iter().filter_map(Value::as_str) {
        if ext == "KHR_draco_mesh_compression" || ext == "EXT_meshopt_compression" {
            return Err(bad(format!(
                "this glTF is compressed with {ext}, which the app can't read. Download the uncompressed version or STL if the site offers it"
            )));
        }
    }

    let buffers = load_buffers(&doc, bin, resolve)?;
    let ctx = Ctx { doc: &doc, buffers };

    let mut mesh = Mesh::default();
    let nodes = arr(&doc, "nodes");
    let roots: Vec<usize> = match doc
        .get("scenes")
        .and_then(Value::as_array)
        .and_then(|s| s.get(doc.get("scene").and_then(Value::as_u64).unwrap_or(0) as usize))
    {
        Some(scene) => indices(scene.get("nodes")),
        None => {
            // No scene: every node that isn't someone's child.
            let mut is_child = vec![false; nodes.len()];
            for n in nodes {
                for c in indices(n.get("children")) {
                    if let Some(f) = is_child.get_mut(c) {
                        *f = true;
                    }
                }
            }
            (0..nodes.len()).filter(|&i| !is_child[i]).collect()
        }
    };

    if nodes.is_empty() {
        // A file with meshes but no nodes: take every mesh as it is.
        for m in 0..arr(&doc, "meshes").len() {
            ctx.add_mesh(m, &IDENTITY, &mut mesh)?;
        }
    } else {
        let mut stack: Vec<(usize, Mat, usize)> = roots.into_iter().map(|r| (r, IDENTITY, 0)).collect();
        // A node listed as a child more than once, or by several parents,
        // multiplies the walk; a forged file can make it astronomically
        // long within the depth limit, so the walk itself is capped too.
        let mut visits = 0usize;
        while let Some((i, parent, depth)) = stack.pop() {
            if depth > 64 {
                return Err(bad("the glTF node tree is too deep (or loops)"));
            }
            visits += 1;
            if visits > MAX_NODE_VISITS {
                return Err(bad("the glTF node tree is too big (or loops)"));
            }
            let node = nodes
                .get(i)
                .ok_or_else(|| bad("a glTF scene names a node that doesn't exist"))?;
            let world = mul(&parent, &local_matrix(node));
            if let Some(m) = node.get("mesh").and_then(Value::as_u64) {
                ctx.add_mesh(m as usize, &world, &mut mesh)?;
            }
            for c in indices(node.get("children")) {
                stack.push((c, world, depth + 1));
            }
        }
    }

    // Metres, Y up → millimetres, Z up: (x, y, z) → (x, -z, y) × 1000.
    for v in &mut mesh.vertices {
        let [x, y, z] = *v;
        *v = [x * 1000.0, -z * 1000.0, y * 1000.0];
    }
    Ok(mesh)
}

fn split_glb(bytes: &[u8]) -> Result<(&[u8], Option<Vec<u8>>)> {
    let u32_at = |o: usize| -> Result<u32> {
        bytes
            .get(o..o + 4)
            .map(|b| u32::from_le_bytes([b[0], b[1], b[2], b[3]]))
            .ok_or_else(|| bad("the GLB file ends early"))
    };
    if u32_at(4)? != 2 {
        return Err(bad("only glTF 2.0 GLB files are supported"));
    }
    let mut pos = 12;
    let mut json = None;
    let mut bin = None;
    while pos + 8 <= bytes.len() {
        let len = u32_at(pos)? as usize;
        let ty = u32_at(pos + 4)?;
        let data = bytes
            .get(pos + 8..pos + 8 + len)
            .ok_or_else(|| bad("a GLB chunk runs past the end of the file"))?;
        match ty {
            GLB_JSON if json.is_none() => json = Some(data),
            GLB_BIN if bin.is_none() => bin = Some(data.to_vec()),
            _ => {}
        }
        pos += 8 + len;
    }
    Ok((json.ok_or_else(|| bad("the GLB file has no JSON chunk"))?, bin))
}

fn load_buffers(
    doc: &Value,
    mut bin: Option<Vec<u8>>,
    resolve: &dyn Fn(&str) -> Option<Vec<u8>>,
) -> Result<Vec<Vec<u8>>> {
    let mut out = Vec::new();
    for (i, b) in arr(doc, "buffers").iter().enumerate() {
        let data = match b.get("uri").and_then(Value::as_str) {
            Some(uri) if uri.starts_with("data:") => {
                let (_, payload) = uri
                    .split_once(";base64,")
                    .ok_or_else(|| bad("a glTF buffer has a data URI that isn't base64"))?;
                base64(payload)?
            }
            Some(uri) => {
                let path = percent_decode(uri);
                resolve(&path).ok_or_else(|| {
                    bad(format!(
                        "this glTF keeps its geometry in a separate file, {path}. Download the ZIP with all its files, or the GLB version"
                    ))
                })?
            }
            None if i == 0 => bin.take().ok_or_else(|| bad("the glTF buffer has no data"))?,
            None => return Err(bad("a glTF buffer has no data")),
        };
        out.push(data);
    }
    Ok(out)
}

struct Ctx<'a> {
    doc: &'a Value,
    buffers: Vec<Vec<u8>>,
}

impl Ctx<'_> {
    fn add_mesh(&self, index: usize, world: &Mat, out: &mut Mesh) -> Result<()> {
        let m = arr(self.doc, "meshes")
            .get(index)
            .ok_or_else(|| bad("a glTF node names a mesh that doesn't exist"))?;
        // A mirroring transform flips the winding; swap two corners to keep
        // outward-facing normals.
        let flip = det3(world) < 0.0;
        for prim in arr(m, "primitives") {
            let mode = prim.get("mode").and_then(Value::as_u64).unwrap_or(4);
            if !(4..=6).contains(&mode) {
                continue; // points and lines don't print
            }
            if prim
                .get("extensions")
                .and_then(|e| e.get("KHR_draco_mesh_compression"))
                .is_some()
            {
                return Err(bad(
                    "this glTF is Draco-compressed, which the app can't read. Download the uncompressed version or STL if the site offers it",
                ));
            }
            let Some(pos_acc) = prim
                .get("attributes")
                .and_then(|a| a.get("POSITION"))
                .and_then(Value::as_u64)
            else {
                continue;
            };
            let positions = self.read_accessor(pos_acc as usize, 3)?;
            let base = out.vertices.len() as u32;
            let count = positions.len() / 3;
            if out.vertices.len() + count > MAX_TRIANGLES * 3 {
                return Err(Error::TooBig("the glTF file".into()));
            }
            for p in positions.chunks_exact(3) {
                let v = transform(world, [p[0], p[1], p[2]]);
                out.vertices.push([v[0] as f32, v[1] as f32, v[2] as f32]);
            }
            let idx: Vec<u32> = match prim.get("indices").and_then(Value::as_u64) {
                Some(a) => self
                    .read_accessor(a as usize, 1)?
                    .into_iter()
                    .map(|v| v as u32)
                    .collect(),
                None => (0..count as u32).collect(),
            };
            if idx.iter().any(|&i| i as usize >= count) {
                return Err(bad("a glTF primitive has an index past its vertices"));
            }
            let mut push = |a: u32, b: u32, c: u32| -> Result<()> {
                if a == b || b == c || a == c {
                    return Ok(());
                }
                let t = if flip { [a, c, b] } else { [a, b, c] };
                out.add_polygon(&[base + t[0], base + t[1], base + t[2]])
            };
            match mode {
                4 => {
                    for t in idx.chunks_exact(3) {
                        push(t[0], t[1], t[2])?;
                    }
                }
                5 => {
                    for k in 2..idx.len() {
                        if k % 2 == 0 {
                            push(idx[k - 2], idx[k - 1], idx[k])?;
                        } else {
                            push(idx[k - 1], idx[k - 2], idx[k])?;
                        }
                    }
                }
                _ => {
                    for k in 2..idx.len() {
                        push(idx[0], idx[k - 1], idx[k])?;
                    }
                }
            }
        }
        Ok(())
    }

    /// An accessor's values as f64, `comps` per element (1 for scalars,
    /// 3 for VEC3). Normalized integer types are mapped to 0..1 or -1..1.
    fn read_accessor(&self, index: usize, comps: usize) -> Result<Vec<f64>> {
        let a = arr(self.doc, "accessors")
            .get(index)
            .ok_or_else(|| bad("a glTF primitive names an accessor that doesn't exist"))?;
        if a.get("sparse").is_some() {
            return Err(bad("sparse glTF accessors aren't supported"));
        }
        let want_type = if comps == 3 { "VEC3" } else { "SCALAR" };
        if a.get("type").and_then(Value::as_str) != Some(want_type) {
            return Err(bad(format!("a glTF accessor isn't {want_type}")));
        }
        let count = usize::try_from(a.get("count").and_then(Value::as_u64).unwrap_or(0)).unwrap_or(usize::MAX);
        // The count comes from the file. Without this, a tiny file could ask
        // for petabytes (no buffer view means zeros, by the specification)
        // or overflow the bounds check below.
        if count > MAX_TRIANGLES * 3 {
            return Err(Error::TooBig("the glTF file".into()));
        }
        let ctype = a.get("componentType").and_then(Value::as_u64).unwrap_or(0);
        let normalized = a.get("normalized").and_then(Value::as_bool).unwrap_or(false);
        let csize = match ctype {
            5120 | 5121 => 1,
            5122 | 5123 => 2,
            5125 | 5126 => 4,
            _ => return Err(bad("a glTF accessor has an unknown component type")),
        };
        let Some(view_index) = a.get("bufferView").and_then(Value::as_u64) else {
            // No buffer view means all zeros, by the specification.
            return Ok(vec![0.0; count * comps]);
        };
        let view = arr(self.doc, "bufferViews")
            .get(view_index as usize)
            .ok_or_else(|| bad("a glTF accessor names a buffer view that doesn't exist"))?;
        let buffer = self
            .buffers
            .get(view.get("buffer").and_then(Value::as_u64).unwrap_or(0) as usize)
            .ok_or_else(|| bad("a glTF buffer view names a buffer that doesn't exist"))?;
        let view_offset = view.get("byteOffset").and_then(Value::as_u64).unwrap_or(0) as usize;
        let view_len = view.get("byteLength").and_then(Value::as_u64).unwrap_or(0) as usize;
        let elem = csize * comps;
        let stride = view
            .get("byteStride")
            .and_then(Value::as_u64)
            .map_or(elem, |s| usize::try_from(s).unwrap_or(usize::MAX));
        if stride < elem {
            return Err(bad("a glTF buffer view's stride is shorter than its elements"));
        }
        let acc_offset =
            usize::try_from(a.get("byteOffset").and_then(Value::as_u64).unwrap_or(0)).unwrap_or(usize::MAX);
        let data = buffer
            .get(view_offset..view_offset.saturating_add(view_len))
            .ok_or_else(|| bad("a glTF buffer view runs past its buffer"))?;
        let end = count.checked_sub(1).map(|last| {
            last.checked_mul(stride)
                .and_then(|o| o.checked_add(acc_offset))
                .and_then(|o| o.checked_add(elem))
        });
        if let Some(end) = end {
            if end.is_none_or(|e| e > data.len()) {
                return Err(bad("a glTF accessor runs past its buffer view"));
            }
        }
        let mut out = Vec::with_capacity(count * comps);
        for i in 0..count {
            let base = acc_offset + i * stride;
            for c in 0..comps {
                let o = base + c * csize;
                let b = &data[o..o + csize];
                let v = match ctype {
                    5120 => norm(b[0] as i8 as f64, 127.0, normalized),
                    5121 => norm(b[0] as f64, 255.0, normalized),
                    5122 => norm(i16::from_le_bytes([b[0], b[1]]) as f64, 32767.0, normalized),
                    5123 => norm(u16::from_le_bytes([b[0], b[1]]) as f64, 65535.0, normalized),
                    5125 => u32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f64,
                    _ => f32::from_le_bytes([b[0], b[1], b[2], b[3]]) as f64,
                };
                out.push(v);
            }
        }
        Ok(out)
    }
}

fn norm(v: f64, max: f64, normalized: bool) -> f64 {
    if normalized {
        (v / max).max(-1.0)
    } else {
        v
    }
}

fn arr<'a>(v: &'a Value, key: &str) -> &'a [Value] {
    v.get(key).and_then(Value::as_array).map_or(&[], Vec::as_slice)
}

fn indices(v: Option<&Value>) -> Vec<usize> {
    v.and_then(Value::as_array)
        .map(|a| a.iter().filter_map(Value::as_u64).map(|i| i as usize).collect())
        .unwrap_or_default()
}

fn nums<const N: usize>(v: Option<&Value>) -> Option<[f64; N]> {
    let a = v?.as_array()?;
    if a.len() != N {
        return None;
    }
    let mut out = [0.0; N];
    for (o, x) in out.iter_mut().zip(a) {
        *o = x.as_f64()?;
    }
    Some(out)
}

/// A node's own transform: `matrix`, or translation × rotation × scale.
fn local_matrix(node: &Value) -> Mat {
    if let Some(m) = nums::<16>(node.get("matrix")) {
        return m;
    }
    let t = nums::<3>(node.get("translation")).unwrap_or([0.0; 3]);
    let [x, y, z, w] = nums::<4>(node.get("rotation")).unwrap_or([0.0, 0.0, 0.0, 1.0]);
    let s = nums::<3>(node.get("scale")).unwrap_or([1.0; 3]);
    // Column-major rotation from a unit quaternion.
    let r = [
        1.0 - 2.0 * (y * y + z * z),
        2.0 * (x * y + z * w),
        2.0 * (x * z - y * w),
        2.0 * (x * y - z * w),
        1.0 - 2.0 * (x * x + z * z),
        2.0 * (y * z + x * w),
        2.0 * (x * z + y * w),
        2.0 * (y * z - x * w),
        1.0 - 2.0 * (x * x + y * y),
    ];
    [
        r[0] * s[0],
        r[1] * s[0],
        r[2] * s[0],
        0.0,
        r[3] * s[1],
        r[4] * s[1],
        r[5] * s[1],
        0.0,
        r[6] * s[2],
        r[7] * s[2],
        r[8] * s[2],
        0.0,
        t[0],
        t[1],
        t[2],
        1.0,
    ]
}

/// a × b, both column-major.
fn mul(a: &Mat, b: &Mat) -> Mat {
    let mut out = [0.0; 16];
    for col in 0..4 {
        for row in 0..4 {
            out[col * 4 + row] = (0..4).map(|k| a[k * 4 + row] * b[col * 4 + k]).sum();
        }
    }
    out
}

fn transform(m: &Mat, p: [f64; 3]) -> [f64; 3] {
    [
        m[0] * p[0] + m[4] * p[1] + m[8] * p[2] + m[12],
        m[1] * p[0] + m[5] * p[1] + m[9] * p[2] + m[13],
        m[2] * p[0] + m[6] * p[1] + m[10] * p[2] + m[14],
    ]
}

fn det3(m: &Mat) -> f64 {
    m[0] * (m[5] * m[10] - m[9] * m[6]) - m[4] * (m[1] * m[10] - m[9] * m[2]) + m[8] * (m[1] * m[6] - m[5] * m[2])
}

fn base64(s: &str) -> Result<Vec<u8>> {
    fn val(c: u8) -> Option<u32> {
        Some(match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return None,
        } as u32)
    }
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    let mut acc = 0u32;
    let mut bits = 0;
    for &c in s.as_bytes() {
        if c == b'=' {
            break;
        }
        if c.is_ascii_whitespace() {
            continue;
        }
        acc = (acc << 6) | val(c).ok_or_else(|| bad("a glTF data URI isn't valid base64"))?;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    Ok(out)
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let hex = |c: u8| (c as char).to_digit(16).map(|d| d as u8);
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' && i + 2 < b.len() {
            if let (Some(h), Some(l)) = (hex(b[i + 1]), hex(b[i + 2])) {
                out.push(h * 16 + l);
                i += 3;
                continue;
            }
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}
