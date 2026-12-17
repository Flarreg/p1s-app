//! A model's shape made ready for the 3D preview on the iPad.
//!
//! The app draws it with SceneKit straight from two buffers: positions
//! (`f32` x, y, z) and triangle corners (`u32`). Normals aren't sent; the
//! shader works out a flat normal per pixel, which looks right on printed
//! parts (hard edges stay hard) and halves the memory.
//!
//! STL repeats every corner, so corners are welded first. Meshes over the
//! triangle budget are simplified by vertex clustering: the box around the
//! model is cut into a grid, the corners in each cell become one, and
//! triangles that collapse are dropped. It keeps the outline and costs one
//! pass a try; the cells shrink until the result fits.

use std::collections::HashMap;

use crate::Mesh;

/// Triangles the preview draws at most. An A14 (iPad 10th generation)
/// keeps 60 frames a second at this size with room to spare, and the
/// buffers stay near 10 MB.
pub const PREVIEW_TRIANGLES: usize = 600_000;

/// What the preview draws, in millimetres, with the model's footprint
/// centred on the origin and its lowest point at z = 0. Its place on the
/// plate is kept in `offset_mm`.
#[derive(Debug, Clone, PartialEq)]
pub struct Shape {
    pub positions: Vec<[f32; 3]>,
    pub triangles: Vec<[u32; 3]>,
    /// Width, depth and height of the bounding box.
    pub size_mm: [f32; 3],
    /// Where the centre of the footprint was in the file (x, y), and its
    /// lowest z.
    pub offset_mm: [f32; 3],
    /// Triangles in the file, before any simplifying.
    pub source_triangles: usize,
}

impl Shape {
    pub fn simplified(&self) -> bool {
        self.triangles.len() < self.source_triangles
    }

    /// Positions as little-endian `f32`s, for the GPU.
    pub fn position_bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.positions.len() * 12);
        for v in &self.positions {
            for c in v {
                out.extend_from_slice(&c.to_le_bytes());
            }
        }
        out
    }

    /// Triangle corners as little-endian `u32`s.
    pub fn index_bytes(&self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.triangles.len() * 12);
        for t in &self.triangles {
            for i in t {
                out.extend_from_slice(&i.to_le_bytes());
            }
        }
        out
    }
}

fn bounds(mesh: &Mesh) -> Option<([f32; 3], [f32; 3])> {
    let mut lo = [f32::INFINITY; 3];
    let mut hi = [f32::NEG_INFINITY; 3];
    for t in &mesh.triangles {
        for &i in t {
            let v = mesh.vertices[i as usize];
            for k in 0..3 {
                lo[k] = lo[k].min(v[k]);
                hi[k] = hi[k].max(v[k]);
            }
        }
    }
    (lo.iter().chain(&hi).all(|c| c.is_finite())).then_some((lo, hi))
}

/// Merge corners that sit in the same cell of a grid with cells `cell` mm
/// wide (0 merges only identical corners), dropping triangles that
/// collapse. Positions in a cell are averaged.
fn cluster(mesh: &Mesh, lo: [f32; 3], cell: f32) -> (Vec<[f32; 3]>, Vec<[u32; 3]>) {
    let mut ids: HashMap<[u32; 3], u32> = HashMap::with_capacity(mesh.vertices.len().min(1 << 22));
    let mut sums: Vec<[f64; 4]> = Vec::new();
    let mut remap = vec![u32::MAX; mesh.vertices.len()];
    let key = |v: [f32; 3]| -> [u32; 3] {
        if cell > 0.0 {
            [0, 1, 2].map(|k| ((v[k] - lo[k]) / cell) as u32)
        } else {
            v.map(f32::to_bits)
        }
    };
    let mut triangles = Vec::with_capacity(mesh.triangles.len());
    for t in &mesh.triangles {
        let mut out = [0u32; 3];
        for (slot, &i) in out.iter_mut().zip(t) {
            let i = i as usize;
            if remap[i] == u32::MAX {
                let v = mesh.vertices[i];
                let next = sums.len() as u32;
                let id = *ids.entry(key(v)).or_insert(next);
                if id == next {
                    sums.push([0.0; 4]);
                }
                let s = &mut sums[id as usize];
                s[0] += v[0] as f64;
                s[1] += v[1] as f64;
                s[2] += v[2] as f64;
                s[3] += 1.0;
                remap[i] = id;
            }
            *slot = remap[i];
        }
        if out[0] != out[1] && out[1] != out[2] && out[0] != out[2] {
            triangles.push(out);
        }
    }
    let positions = sums
        .iter()
        .map(|s| [(s[0] / s[3]) as f32, (s[1] / s[3]) as f32, (s[2] / s[3]) as f32])
        .collect();
    (positions, triangles)
}

/// Weld, simplify to `budget` triangles if needed, and centre. `None` for a
/// mesh with nothing to draw.
pub fn prepare(mesh: &Mesh, budget: usize) -> Option<Shape> {
    let (lo, hi) = bounds(mesh)?;
    let source_triangles = mesh.triangles.len();
    // Welding never removes triangles, so a mesh over budget goes straight
    // to clustering, which welds too.
    let (mut positions, mut triangles) = if source_triangles <= budget {
        cluster(mesh, lo, 0.0)
    } else {
        (Vec::new(), vec![[0, 0, 0]; budget + 1])
    };
    if triangles.len() > budget {
        // A closed surface clustered on a g x g x g grid keeps roughly
        // 4 g^2 triangles; start there and shrink the grid until it fits.
        let largest = (0..3).map(|k| hi[k] - lo[k]).fold(0.0f32, f32::max).max(1e-3);
        let mut g = ((budget as f32) / 4.0).sqrt().max(8.0);
        for _ in 0..12 {
            let (p, t) = cluster(mesh, lo, largest / g);
            positions = p;
            triangles = t;
            if triangles.len() <= budget {
                break;
            }
            g *= 0.8;
        }
    }
    if triangles.is_empty() {
        return None;
    }
    let size = [hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]];
    let offset = [(lo[0] + hi[0]) / 2.0, (lo[1] + hi[1]) / 2.0, lo[2]];
    for v in &mut positions {
        for k in 0..3 {
            v[k] -= offset[k];
        }
    }
    Some(Shape {
        positions,
        triangles,
        size_mm: size,
        offset_mm: offset,
        source_triangles,
    })
}
