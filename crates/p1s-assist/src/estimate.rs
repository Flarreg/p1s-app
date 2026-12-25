//! Time left, corrected by how long this printer's past prints really took
//! compared with what it first said.
//!
//! The correction is careful on purpose: it waits for enough prints, ignores
//! odd ones (a long pause, a start that was cut short), and is capped, so
//! one strange print can never make the figure nonsense.

/// One finished print: what the printer first said, and what it took, both
/// in minutes, measured from the moment it started printing (after heating
/// and levelling).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Sample {
    pub estimated_minutes: f64,
    pub actual_minutes: f64,
}

/// Prints needed before any correction is used.
pub const MIN_SAMPLES: usize = 5;
/// Only the most recent prints count; a nozzle or profile change ages out.
pub const MAX_SAMPLES: usize = 20;
/// Prints whose ratio falls outside this are ignored as odd.
pub const RATIO_RANGE: (f64, f64) = (0.5, 2.0);
/// The correction is never more than this either way.
pub const FACTOR_CAP: (f64, f64) = (0.8, 1.25);
/// Corrections closer to 1 than this aren't worth showing.
pub const MIN_CHANGE: f64 = 0.03;
/// Prints shorter than this say little about the estimate.
pub const MIN_ESTIMATE_MINUTES: f64 = 10.0;

/// The factor to multiply the printer's time left by, or `None` when there
/// aren't enough usable prints or the correction would be too small to
/// matter. `samples` is newest first.
pub fn learned_factor(samples: &[Sample]) -> Option<f64> {
    let mut ratios: Vec<f64> = samples
        .iter()
        .filter(|s| s.estimated_minutes.is_finite() && s.actual_minutes.is_finite())
        .filter(|s| s.estimated_minutes >= MIN_ESTIMATE_MINUTES && s.actual_minutes > 0.0)
        .map(|s| s.actual_minutes / s.estimated_minutes)
        .filter(|r| (RATIO_RANGE.0..=RATIO_RANGE.1).contains(r))
        .take(MAX_SAMPLES)
        .collect();
    if ratios.len() < MIN_SAMPLES {
        return None;
    }
    ratios.sort_by(|a, b| a.total_cmp(b));
    let n = ratios.len();
    let median = if n % 2 == 1 {
        ratios[n / 2]
    } else {
        (ratios[n / 2 - 1] + ratios[n / 2]) / 2.0
    };
    let factor = median.clamp(FACTOR_CAP.0, FACTOR_CAP.1);
    ((factor - 1.0).abs() >= MIN_CHANGE).then_some(factor)
}

/// The printer's time left times the factor, rounded to whole minutes.
pub fn corrected_minutes(remaining: u32, factor: f64) -> u32 {
    if !factor.is_finite() {
        return remaining;
    }
    let f = factor.clamp(FACTOR_CAP.0, FACTOR_CAP.1);
    (f64::from(remaining) * f).round().clamp(0.0, f64::from(u32::MAX)) as u32
}

#[cfg(test)]
mod tests {
    use super::*;

    fn s(est: f64, act: f64) -> Sample {
        Sample {
            estimated_minutes: est,
            actual_minutes: act,
        }
    }

    #[test]
    fn too_few_prints_give_nothing() {
        let four = vec![s(60.0, 70.0); 4];
        assert_eq!(learned_factor(&four), None);
        assert_eq!(learned_factor(&[]), None);
    }

    #[test]
    fn five_consistent_prints_give_their_ratio() {
        let five = vec![s(100.0, 110.0); 5];
        let f = learned_factor(&five).unwrap();
        assert!((f - 1.1).abs() < 1e-9);
    }

    #[test]
    fn one_odd_print_cannot_move_it() {
        // Four prints that ran 10% long and one paused overnight.
        let mut v = vec![s(100.0, 110.0); 4];
        v.push(s(100.0, 900.0));
        assert_eq!(learned_factor(&v), None, "the odd one is dropped, leaving four");
        v.push(s(100.0, 110.0));
        assert!((learned_factor(&v).unwrap() - 1.1).abs() < 1e-9);
        // A median also shrugs off an odd one that's inside the range.
        let mut w = vec![s(100.0, 110.0); 6];
        w.push(s(100.0, 195.0));
        assert!((learned_factor(&w).unwrap() - 1.1).abs() < 1e-9);
    }

    #[test]
    fn it_is_capped() {
        assert_eq!(learned_factor(&vec![s(100.0, 180.0); 8]), Some(1.25));
        assert_eq!(learned_factor(&vec![s(100.0, 55.0); 8]), Some(0.8));
    }

    #[test]
    fn a_tiny_correction_is_not_shown() {
        assert_eq!(learned_factor(&vec![s(100.0, 101.0); 8]), None);
    }

    #[test]
    fn short_and_broken_prints_are_ignored() {
        let mut v = vec![s(5.0, 9.0); 10];
        v.push(s(f64::NAN, 100.0));
        v.push(s(100.0, f64::INFINITY));
        v.push(s(100.0, 0.0));
        v.push(s(-100.0, 50.0));
        assert_eq!(learned_factor(&v), None);
    }

    #[test]
    fn only_recent_prints_count() {
        // 20 recent prints at 1.1, then many old ones at 1.2.
        let mut v = vec![s(100.0, 110.0); MAX_SAMPLES];
        v.extend(vec![s(100.0, 120.0); 50]);
        assert!((learned_factor(&v).unwrap() - 1.1).abs() < 1e-9);
    }

    #[test]
    fn corrected_minutes_rounds_and_stays_sane() {
        assert_eq!(corrected_minutes(100, 1.1), 110);
        assert_eq!(corrected_minutes(0, 1.2), 0);
        assert_eq!(corrected_minutes(100, f64::NAN), 100);
        assert_eq!(corrected_minutes(100, 9.0), 125);
        assert_eq!(corrected_minutes(u32::MAX, 1.25), u32::MAX);
    }
}
