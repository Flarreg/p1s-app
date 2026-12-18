//! Turning a camera frame into a small grid of numbers the watcher compares
//! over time. This is the only part that touches pixels, so it is what the
//! PC server can run instead of the iPad.

use serde::{Deserialize, Serialize};

/// Columns and rows of the grid a frame is summed into.
pub const COLS: usize = 16;
pub const ROWS: usize = 9;
pub const CELLS: usize = COLS * ROWS;

/// Below this mean brightness (0–255) the picture is too dark to judge.
pub const DARK: f32 = 28.0;

/// One camera frame, summed into a 16 × 9 grid.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FrameSample {
    /// Mean brightness of each cell, 0–255, row by row from the top left.
    pub brightness: Vec<f32>,
    /// Share of each cell's pixels that sit on a sharp edge, 0–1.
    pub edges: Vec<f32>,
    /// Mean brightness of the whole frame, 0–255.
    pub mean: f32,
    /// Size the frame was analysed at.
    pub width: u32,
    pub height: u32,
}

impl FrameSample {
    /// Whether the grid has the expected number of cells. A sample from the
    /// PC server is checked before it is used.
    pub fn is_valid(&self) -> bool {
        self.brightness.len() == CELLS
            && self.edges.len() == CELLS
            && self.mean.is_finite()
            && self.brightness.iter().chain(&self.edges).all(|v| v.is_finite())
    }
}

/// Shrink a grayscale picture to about `target_width` pixels wide by
/// averaging whole blocks, which also smooths sensor noise.
pub fn downscale(width: usize, height: usize, gray: &[u8], target_width: usize) -> (usize, usize, Vec<u8>) {
    let f = (width / target_width.max(1)).max(1);
    if f == 1 {
        return (width, height, gray[..width * height].to_vec());
    }
    let (w, h) = (width / f, height / f);
    let mut out = Vec::with_capacity(w * h);
    let area = (f * f) as u32;
    for by in 0..h {
        for bx in 0..w {
            let mut sum = 0u32;
            for y in by * f..by * f + f {
                let row = &gray[y * width + bx * f..y * width + bx * f + f];
                sum += row.iter().map(|&v| u32::from(v)).sum::<u32>();
            }
            out.push((sum / area) as u8);
        }
    }
    (w, h, out)
}

/// Sum a grayscale picture into a [`FrameSample`]. `None` if it is too
/// small for the grid or `gray` is shorter than `width × height`.
pub fn sample_gray(width: usize, height: usize, gray: &[u8]) -> Option<FrameSample> {
    if width < COLS * 4 || height < ROWS * 4 || gray.len() < width * height {
        return None;
    }
    let total: u64 = gray[..width * height].iter().map(|&v| u64::from(v)).sum();
    let mean = total as f32 / (width * height) as f32;
    // An edge is judged against the picture's own brightness, so a dimmer
    // light doesn't hide them and a brighter one doesn't invent them.
    let threshold = (mean * 0.7).max(24.0) as i32;

    let mut sum = vec![0u64; CELLS];
    let mut count = vec![0u32; CELLS];
    let mut edge = vec![0u32; CELLS];
    let cell = |x: usize, y: usize| (y * ROWS / height) * COLS + x * COLS / width;
    for y in 0..height {
        for x in 0..width {
            let c = cell(x, y);
            sum[c] += u64::from(gray[y * width + x]);
            count[c] += 1;
            if x == 0 || y == 0 || x + 1 == width || y + 1 == height {
                continue;
            }
            let p =
                |dx: isize, dy: isize| i32::from(gray[(y as isize + dy) as usize * width + (x as isize + dx) as usize]);
            // Sobel, with |gx| + |gy| for the magnitude.
            let gx = p(1, -1) + 2 * p(1, 0) + p(1, 1) - p(-1, -1) - 2 * p(-1, 0) - p(-1, 1);
            let gy = p(-1, 1) + 2 * p(0, 1) + p(1, 1) - p(-1, -1) - 2 * p(0, -1) - p(1, -1);
            if gx.abs() + gy.abs() > threshold * 4 {
                edge[c] += 1;
            }
        }
    }
    Some(FrameSample {
        brightness: (0..CELLS).map(|c| sum[c] as f32 / count[c].max(1) as f32).collect(),
        edges: (0..CELLS).map(|c| edge[c] as f32 / count[c].max(1) as f32).collect(),
        mean,
        width: width as u32,
        height: height as u32,
    })
}

/// Decode a JPEG camera frame and sum it at about `target_width` pixels
/// wide: 320 on the iPad, 640 on the PC server, which sees thinner strands.
#[cfg(feature = "jpeg")]
pub fn sample_jpeg(bytes: &[u8], target_width: usize) -> Result<FrameSample, String> {
    use zune_core::colorspace::ColorSpace;
    use zune_core::options::DecoderOptions;
    let options = DecoderOptions::default()
        .jpeg_set_out_colorspace(ColorSpace::Luma)
        .set_max_width(8192)
        .set_max_height(8192);
    let mut decoder = zune_jpeg::JpegDecoder::new_with_options(bytes, options);
    let gray = decoder.decode().map_err(|e| format!("not a camera picture: {e:?}"))?;
    let (w, h) = decoder.dimensions().ok_or("not a camera picture")?;
    if gray.len() < w * h {
        return Err("the camera picture is cut off".into());
    }
    let (w, h, small) = downscale(w, h, &gray, target_width);
    sample_gray(w, h, &small).ok_or_else(|| "the camera picture is too small".into())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edges_follow_detail_not_brightness() {
        let (w, h) = (320, 180);
        let flat = vec![90u8; w * h];
        let s = sample_gray(w, h, &flat).unwrap();
        assert!(s.edges.iter().all(|&e| e == 0.0));
        assert!((s.mean - 90.0).abs() < 0.01);

        // A checkerboard in the top-left cell only.
        let mut busy = flat.clone();
        for y in 0..20 {
            for x in 0..20 {
                if (x / 2 + y / 2) % 2 == 0 {
                    busy[y * w + x] = 230;
                }
            }
        }
        let s = sample_gray(w, h, &busy).unwrap();
        assert!(s.edges[0] > 0.5, "{}", s.edges[0]);
        assert!(s.edges[5] == 0.0);
        assert!(sample_gray(10, 10, &[0; 100]).is_none());
        assert!(sample_gray(w, h, &[0; 10]).is_none());
    }

    #[test]
    fn downscale_averages_blocks() {
        let (w, h, px) = downscale(4, 2, &[0, 100, 200, 200, 100, 0, 200, 200], 2);
        assert_eq!((w, h), (2, 1));
        assert_eq!(px, vec![50, 200]);
    }
}
