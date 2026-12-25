//! Swift wrappers for [`p1s_assist`]: the plate cooled alert.

use std::sync::{Arc, Mutex};
use std::time::Instant;

use p1s_assist::plate::{Phase, PlateWatch, Report};

use crate::{JobState, StatusSnapshot};

fn phase(state: JobState) -> Phase {
    match state {
        JobState::Preparing | JobState::Printing | JobState::Paused => Phase::Running,
        JobState::Finished => Phase::Finished,
        JobState::Idle | JobState::Failed | JobState::Unknown => Phase::Other,
    }
}

/// Says once when the bed has cooled after a print finished.
#[derive(uniffi::Object)]
pub struct PlateCoolWatch {
    inner: Mutex<PlateWatch>,
    clock: Instant,
}

#[uniffi::export]
impl PlateCoolWatch {
    /// `threshold_c` is clamped to 20 to 60 °C.
    #[uniffi::constructor]
    pub fn new(threshold_c: f32) -> Arc<Self> {
        Arc::new(Self {
            inner: Mutex::new(PlateWatch::new(threshold_c)),
            clock: Instant::now(),
        })
    }

    /// True exactly once per finished print, when the bed is cool.
    pub fn update(&self, status: StatusSnapshot) -> bool {
        let now = self.clock.elapsed().as_secs_f64();
        let report = Report {
            phase: phase(status.state),
            bed_temp: status.bed_temp,
            bed_target: status.bed_target,
        };
        self.inner.lock().map(|mut w| w.update(report, now)).unwrap_or(false)
    }

    /// True while waiting for the bed to cool after a finished print.
    pub fn is_waiting(&self) -> bool {
        self.inner.lock().map(|w| w.is_waiting_for_cool()).unwrap_or(false)
    }
}

/// One finished print for the learned time estimate, in minutes.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct TimeSample {
    pub estimated_minutes: f64,
    pub actual_minutes: f64,
}

/// The factor for time left learned from past prints (newest first), or
/// none until there are enough usable prints.
#[uniffi::export]
pub fn learned_time_factor(samples: Vec<TimeSample>) -> Option<f64> {
    let samples: Vec<_> = samples
        .into_iter()
        .map(|s| p1s_assist::estimate::Sample {
            estimated_minutes: s.estimated_minutes,
            actual_minutes: s.actual_minutes,
        })
        .collect();
    p1s_assist::estimate::learned_factor(&samples)
}

/// The printer's time left corrected by a learned factor.
#[uniffi::export]
pub fn corrected_time_left(remaining_minutes: u32, factor: f64) -> u32 {
    p1s_assist::estimate::corrected_minutes(remaining_minutes, factor)
}
