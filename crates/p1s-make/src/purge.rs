//! Planning colour changes to waste less filament.
//!
//! Every change from one filament to another pushes some of the old colour
//! out through the nozzle (the purge). How much depends on the pair: going
//! from a dark colour to a light one needs far more than light to dark,
//! because any trace of the dark colour shows. Slicers default to large,
//! even amounts. This works out an amount per pair from the colours, picks
//! the order of changes inside a layer that wastes least, and reports what
//! that saves against the slicer's default.
//!
//! The volumes are this app's own estimate from colour lightness and
//! saturation, not a copy of any slicer's table. Too little purge leaves a
//! tint of the old colour in the new one, so the aggressiveness setting
//! scales everything and the app warns about it.

/// An RGB colour from `RRGGBB` or `#RRGGBB(AA)`.
fn rgb(hex: &str) -> Option<(f64, f64, f64)> {
    let h = hex.trim().trim_start_matches('#');
    if h.len() < 6 || !h.is_char_boundary(6) {
        return None;
    }
    let c = |i: usize| u8::from_str_radix(&h[i..i + 2], 16).ok().map(|v| f64::from(v) / 255.0);
    Some((c(0)?, c(2)?, c(4)?))
}

/// Perceived lightness 0..1 and saturation 0..1.
fn light_and_sat(c: (f64, f64, f64)) -> (f64, f64) {
    let l = 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2;
    let max = c.0.max(c.1).max(c.2);
    let min = c.0.min(c.1).min(c.2);
    let sat = if max <= 0.0 { 0.0 } else { (max - min) / max };
    (l, sat)
}

/// Purge for one change, in mm³, before aggressiveness. Same colour: none.
pub fn flush_volume(from: &str, to: &str) -> f64 {
    let (Some(a), Some(b)) = (rgb(from), rgb(to)) else {
        return 300.0; // unknown colour: stay on the safe side
    };
    if (a.0 - b.0).abs() < 0.01 && (a.1 - b.1).abs() < 0.01 && (a.2 - b.2).abs() < 0.01 {
        return 0.0;
    }
    let (la, sa) = light_and_sat(a);
    let (lb, sb) = light_and_sat(b);
    // The hotend holds about this much: always pushed through.
    let base = 90.0;
    // Lighter target: hard to hide the old colour.
    let lighter = (lb - la).max(0.0) * 520.0;
    // Darker target: easy, a little extra.
    let darker = (la - lb).max(0.0) * 60.0;
    // A strong colour into anything bleeds more.
    let strong = (sa - sb).max(0.0) * 140.0 + sa * 40.0;
    (base + lighter + darker + strong).clamp(70.0, 800.0)
}

/// The order of colours (indices into `colors`) that wastes least when each
/// is used once per layer, starting from `start` (the one loaded), or any.
/// Exact for up to 9 colours, nearest-neighbour then improved above that.
pub fn best_order(colors: &[String], start: Option<usize>, factor: f64) -> Vec<usize> {
    let n = colors.len();
    if n <= 1 {
        return (0..n).collect();
    }
    let cost = |a: usize, b: usize| flush_volume(&colors[a], &colors[b]) * factor;
    if n <= 9 {
        let mut best: (f64, Vec<usize>) = (f64::MAX, Vec::new());
        let mut perm: Vec<usize> = (0..n).collect();
        permute(&mut perm, 0, &mut |p| {
            if let Some(s) = start {
                if p[0] != s {
                    return;
                }
            }
            let c: f64 = p.windows(2).map(|w| cost(w[0], w[1])).sum();
            if c < best.0 {
                best = (c, p.to_vec());
            }
        });
        return best.1;
    }
    let mut order = vec![start.unwrap_or(0).min(n - 1)];
    let mut left: Vec<usize> = (0..n).filter(|i| *i != order[0]).collect();
    while !left.is_empty() {
        let last = *order.last().unwrap_or(&0);
        let (k, _) = left
            .iter()
            .enumerate()
            .min_by(|a, b| {
                cost(last, *a.1)
                    .partial_cmp(&cost(last, *b.1))
                    .unwrap_or(std::cmp::Ordering::Equal)
            })
            .unwrap_or((0, &0));
        order.push(left.remove(k));
    }
    // 2-opt, keeping the first fixed.
    let total = |o: &[usize]| -> f64 { o.windows(2).map(|w| cost(w[0], w[1])).sum() };
    let mut improved = true;
    while improved {
        improved = false;
        for i in 1..n - 1 {
            for j in i + 1..n {
                let mut o = order.clone();
                o[i..=j].reverse();
                if total(&o) + 1e-9 < total(&order) {
                    order = o;
                    improved = true;
                }
            }
        }
    }
    order
}

fn permute(p: &mut Vec<usize>, k: usize, f: &mut dyn FnMut(&[usize])) {
    if k == p.len() {
        f(p);
        return;
    }
    for i in k..p.len() {
        p.swap(k, i);
        permute(p, k + 1, f);
        p.swap(k, i);
    }
}

/// What the plan comes to.
#[derive(Debug, Clone, PartialEq)]
pub struct PurgePlan {
    /// Row `from`, column `to`, mm³, with aggressiveness applied.
    pub matrix: Vec<Vec<f64>>,
    pub order: Vec<usize>,
    /// Purge per layer that uses every colour, mm³: the slicer's flat
    /// default in its own order, and this plan.
    pub per_layer_default: f64,
    pub per_layer_planned: f64,
    /// Over `layers` layers, in grams (PLA's 1.24 g/cm³).
    pub grams_saved: f64,
    /// Volumes were cut below 80% of this app's own estimate: some tint
    /// of the old colour may show.
    pub bleed_risk: bool,
}

/// Plan the purges for `colors` used on `layers` layers. `aggressiveness`
/// 0 is cautious (120% of the estimate), 1 is lean (60%). `default_mm3` is
/// the slicer's flat purge per change.
pub fn plan(colors: &[String], layers: u32, aggressiveness: f64, default_mm3: f64) -> PurgePlan {
    let a = if aggressiveness.is_finite() {
        aggressiveness.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let factor = 1.2 - 0.6 * a;
    let n = colors.len();
    let matrix: Vec<Vec<f64>> = (0..n)
        .map(|i| {
            (0..n)
                .map(|j| {
                    if i == j {
                        0.0
                    } else {
                        flush_volume(&colors[i], &colors[j]) * factor
                    }
                })
                .collect()
        })
        .collect();
    let order = best_order(colors, None, factor);
    let changes = n.saturating_sub(1) as f64;
    let per_layer_default = changes * default_mm3.max(0.0);
    let per_layer_planned: f64 = order.windows(2).map(|w| matrix[w[0]][w[1]]).sum();
    let saved_mm3 = (per_layer_default - per_layer_planned).max(0.0) * f64::from(layers);
    PurgePlan {
        matrix,
        order,
        per_layer_default,
        per_layer_planned,
        grams_saved: saved_mm3 / 1000.0 * 1.24,
        bleed_risk: factor < 0.8,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn c(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn dark_to_light_costs_more() {
        let to_white = flush_volume("000000", "FFFFFF");
        let to_black = flush_volume("FFFFFF", "000000");
        assert!(to_white > 2.0 * to_black, "{to_white} {to_black}");
        assert_eq!(flush_volume("#FF0000", "FF0000FF"), 0.0);
        assert_eq!(flush_volume("junk", "FFFFFF"), 300.0);
        assert_eq!(flush_volume("é", "FFFFFF"), 300.0);
        for (a, b) in [("000000", "FFFFFF"), ("FF0000", "00FF00"), ("123456", "654321")] {
            let v = flush_volume(a, b);
            assert!((70.0..=800.0).contains(&v));
        }
    }

    #[test]
    fn order_goes_light_to_dark() {
        let colors = c(&["000000", "FFFFFF", "808080"]);
        let order = best_order(&colors, None, 1.0);
        assert_eq!(order, vec![1, 2, 0], "white, grey, black");
        let fixed = best_order(&colors, Some(0), 1.0);
        assert_eq!(fixed[0], 0);
    }

    #[test]
    fn many_colours_use_the_heuristic() {
        let colors: Vec<String> = (0..14)
            .map(|i| format!("{:02X}{:02X}{:02X}", i * 18, 255 - i * 18, (i * 37) % 256))
            .collect();
        let order = best_order(&colors, Some(3), 1.0);
        assert_eq!(order.len(), 14);
        assert_eq!(order[0], 3);
        let mut sorted = order.clone();
        sorted.sort_unstable();
        assert_eq!(sorted, (0..14).collect::<Vec<_>>());
    }

    #[test]
    fn plan_reports_savings_and_risk() {
        let colors = c(&["FFFFFF", "000000", "FF0000"]);
        let p = plan(&colors, 100, 0.5, 280.0);
        assert!(p.per_layer_planned < p.per_layer_default);
        assert!(p.grams_saved > 0.0);
        assert!(!p.bleed_risk);
        assert!(plan(&colors, 100, 1.0, 280.0).bleed_risk);
        let one = plan(&c(&["FFFFFF"]), 100, 0.5, 280.0);
        assert_eq!(one.per_layer_default, 0.0);
        assert_eq!(one.grams_saved, 0.0);
        let _ = plan(&[], 10, f64::NAN, -5.0);
    }
}
