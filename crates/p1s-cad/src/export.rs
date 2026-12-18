//! Mesh export for parts made in the CAD tab: 3MF (the slicers' own format)
//! and binary STL.

use std::io::{Cursor, Write};

/// One body's triangles, in millimetres.
#[derive(Debug, Clone, Default)]
pub struct Body {
    pub name: String,
    /// x, y, z per corner.
    pub positions: Vec<f32>,
    /// Three corner numbers per triangle.
    pub indices: Vec<u32>,
}

impl Body {
    fn triangles(&self) -> impl Iterator<Item = [[f32; 3]; 3]> + '_ {
        let p = &self.positions;
        let corner = move |i: u32| {
            let i = i as usize * 3;
            [p[i], p[i + 1], p[i + 2]]
        };
        self.indices
            .as_chunks::<3>()
            .0
            .iter()
            .filter(|t| t.iter().all(|&i| (i as usize) * 3 + 2 < p.len()))
            .map(move |t| [corner(t[0]), corner(t[1]), corner(t[2])])
    }

    fn check(&self) -> Result<(), String> {
        if !self.positions.len().is_multiple_of(3) || !self.indices.len().is_multiple_of(3) {
            return Err(format!("{} has a broken mesh", self.name));
        }
        let n = (self.positions.len() / 3) as u32;
        if self.indices.iter().any(|&i| i >= n) {
            return Err(format!("{} refers to a missing corner", self.name));
        }
        if self.indices.is_empty() {
            return Err(format!("{} has no triangles", self.name));
        }
        Ok(())
    }
}

fn escape(s: &str) -> String {
    s.chars()
        .map(|c| match c {
            '&' => "&amp;".to_string(),
            '<' => "&lt;".to_string(),
            '>' => "&gt;".to_string(),
            '"' => "&quot;".to_string(),
            c if (c as u32) < 0x20 => " ".to_string(),
            c => c.to_string(),
        })
        .collect()
}

/// A 3MF package with one object per body, all on the build plate.
pub fn write_3mf(bodies: &[Body]) -> Result<Vec<u8>, String> {
    if bodies.is_empty() {
        return Err("There is nothing to export".into());
    }
    for b in bodies {
        b.check()?;
    }
    let mut model = String::with_capacity(
        bodies
            .iter()
            .map(|b| b.positions.len() * 12 + b.indices.len() * 10)
            .sum::<usize>()
            + 512,
    );
    model.push_str(concat!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
        "<model unit=\"millimeter\" xml:lang=\"en-US\" ",
        "xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\">\n",
        " <metadata name=\"Application\">P1S CAD</metadata>\n <resources>\n"
    ));
    use std::fmt::Write as _;
    for (n, b) in bodies.iter().enumerate() {
        let _ = writeln!(
            model,
            "  <object id=\"{}\" name=\"{}\" type=\"model\">\n   <mesh>\n    <vertices>",
            n + 1,
            escape(&b.name)
        );
        for v in b.positions.as_chunks::<3>().0 {
            let _ = writeln!(model, "     <vertex x=\"{}\" y=\"{}\" z=\"{}\"/>", v[0], v[1], v[2]);
        }
        model.push_str("    </vertices>\n    <triangles>\n");
        for t in b.indices.as_chunks::<3>().0 {
            let _ = writeln!(
                model,
                "     <triangle v1=\"{}\" v2=\"{}\" v3=\"{}\"/>",
                t[0], t[1], t[2]
            );
        }
        model.push_str("    </triangles>\n   </mesh>\n  </object>\n");
    }
    model.push_str(" </resources>\n <build>\n");
    for n in 0..bodies.len() {
        let _ = writeln!(model, "  <item objectid=\"{}\"/>", n + 1);
    }
    model.push_str(" </build>\n</model>\n");

    let mut zip = zip::ZipWriter::new(Cursor::new(Vec::new()));
    let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
    let parts: [(&str, &str); 3] = [
        (
            "[Content_Types].xml",
            concat!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
                "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">",
                "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>",
                "<Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/>",
                "</Types>\n"
            ),
        ),
        (
            "_rels/.rels",
            concat!(
                "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
                "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">",
                "<Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" ",
                "Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/>",
                "</Relationships>\n"
            ),
        ),
        ("3D/3dmodel.model", &model),
    ];
    for (name, text) in parts {
        zip.start_file(name, opts).map_err(|e| e.to_string())?;
        zip.write_all(text.as_bytes()).map_err(|e| e.to_string())?;
    }
    Ok(zip.finish().map_err(|e| e.to_string())?.into_inner())
}

/// Binary STL of every body together.
pub fn write_stl(bodies: &[Body]) -> Result<Vec<u8>, String> {
    for b in bodies {
        b.check()?;
    }
    let count: usize = bodies.iter().map(|b| b.indices.len() / 3).sum();
    if count == 0 {
        return Err("There is nothing to export".into());
    }
    let mut out = Vec::with_capacity(84 + count * 50);
    let mut header = [0u8; 80];
    header[..11].copy_from_slice(b"P1S CAD STL");
    out.extend_from_slice(&header);
    out.extend_from_slice(&(count as u32).to_le_bytes());
    for b in bodies {
        for [a, p, c] in b.triangles() {
            let u = [p[0] - a[0], p[1] - a[1], p[2] - a[2]];
            let v = [c[0] - a[0], c[1] - a[1], c[2] - a[2]];
            let mut n = [
                u[1] * v[2] - u[2] * v[1],
                u[2] * v[0] - u[0] * v[2],
                u[0] * v[1] - u[1] * v[0],
            ];
            let len = (n[0] * n[0] + n[1] * n[1] + n[2] * n[2]).sqrt();
            if len > 0.0 {
                n = [n[0] / len, n[1] / len, n[2] / len];
            }
            for f in n.iter().chain(a.iter()).chain(p.iter()).chain(c.iter()) {
                out.extend_from_slice(&f.to_le_bytes());
            }
            out.extend_from_slice(&[0, 0]);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Read;

    fn tetra() -> Body {
        Body {
            name: "Part <1>".into(),
            positions: vec![0., 0., 0., 10., 0., 0., 0., 10., 0., 0., 0., 10.],
            indices: vec![0, 2, 1, 0, 1, 3, 1, 2, 3, 0, 3, 2],
        }
    }

    #[test]
    fn three_mf_round_trip() {
        let bytes = write_3mf(&[tetra(), tetra()]).unwrap();
        let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).unwrap();
        let mut model = String::new();
        zip.by_name("3D/3dmodel.model")
            .unwrap()
            .read_to_string(&mut model)
            .unwrap();
        assert_eq!(model.matches("<triangle ").count(), 8);
        assert_eq!(model.matches("<item ").count(), 2);
        assert!(model.contains("Part &lt;1&gt;"));
        assert!(zip.by_name("[Content_Types].xml").is_ok());
    }

    #[test]
    fn stl_size_and_errors() {
        let stl = write_stl(&[tetra()]).unwrap();
        assert_eq!(stl.len(), 84 + 4 * 50);
        let mut bad = tetra();
        bad.indices.push(9);
        assert!(write_3mf(&[bad.clone()]).is_err());
        bad.indices.extend([9, 9]);
        assert!(write_stl(&[bad]).is_err());
        assert!(write_3mf(&[]).is_err());
    }
}
