//! Number reading for the text formats (OBJ, ASCII STL, 3MF), which spend
//! most of their time turning text into floats.
//!
//! `f32` reads the common shapes ("-12.345", "1.234567e+01") straight from
//! the digits and leaves everything else (inf, nan, long or odd numbers) to
//! the standard parser, so the result is always what `str::parse` gives.

/// Powers of ten that are exact in `f64`.
const POW10: [f64; 23] = [
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20,
    1e21, 1e22,
];

/// A decimal number as `f32`, the same as `s.parse::<f32>().ok()`.
pub(crate) fn f32(s: &str) -> Option<f32> {
    fast(s.as_bytes()).or_else(|| s.parse().ok())
}

/// `f32` for raw bytes, the same result: the quick path first, then the
/// standard parser on the text.
pub(crate) fn f32_bytes(b: &[u8]) -> Option<f32> {
    let b = b.trim_ascii();
    fast(b).or_else(|| std::str::from_utf8(b).ok()?.parse().ok())
}

/// A plain unsigned decimal as `u32`, the same as `str::parse::<u32>`
/// for what it accepts (an optional `+`, then digits).
pub(crate) fn u32_bytes(b: &[u8]) -> Option<u32> {
    let b = b.trim_ascii();
    let digits = b.strip_prefix(b"+").unwrap_or(b);
    if digits.is_empty() {
        return None;
    }
    let mut v: u32 = 0;
    for &c in digits {
        if !c.is_ascii_digit() {
            return None;
        }
        v = v.checked_mul(10)?.checked_add((c - b'0') as u32)?;
    }
    Some(v)
}

/// The quick path: `[+-]digits[.digits][(e|E)[+-]digits]` with at most 15
/// digits. `None` sends the text to the standard parser.
#[inline]
fn fast(b: &[u8]) -> Option<f32> {
    let mut i = 0;
    let neg = match b.first()? {
        b'-' => {
            i = 1;
            true
        }
        b'+' => {
            i = 1;
            false
        }
        _ => false,
    };
    let mut mantissa = 0u64;
    let mut digits = 0u32;
    let mut places = 0i32;
    let mut seen_dot = false;
    while i < b.len() {
        match b[i] {
            c @ b'0'..=b'9' => {
                mantissa = mantissa * 10 + (c - b'0') as u64;
                digits += 1;
                if seen_dot {
                    places += 1;
                }
                if digits > 15 {
                    return None;
                }
            }
            b'.' if !seen_dot => seen_dot = true,
            b'e' | b'E' => break,
            _ => return None,
        }
        i += 1;
    }
    if digits == 0 {
        return None;
    }
    let mut exp = 0i32;
    if i < b.len() {
        // An exponent: e, an optional sign, one to three digits.
        i += 1;
        let eneg = match b.get(i) {
            Some(b'-') => {
                i += 1;
                true
            }
            Some(b'+') => {
                i += 1;
                false
            }
            _ => false,
        };
        let start = i;
        while i < b.len() && b[i].is_ascii_digit() && i - start < 3 {
            exp = exp * 10 + (b[i] - b'0') as i32;
            i += 1;
        }
        if i == start || i != b.len() {
            return None;
        }
        if eneg {
            exp = -exp;
        }
    }
    let p = exp - places;
    // The digits are an exact integer under 2^53. Over a power of ten of at
    // most 8, the value is either exactly halfway between two f32s (and the
    // f64 holds it exactly) or further from halfway than one f64 rounding
    // step, so rounding to f64 and then to f32 matches one exact rounding.
    // Times a power of ten, it must stay an exact integer in f64.
    let v = if (-8..=0).contains(&p) {
        mantissa as f64 / POW10[(-p) as usize]
    } else if (1..=22).contains(&p) {
        let m = mantissa as f64 * POW10[p as usize];
        if m >= 9_007_199_254_740_992.0 {
            return None;
        }
        m
    } else {
        return None;
    };
    Some((if neg { -v } else { v }) as f32)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_the_standard_parser() {
        let mut seed = 0x2545_F491_4F6C_DD1Du64;
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        let alphabet = b"0123456789.-+eE";
        for _ in 0..500_000 {
            let len = 1 + (next() % 16) as usize;
            let text: String = (0..len)
                .map(|_| {
                    let r = next();
                    let c = if r % 6 == 0 {
                        alphabet[10 + (r / 6 % 5) as usize]
                    } else {
                        alphabet[(r / 6 % 10) as usize]
                    };
                    c as char
                })
                .collect();
            assert_eq!(
                f32(&text).map(f32::to_bits),
                text.parse::<f32>().ok().map(f32::to_bits),
                "{text}"
            );
        }
        for t in [
            "16777217",
            "1.234567e+01",
            "-4.000000E-03",
            "3.4028235e38",
            "1e-45",
            "inf",
            "NaN",
            "0.1",
            "-0",
            ".5",
            "5.",
            "1e",
            "e5",
            "99999999.5",
            "123456789012345e5",
        ] {
            assert_eq!(f32(t).map(f32::to_bits), t.parse::<f32>().ok().map(f32::to_bits), "{t}");
        }
    }
}
