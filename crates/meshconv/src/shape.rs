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
use std::hash::{BuildHasherDefault, Hasher};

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

/// A hasher for grid cells and float bit patterns: one multiply and xor a
/// word (the Fx hash rustc uses). The keys come from the file, but a bad
/// spread only slows the preview down; it can't change what it shows.
#[derive(Default, Clone, Copy)]
struct CellHasher(u64);

impl Hasher for CellHasher {
    #[inline]
    fn write(&mut self, bytes: &[u8]) {
        for &b in bytes {
            self.write_u32(b as u32);
        }
    }
    #[inline]
    fn write_u32(&mut self, i: u32) {
        self.0 = (self.0.rotate_left(5) ^ i as u64).wrapping_mul(0x51_7c_c1_b7_27_22_0a_95);
    }
    #[inline]
    fn write_usize(&mut self, i: usize) {
        self.write_u32(i as u32);
        self.write_u32((i as u64 >> 32) as u32);
    }
    #[inline]
    fn finish(&self) -> u64 {
        self.0
    }
}

type CellMap = HashMap<[u32; 3], u32, BuildHasherDefault<CellHasher>>;

/// Corners merged in cells of a grid: averaged positions and the
/// triangles left. Each input corner carries a weight, how many corners of
/// the original file it stands for, so clustering a welded mesh averages
/// exactly as clustering the file would.
struct Clustered {
    positions: Vec<[f32; 3]>,
    weights: Vec<u32>,
    triangles: Vec<[u32; 3]>,
}

/// Merge corners that sit in the same cell of a grid with cells `cell` mm
/// wide (0 merges only identical corners), dropping triangles that
/// collapse. Positions in a cell are averaged, by weight. A vertex no
/// triangle uses is left out.
fn cluster(vertices: &[[f32; 3]], weights: Option<&[u32]>, tris: &[[u32; 3]], lo: [f32; 3], cell: f32) -> Clustered {
    let mut ids = CellMap::with_capacity_and_hasher(vertices.len().min(1 << 22), Default::default());
    let mut sums: Vec<[f64; 3]> = Vec::new();
    let mut counts: Vec<u32> = Vec::new();
    let mut remap = vec![u32::MAX; vertices.len()];
    let inv = if cell > 0.0 { 1.0 / cell } else { 0.0 };
    let key = |v: [f32; 3]| -> [u32; 3] {
        if cell > 0.0 {
            [0, 1, 2].map(|k| ((v[k] - lo[k]) * inv) as u32)
        } else {
            v.map(f32::to_bits)
        }
    };
    let mut triangles = Vec::with_capacity(tris.len());
    for t in tris {
        let mut out = [0u32; 3];
        for (slot, &i) in out.iter_mut().zip(t) {
            let i = i as usize;
            if remap[i] == u32::MAX {
                let v = vertices[i];
                let w = weights.map_or(1, |w| w[i]);
                let next = sums.len() as u32;
                let id = *ids.entry(key(v)).or_insert(next);
                if id == next {
                    sums.push([0.0; 3]);
                    counts.push(0);
                }
                let s = &mut sums[id as usize];
                let wf = w as f64;
                s[0] += v[0] as f64 * wf;
                s[1] += v[1] as f64 * wf;
                s[2] += v[2] as f64 * wf;
                counts[id as usize] += w;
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
        .zip(&counts)
        .map(|(s, &n)| {
            let n = n as f64;
            [(s[0] / n) as f32, (s[1] / n) as f32, (s[2] / n) as f32]
        })
        .collect();
    Clustered {
        positions,
        weights: counts,
        triangles,
    }
}

/// Weld, simplify to `budget` triangles if needed, and centre. `None` for a
/// mesh with nothing to draw.
pub fn prepare(mesh: &Mesh, budget: usize) -> Option<Shape> {
    let (lo, hi) = bounds(mesh)?;
    let source_triangles = mesh.triangles.len();
    // Weld identical corners first when the file repeats them, as STL does
    // (a corner about six times): every clustering try after that hashes a
    // sixth as many corners, and the weights keep the averages what they'd
    // be on the file. An indexed mesh (OBJ, PLY, 3MF) over the budget is
    // clustered as it is, since welding it would be a pass that saves
    // nothing.
    let soup = mesh.vertices.len() >= 2 * mesh.triangles.len();
    let welded = (soup || source_triangles <= budget).then(|| cluster(&mesh.vertices, None, &mesh.triangles, lo, 0.0));
    let (positions, triangles) = match welded {
        Some(w) if w.triangles.len() <= budget => (w.positions, w.triangles),
        welded => {
            let (v, wts, t) = match &welded {
                Some(w) => (
                    w.positions.as_slice(),
                    Some(w.weights.as_slice()),
                    w.triangles.as_slice(),
                ),
                None => (mesh.vertices.as_slice(), None, mesh.triangles.as_slice()),
            };
            // A closed surface clustered on a g x g x g grid keeps roughly
            // 4 g^2 triangles; start there and shrink the grid until it fits.
            let largest = (0..3).map(|k| hi[k] - lo[k]).fold(0.0f32, f32::max).max(1e-3);
            let mut g = ((budget as f32) / 4.0).sqrt().max(8.0);
            let mut c = cluster(v, wts, t, lo, largest / g);
            for _ in 1..12 {
                if c.triangles.len() <= budget {
                    break;
                }
                // Shrink by how far over the budget this try landed, with a
                // little to spare. Real meshes lose triangles closer to g
                // than g^2 near the budget (dense regions merge first), so
                // the plain ratio lands under in one more try nearly always.
                let over = budget as f32 / c.triangles.len() as f32 * 0.97;
                g *= over.clamp(0.5, 0.95);
                c = cluster(v, wts, t, lo, largest / g);
            }
            (c.positions, c.triangles)
        }
    };
    if triangles.is_empty() {
        return None;
    }
    let mut positions = positions;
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
