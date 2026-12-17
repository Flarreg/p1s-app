//! OFF (Object File Format): a header line ending in "OFF", then counts,
//! vertices and faces. Variants such as COFF and NOFF add colours or normals
//! after the numbers we read, which are ignored.

use crate::{bad, Mesh, Result, MAX_TRIANGLES};

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    let text = String::from_utf8_lossy(bytes);
    // Strip comments and blank lines; keep each line's numbers together,
    // since faces are one per line with optional colours after them.
    let mut lines = text
        .lines()
        .map(|l| l.split('#').next().unwrap_or("").trim())
        .filter(|l| !l.is_empty());

    let header = lines.next().ok_or_else(|| bad("the OFF file is empty"))?;
    let first_word = header.split_whitespace().next().unwrap_or("");
    if !first_word.ends_with("OFF") {
        return Err(bad("the OFF file has no OFF header"));
    }
    if first_word.starts_with('4') || first_word.contains("ST") {
        return Err(bad("this OFF variant (4D or textured) isn't supported"));
    }
    // The counts may follow the keyword on the same line.
    let rest: Vec<&str> = header.split_whitespace().skip(1).collect();
    let counts_line: Vec<&str> = if rest.is_empty() {
        lines
            .next()
            .ok_or_else(|| bad("the OFF file has no counts"))?
            .split_whitespace()
            .collect()
    } else {
        rest
    };
    let count = |i: usize| -> Result<usize> {
        counts_line
            .get(i)
            .and_then(|t| t.parse().ok())
            .ok_or_else(|| bad("the OFF counts aren't numbers"))
    };
    let (nv, nf) = (count(0)?, count(1)?);
    if nv > MAX_TRIANGLES * 3 || nf > MAX_TRIANGLES {
        return Err(crate::Error::TooBig("the OFF file".into()));
    }

    let mut mesh = Mesh::default();
    mesh.vertices.reserve(nv.min(1 << 22));
    for _ in 0..nv {
        let line = lines
            .next()
            .ok_or_else(|| bad("the OFF file ends before its vertices do"))?;
        let mut it = line.split_whitespace().map(str::parse::<f32>);
        let mut v = [0f32; 3];
        for c in &mut v {
            *c = it
                .next()
                .and_then(|r| r.ok())
                .ok_or_else(|| bad("an OFF vertex has a coordinate that isn't a number"))?;
        }
        mesh.vertices.push(v);
    }
    let mut idx = Vec::new();
    for _ in 0..nf {
        let line = lines
            .next()
            .ok_or_else(|| bad("the OFF file ends before its faces do"))?;
        let mut it = line.split_whitespace();
        let n: usize = it
            .next()
            .and_then(|t| t.parse().ok())
            .ok_or_else(|| bad("an OFF face has no corner count"))?;
        idx.clear();
        for _ in 0..n {
            idx.push(
                it.next()
                    .and_then(|t| t.parse().ok())
                    .ok_or_else(|| bad("an OFF face has an index that isn't a number"))?,
            );
        }
        mesh.add_polygon(&idx)?;
    }
    Ok(mesh)
}
