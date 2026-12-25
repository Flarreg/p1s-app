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

// ---------------------------------------------------------------- Spoolman

use p1s_assist::spoolman;

#[derive(Debug, Clone, uniffi::Record)]
pub struct SpoolmanSpool {
    pub id: u32,
    pub label: String,
    pub used_weight: f64,
    pub remaining_weight: Option<f64>,
}

impl From<spoolman::Spool> for SpoolmanSpool {
    fn from(s: spoolman::Spool) -> Self {
        Self {
            id: s.id,
            label: s.label,
            used_weight: s.used_weight,
            remaining_weight: s.remaining_weight,
        }
    }
}

/// A list of spools, or the reason the reply wasn't one.
#[derive(Debug, Clone, uniffi::Record)]
pub struct SpoolmanList {
    pub spools: Vec<SpoolmanSpool>,
    pub error: Option<String>,
}

#[uniffi::export]
pub fn spoolman_parse_list(body: String) -> SpoolmanList {
    match spoolman::parse_spool_list(&body) {
        Ok(list) => SpoolmanList {
            spools: list.into_iter().map(Into::into).collect(),
            error: None,
        },
        Err(e) => SpoolmanList {
            spools: vec![],
            error: Some(e.to_string()),
        },
    }
}

/// One spool's reply, or none when it isn't a valid spool.
#[uniffi::export]
pub fn spoolman_parse_spool(body: String) -> Option<SpoolmanSpool> {
    spoolman::parse_spool(&body).ok().map(Into::into)
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct SpoolmanRequest {
    pub method: String,
    pub path: String,
    pub body: String,
}

/// The use request, or none for an amount that can't be right.
#[uniffi::export]
pub fn spoolman_use_request(spool_id: u32, grams: f64) -> Option<SpoolmanRequest> {
    spoolman::use_request(spool_id, grams).map(|r| SpoolmanRequest {
        method: r.method.to_string(),
        path: r.path,
        body: r.body,
    })
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SpoolmanOutcome {
    Sent,
    Retry { message: String },
    Drop { message: String },
}

/// `status` is none when there was no reply at all.
#[uniffi::export]
pub fn spoolman_outcome(status: Option<u16>, body: String) -> SpoolmanOutcome {
    match spoolman::outcome(status, &body) {
        spoolman::Outcome::Sent => SpoolmanOutcome::Sent,
        spoolman::Outcome::Retry(message) => SpoolmanOutcome::Retry { message },
        spoolman::Outcome::Drop(message) => SpoolmanOutcome::Drop { message },
    }
}

#[uniffi::export]
pub fn spoolman_already_applied(used_before: f64, grams: f64, used_now: f64) -> bool {
    spoolman::already_applied(used_before, grams, used_now)
}

// ---------------------------------------------------------------- Start later

use p1s_assist::start;

#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct StartCheck {
    pub printer_idle: bool,
    pub has_problem: bool,
    pub bed_temp: Option<f32>,
    pub connected: bool,
    pub printed_since_scheduled: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum StartDecision {
    Wait,
    Start,
    Missed,
    Blocked { message: String },
}

/// Whether a scheduled print may start now. Times are wall-clock seconds.
#[uniffi::export]
pub fn start_later_decide(start_at: f64, now: f64, check: StartCheck) -> StartDecision {
    let c = start::Check {
        printer_idle: check.printer_idle,
        has_problem: check.has_problem,
        bed_temp: check.bed_temp,
        connected: check.connected,
        printed_since_scheduled: check.printed_since_scheduled,
    };
    match start::decide(start_at, now, c) {
        start::Decision::Wait => StartDecision::Wait,
        start::Decision::Start => StartDecision::Start,
        start::Decision::Missed => StartDecision::Missed,
        start::Decision::Blocked(b) => StartDecision::Blocked {
            message: b.message().to_string(),
        },
    }
}

/// A start time in the future and within 24 hours.
#[uniffi::export]
pub fn start_later_valid_time(start_at: f64, now: f64) -> bool {
    start::valid_time(start_at, now)
}

// ---------------------------------------------------------------- Live Activity

use p1s_assist::live;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum LiveStep {
    Nothing,
    Start,
    Update,
    End,
}

/// What the Lock Screen activity last showed.
#[derive(Debug, Clone, Copy, uniffi::Record)]
pub struct LiveShown {
    pub state: JobState,
    pub percent: u8,
    pub finish_at: f64,
    pub sent_at: f64,
}

/// What the Lock Screen activity should do after this report. `shown` is
/// none when nothing is shown. Times are wall-clock seconds.
#[uniffi::export]
pub fn live_activity_step(
    shown: Option<LiveShown>,
    state: JobState,
    percent: u8,
    finish_at: f64,
    now: f64,
) -> LiveStep {
    fn live_state(s: JobState) -> Option<live::LiveState> {
        match s {
            JobState::Printing => Some(live::LiveState::Printing),
            JobState::Paused => Some(live::LiveState::Paused),
            JobState::Preparing => Some(live::LiveState::Preparing),
            _ => None,
        }
    }
    let shown = shown.and_then(|s| {
        live_state(s.state).map(|st| live::Shown {
            state: st,
            percent: s.percent,
            finish_at: s.finish_at,
            sent_at: s.sent_at,
        })
    });
    match live::step(shown, live_state(state), percent, finish_at, now) {
        live::Step::Nothing => LiveStep::Nothing,
        live::Step::Start => LiveStep::Start,
        live::Step::Update => LiveStep::Update,
        live::Step::End => LiveStep::End,
    }
}
