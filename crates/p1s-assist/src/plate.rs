//! Plate cooled alert: after a print finishes, say once when the bed has
//! cooled enough for the part to come off easily.
//!
//! It only knows what the reports say. No reading means no alert, a new
//! print or a heater turned back on cancels it, and a bed that was already
//! cool when the print finished gives no alert (there was nothing to wait
//! for).

/// What the watcher needs from each report.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Report {
    pub phase: Phase,
    /// °C, as the printer reports it.
    pub bed_temp: Option<f32>,
    /// °C; 0 when the heater is off.
    pub bed_target: Option<f32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    /// Preparing, printing or paused.
    Running,
    Finished,
    /// Idle, failed or unknown.
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum State {
    Waiting,
    /// A print finished; `since` is when, in seconds.
    Armed {
        since: f64,
    },
    Done,
}

/// Gives up after this long without reaching the threshold, so a stuck
/// sensor can't fire an alert hours later.
pub const GIVE_UP_SECS: f64 = 2.0 * 3600.0;

#[derive(Debug, Clone)]
pub struct PlateWatch {
    threshold_c: f32,
    state: State,
    last_phase: Option<Phase>,
}

impl PlateWatch {
    /// `threshold_c` is clamped to 20 to 60 °C (68 to 140 °F).
    pub fn new(threshold_c: f32) -> Self {
        let t = if threshold_c.is_finite() {
            threshold_c.clamp(20.0, 60.0)
        } else {
            35.0
        };
        Self {
            threshold_c: t,
            state: State::Waiting,
            last_phase: None,
        }
    }

    pub fn threshold_c(&self) -> f32 {
        self.threshold_c
    }

    /// True while waiting for the bed to cool after a finished print.
    pub fn is_waiting_for_cool(&self) -> bool {
        matches!(self.state, State::Armed { .. })
    }

    /// Feed one report; `now` in seconds on any steady clock. True exactly
    /// once per finished print, when the bed has cooled.
    pub fn update(&mut self, r: Report, now: f64) -> bool {
        let entered_finish = r.phase == Phase::Finished && self.last_phase == Some(Phase::Running);
        self.last_phase = Some(r.phase);
        let temp = r.bed_temp.filter(|t| t.is_finite());
        let heating = r.bed_target.is_some_and(|t| t.is_finite() && t > 0.0);

        if r.phase == Phase::Running {
            self.state = State::Waiting;
            return false;
        }
        if entered_finish {
            // A bed that was already cool needs no alert.
            let already_cool = temp.is_some_and(|t| t <= self.threshold_c);
            self.state = if already_cool {
                State::Done
            } else {
                State::Armed { since: now }
            };
            return false;
        }
        let State::Armed { since } = self.state else {
            return false;
        };
        if heating || !(now - since).is_finite() || now - since > GIVE_UP_SECS || now < since {
            self.state = State::Waiting;
            return false;
        }
        match temp {
            Some(t) if t <= self.threshold_c => {
                self.state = State::Done;
                true
            }
            _ => false,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rep(phase: Phase, temp: Option<f32>, target: Option<f32>) -> Report {
        Report {
            phase,
            bed_temp: temp,
            bed_target: target,
        }
    }

    fn finished_print(w: &mut PlateWatch, bed: f32) {
        assert!(!w.update(rep(Phase::Running, Some(65.0), Some(65.0)), 0.0));
        assert!(!w.update(rep(Phase::Finished, Some(bed), Some(0.0)), 1.0));
    }

    #[test]
    fn alerts_once_when_the_bed_cools() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 64.0);
        assert!(w.is_waiting_for_cool());
        assert!(!w.update(rep(Phase::Finished, Some(50.0), Some(0.0)), 300.0));
        assert!(w.update(rep(Phase::Finished, Some(34.5), Some(0.0)), 900.0));
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 960.0));
        assert!(!w.update(rep(Phase::Other, Some(25.0), Some(0.0)), 2000.0));
    }

    #[test]
    fn exactly_at_the_threshold_counts() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(w.update(rep(Phase::Finished, Some(35.0), Some(0.0)), 600.0));
    }

    #[test]
    fn no_alert_without_a_print_finishing_here() {
        // The app opened on a finished printer: it never saw the print run.
        let mut w = PlateWatch::new(35.0);
        assert!(!w.update(rep(Phase::Finished, Some(60.0), Some(0.0)), 0.0));
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 600.0));
    }

    #[test]
    fn already_cool_bed_gives_no_alert() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 30.0);
        assert!(!w.is_waiting_for_cool());
        assert!(!w.update(rep(Phase::Finished, Some(28.0), Some(0.0)), 60.0));
    }

    #[test]
    fn missing_or_broken_readings_never_alert() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(!w.update(rep(Phase::Finished, None, None), 300.0));
        assert!(!w.update(rep(Phase::Finished, Some(f32::NAN), Some(0.0)), 400.0));
        assert!(w.is_waiting_for_cool());
        assert!(w.update(rep(Phase::Finished, Some(33.0), Some(0.0)), 500.0));
    }

    #[test]
    fn a_new_print_cancels_it() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(!w.update(rep(Phase::Running, Some(55.0), Some(65.0)), 120.0));
        assert!(!w.is_waiting_for_cool());
        assert!(!w.update(rep(Phase::Running, Some(30.0), Some(0.0)), 600.0));
    }

    #[test]
    fn heating_the_bed_again_cancels_it() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(!w.update(rep(Phase::Finished, Some(55.0), Some(60.0)), 120.0));
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 900.0));
    }

    #[test]
    fn gives_up_after_two_hours() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 1.0 + GIVE_UP_SECS + 1.0));
        assert!(!w.is_waiting_for_cool());
    }

    #[test]
    fn a_clock_going_backwards_cancels_rather_than_alerts() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), -50.0));
    }

    #[test]
    fn a_failed_print_gives_no_alert() {
        let mut w = PlateWatch::new(35.0);
        assert!(!w.update(rep(Phase::Running, Some(65.0), Some(65.0)), 0.0));
        assert!(!w.update(rep(Phase::Other, Some(64.0), Some(0.0)), 1.0));
        assert!(!w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 600.0));
    }

    #[test]
    fn the_threshold_is_kept_sane() {
        assert_eq!(PlateWatch::new(5.0).threshold_c(), 20.0);
        assert_eq!(PlateWatch::new(500.0).threshold_c(), 60.0);
        assert_eq!(PlateWatch::new(f32::NAN).threshold_c(), 35.0);
    }

    #[test]
    fn each_finished_print_gets_its_own_alert() {
        let mut w = PlateWatch::new(35.0);
        finished_print(&mut w, 60.0);
        assert!(w.update(rep(Phase::Finished, Some(30.0), Some(0.0)), 600.0));
        assert!(!w.update(rep(Phase::Running, Some(65.0), Some(65.0)), 700.0));
        assert!(!w.update(rep(Phase::Finished, Some(62.0), Some(0.0)), 800.0));
        assert!(w.update(rep(Phase::Finished, Some(31.0), Some(0.0)), 1400.0));
    }
}
