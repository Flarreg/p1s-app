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
