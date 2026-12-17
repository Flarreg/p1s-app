//! PLY (Stanford polygon format), ASCII and binary in either byte order.
//! Reads `x y z` from the vertex element and the index list from the face
//! element; every other element and property is skipped.

use crate::{bad, Error, Mesh, Result, MAX_TRIANGLES};

#[derive(Debug, Clone, Copy, PartialEq)]
enum Ty {
    I8,
    U8,
    I16,
    U16,
    I32,
    U32,
    F32,
    F64,
}

impl Ty {
    fn parse(s: &str) -> Result<Self> {
        Ok(match s {
            "char" | "int8" => Ty::I8,
            "uchar" | "uint8" => Ty::U8,
            "short" | "int16" => Ty::I16,
            "ushort" | "uint16" => Ty::U16,
            "int" | "int32" => Ty::I32,
            "uint" | "uint32" => Ty::U32,
            "float" | "float32" => Ty::F32,
            "double" | "float64" => Ty::F64,
            _ => return Err(bad(format!("the PLY file uses an unknown type \"{s}\""))),
        })
    }

    fn size(self) -> usize {
        match self {
            Ty::I8 | Ty::U8 => 1,
            Ty::I16 | Ty::U16 => 2,
            Ty::I32 | Ty::U32 | Ty::F32 => 4,
            Ty::F64 => 8,
        }
    }
}

#[derive(Debug, Clone)]
enum Prop {
    Scalar { name: String, ty: Ty },
    List { name: String, count: Ty, item: Ty },
}

#[derive(Debug, Clone)]
struct Element {
    name: String,
    count: usize,
    props: Vec<Prop>,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Encoding {
    Ascii,
    LittleEndian,
    BigEndian,
}

/// The body after the header, read value by value.
enum Body<'a> {
    Ascii(std::str::SplitAsciiWhitespace<'a>),
    Binary { data: &'a [u8], pos: usize, little: bool },
}

impl Body<'_> {
    fn read(&mut self, ty: Ty) -> Result<f64> {
        match self {
            Body::Ascii(tokens) => tokens
                .next()
                .and_then(|t| t.parse::<f64>().ok())
                .ok_or_else(|| bad("the PLY file ends early or has a value that isn't a number")),
            Body::Binary { data, pos, little } => {
                let n = ty.size();
                let b = data
                    .get(*pos..*pos + n)
                    .ok_or_else(|| bad("the PLY file ends before its data does"))?;
                *pos += n;
                let mut a = [0u8; 8];
                a[..n].copy_from_slice(b);
                if !*little {
                    a[..n].reverse();
                }
                Ok(match ty {
                    Ty::I8 => a[0] as i8 as f64,
                    Ty::U8 => a[0] as f64,
                    Ty::I16 => i16::from_le_bytes([a[0], a[1]]) as f64,
                    Ty::U16 => u16::from_le_bytes([a[0], a[1]]) as f64,
                    Ty::I32 => i32::from_le_bytes([a[0], a[1], a[2], a[3]]) as f64,
                    Ty::U32 => u32::from_le_bytes([a[0], a[1], a[2], a[3]]) as f64,
                    Ty::F32 => f32::from_le_bytes([a[0], a[1], a[2], a[3]]) as f64,
                    Ty::F64 => f64::from_le_bytes(a),
                })
            }
        }
    }

    /// Bytes left, for a quick check that counts aren't absurd.
    fn remaining(&self) -> Option<usize> {
        match self {
            Body::Ascii(_) => None,
            Body::Binary { data, pos, .. } => Some(data.len().saturating_sub(*pos)),
        }
    }
}

pub fn read(bytes: &[u8]) -> Result<Mesh> {
    let end = find(&bytes[..bytes.len().min(64 * 1024)], b"end_header")
        .ok_or_else(|| bad("the PLY file has no end_header"))?;
    // The body starts after the newline that ends "end_header".
    let mut body_start = end + b"end_header".len();
    while body_start < bytes.len() && bytes[body_start] != b'\n' {
        body_start += 1;
    }
    body_start = (body_start + 1).min(bytes.len());
    let header = std::str::from_utf8(&bytes[..end]).map_err(|_| bad("the PLY header isn't text"))?;

    let mut encoding = None;
    let mut elements: Vec<Element> = Vec::new();
    for line in header.lines() {
        let words: Vec<&str> = line.split_whitespace().collect();
        match words.as_slice() {
            ["format", f, ..] => {
                encoding = Some(match *f {
                    "ascii" => Encoding::Ascii,
                    "binary_little_endian" => Encoding::LittleEndian,
                    "binary_big_endian" => Encoding::BigEndian,
                    _ => return Err(bad(format!("unknown PLY format \"{f}\""))),
                })
            }
            ["element", name, count] => elements.push(Element {
                name: name.to_string(),
                count: count.parse().map_err(|_| bad("a PLY element count isn't a number"))?,
                props: Vec::new(),
            }),
            ["property", "list", count, item, name] => elements
                .last_mut()
                .ok_or_else(|| bad("a PLY property comes before any element"))?
                .props
                .push(Prop::List {
                    name: name.to_string(),
                    count: Ty::parse(count)?,
                    item: Ty::parse(item)?,
                }),
            ["property", ty, name] => elements
                .last_mut()
                .ok_or_else(|| bad("a PLY property comes before any element"))?
                .props
                .push(Prop::Scalar {
                    name: name.to_string(),
                    ty: Ty::parse(ty)?,
                }),
            _ => {}
        }
    }
    let encoding = encoding.ok_or_else(|| bad("the PLY header has no format line"))?;

    let data = &bytes[body_start..];
    let mut body = match encoding {
        Encoding::Ascii => Body::Ascii(
            std::str::from_utf8(data)
                .map_err(|_| bad("the PLY data isn't text"))?
                .split_ascii_whitespace(),
        ),
        Encoding::LittleEndian => Body::Binary {
            data,
            pos: 0,
            little: true,
        },
        Encoding::BigEndian => Body::Binary {
            data,
            pos: 0,
            little: false,
        },
    };

    let mut mesh = Mesh::default();
    let mut idx: Vec<u32> = Vec::new();
    for el in &elements {
        // Every row is at least one byte, so a binary count can't exceed
        // what's left; this stops a forged header from reserving gigabytes.
        if body.remaining().is_some_and(|r| el.count > r) || el.count > MAX_TRIANGLES * 3 {
            return Err(Error::TooBig("the PLY file".into()));
        }
        let is_vertex = el.name == "vertex";
        let is_face = el.name == "face";
        let pos_of = |want: &str| {
            el.props
                .iter()
                .position(|p| matches!(p, Prop::Scalar { name, .. } if name == want))
        };
        let xyz = if is_vertex {
            match (pos_of("x"), pos_of("y"), pos_of("z")) {
                (Some(x), Some(y), Some(z)) => Some([x, y, z]),
                _ => return Err(bad("the PLY vertices have no x, y and z")),
            }
        } else {
            None
        };
        if is_vertex {
            mesh.vertices.reserve(el.count.min(1 << 22));
        }
        for _ in 0..el.count {
            let mut v = [0f32; 3];
            for (i, prop) in el.props.iter().enumerate() {
                match prop {
                    Prop::Scalar { ty, .. } => {
                        let value = body.read(*ty)?;
                        if let Some(xyz) = xyz {
                            if let Some(axis) = xyz.iter().position(|&p| p == i) {
                                v[axis] = value as f32;
                            }
                        }
                    }
                    Prop::List { name, count, item } => {
                        let n = body.read(*count)?;
                        if !(0.0..=1_000_000.0).contains(&n) {
                            return Err(bad("a PLY face has an impossible corner count"));
                        }
                        let n = n as usize;
                        let wanted = is_face && (name == "vertex_indices" || name == "vertex_index");
                        idx.clear();
                        for _ in 0..n {
                            let value = body.read(*item)?;
                            if wanted {
                                if value < 0.0 {
                                    return Err(bad("a PLY face has a negative index"));
                                }
                                idx.push(value as u32);
                            }
                        }
                        if wanted {
                            mesh.add_polygon(&idx)?;
                        }
                    }
                }
            }
            if is_vertex {
                mesh.vertices.push(v);
            }
        }
    }
    Ok(mesh)
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}
