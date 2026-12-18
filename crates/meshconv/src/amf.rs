//! AMF (Additive Manufacturing File Format, ISO/ASTM 52915): XML, often
//! stored inside a ZIP. Every object's mesh is read; constellations
//! (instance placements) are ignored, so objects stay where they were drawn.

use std::io::{Cursor, Read};

use quick_xml::events::Event;
use quick_xml::Reader;

use crate::{bad, Error, Mesh, Result, MAX_TRIANGLES};

/// Biggest uncompressed AMF we read out of a ZIP.
const MAX_XML: u64 = 512 * 1024 * 1024;

/// The mesh in millimetres, and the unit the file declared.
pub fn read(bytes: &[u8]) -> Result<(Mesh, String)> {
    let xml = if bytes.starts_with(b"PK\x03\x04") {
        unzip_first(bytes)?
    } else {
        bytes.to_vec()
    };
    parse(&xml)
}

fn unzip_first(bytes: &[u8]) -> Result<Vec<u8>> {
    let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|e| bad(format!("damaged AMF archive: {e}")))?;
    for i in 0..zip.len() {
        let mut f = zip.by_index(i).map_err(|e| bad(format!("damaged AMF archive: {e}")))?;
        if f.is_dir() {
            continue;
        }
        let mut buf = Vec::new();
        (&mut f)
            .take(MAX_XML + 1)
            .read_to_end(&mut buf)
            .map_err(|e| bad(format!("damaged AMF archive: {e}")))?;
        if buf.len() as u64 > MAX_XML {
            return Err(Error::TooBig("the AMF file".into()));
        }
        return Ok(buf);
    }
    Err(bad("the AMF archive is empty"))
}

/// The unit's plural for a note, or `None` for millimetres.
pub fn unit_plural(unit: &str) -> Option<&'static str> {
    Some(match unit {
        "inch" => "inches",
        "feet" | "foot" => "feet",
        "meter" | "metre" => "metres",
        "micron" | "micrometer" => "microns",
        _ => return None,
    })
}

fn unit_scale(unit: &str) -> Result<f32> {
    Ok(match unit {
        "millimeter" | "millimetre" | "" => 1.0,
        "inch" => 25.4,
        "feet" | "foot" => 304.8,
        "meter" | "metre" => 1000.0,
        "micron" | "micrometer" => 0.001,
        other => return Err(bad(format!("the AMF file uses an unknown unit \"{other}\""))),
    })
}

fn parse(xml: &[u8]) -> Result<(Mesh, String)> {
    let mut reader = Reader::from_reader(xml);
    let mut buf = Vec::new();
    let mut unit = "millimeter".to_string();
    let mut total = Mesh::default();
    // The object being read: its vertices are numbered from 0.
    let mut object = Mesh::default();
    let mut vertex = [0f32; 3];
    let mut tri = [0u32; 3];
    // Which of v1, v2 and v3 the current triangle has given, one bit each.
    let mut corners = 0u8;
    // Which element the next text belongs to.
    let mut field: Option<u8> = None;
    let mut in_coordinates = false;
    let mut in_triangle = false;

    loop {
        let event = reader
            .read_event_into(&mut buf)
            .map_err(|e| bad(format!("the AMF XML is damaged: {e}")))?;
        match event {
            Event::Start(e) => match e.local_name().as_ref() {
                "amf" => {
                    if let Some(a) = e.attributes().flatten().find(|a| a.key.local_name().as_ref() == "unit") {
                        unit = a.value.trim().to_ascii_lowercase();
                    }
                }
                "object" => object = Mesh::default(),
                "coordinates" => in_coordinates = true,
                "triangle" => {
                    in_triangle = true;
                    corners = 0;
                }
                "x" if in_coordinates => field = Some(0),
                "y" if in_coordinates => field = Some(1),
                "z" if in_coordinates => field = Some(2),
                "v1" if in_triangle => field = Some(10),
                "v2" if in_triangle => field = Some(11),
                "v3" if in_triangle => field = Some(12),
                _ => field = None,
            },
            Event::Text(t) => {
                if let Some(f) = field {
                    let s = t.trim();
                    if f < 3 {
                        vertex[f as usize] = s.parse().map_err(|_| bad("an AMF coordinate isn't a number"))?;
                    } else {
                        tri[(f - 10) as usize] = s.parse().map_err(|_| bad("an AMF triangle index isn't a number"))?;
                        corners |= 1 << (f - 10);
                    }
                }
            }
            Event::End(e) => {
                field = None;
                match e.local_name().as_ref() {
                    "coordinates" => {
                        in_coordinates = false;
                        object.vertices.push(vertex);
                        vertex = [0.0; 3];
                    }
                    "triangle" => {
                        in_triangle = false;
                        // Without this a triangle missing a corner would reuse
                        // the previous triangle's.
                        if corners != 0b111 {
                            return Err(bad("an AMF triangle is missing a corner"));
                        }
                        if object.triangles.len() >= MAX_TRIANGLES {
                            return Err(Error::TooBig("the AMF file".into()));
                        }
                        object.add_polygon(&tri)?;
                    }
                    "object" => total.extend(std::mem::take(&mut object))?,
                    _ => {}
                }
            }
            Event::Eof => break,
            _ => {}
        }
        buf.clear();
    }
    total.scale(unit_scale(&unit)?);
    Ok((total, unit))
}
