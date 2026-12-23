//! Print failure detection for the P1S.
//!
//! Two kinds of evidence, both cheap enough for an iPad 10th gen:
//!
//! - **Camera frames** ([`sample`]): each frame is reduced to a 16 × 9 grid
//!   of brightness and edge density. The watcher keeps a moving median of the
//!   last few frames (which hides the toolhead as it moves), learns how the
//!   plate looked during the first layers, and looks for
//!   - loose strands ("spaghetti"): many cells suddenly full of fine edges,
//!   - a part that broke loose: abrupt changes beside the part's footprint,
//!   - nothing building: no change on the plate well into the job,
//!   - a picture too dark to judge.
//! - **The printer's reports** ([`StatusInput`]): temperatures off target,
//!   a layer that stops advancing, the part fan off for PLA or PETG, and a
//!   spool about to run out.
//!
//! The P1S camera sends roughly one frame every one to two seconds, so the
//! watcher works on one frame every couple of seconds and needs several in a
//! row before it raises an alert: about 10 to 30 seconds from the first
//! strands to an alert. It is a set of measurements, not a trained model:
//! see `README` in the app for what it can't see.

pub mod sample;

use std::collections::{HashSet, VecDeque};

use serde::{Deserialize, Serialize};

#[cfg(feature = "jpeg")]
pub use sample::sample_jpeg;
pub use sample::{downscale, sample_gray, FrameSample, CELLS, COLS, DARK, ROWS};

/// How readily the watcher raises an alert.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Sensitivity {
    /// Fewer false alarms, slower to react.
    Low,
    Normal,
    /// Reacts to smaller signs, with more false alarms.
    High,
}

impl Sensitivity {
    /// Edge density a cell must gain, cells needed, frames in a row needed.
    fn spaghetti(self) -> (f32, usize, u32) {
        match self {
            Self::Low => (0.28, 6, 4),
            Self::Normal => (0.22, 4, 3),
            Self::High => (0.17, 3, 2),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum FindingKind {
    Spaghetti,
    PartMoved,
    NothingOnPlate,
    CameraDark,
    NozzleTemperature,
    BedTemperature,
    LayerStalled,
    PartFanOff,
    SpoolLow,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub enum Level {
    /// Worth knowing; nothing wrong with the print.
    Info,
    /// Might be going wrong.
    Watch,
    /// Looks like a failure. The app may pause the print.
    Alert,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Finding {
    pub kind: FindingKind,
    pub level: Level,
    /// 0–1: how sure the watcher is. Measurements, not a probability.
    pub confidence: f32,
    pub title: String,
    pub detail: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum WatchState {
    /// No job is printing.
    Idle,
    /// Printing; still collecting the first frames or the first layers.
    Learning,
    /// Watching the camera and the printer's reports.
    Watching,
    /// Printing, but the camera is too dark or sends nothing: only the
    /// printer's reports are checked.
    ReportsOnly,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Verdict {
    pub state: WatchState,
    /// Worst first.
    pub findings: Vec<Finding>,
    /// Frames looked at in this job.
    pub frames: u32,
}

impl Verdict {
    pub fn worst(&self) -> Option<&Finding> {
        self.findings.first()
    }
}

/// What the watcher needs from a status report.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct StatusInput {
    /// Seconds on any steady clock.
    pub time_s: f64,
    /// A job is loaded (preparing, printing or paused).
    pub active: bool,
    /// The job is printing right now (not preparing, not paused).
    pub printing: bool,
    /// Job name or file, to notice a new job.
    pub job: String,
    pub layer: u32,
    pub total_layers: u32,
    pub percent: u32,
    pub nozzle: Option<f32>,
    pub nozzle_target: Option<f32>,
    pub bed: Option<f32>,
    pub bed_target: Option<f32>,
    pub part_fan_percent: Option<u8>,
    /// Material of the spool in use, e.g. "PLA".
    pub material: Option<String>,
    /// Percent left on the spool in use, when the AMS knows.
    pub spool_left: Option<u8>,
}

/// One grid with brightness relative to the frame's mean (so a dimmer
/// light changes little) and edge density.
#[derive(Debug, Clone, PartialEq)]
struct Grid {
    b: Vec<f32>,
    e: Vec<f32>,
}

impl Grid {
    fn of(s: &FrameSample) -> Self {
        let m = s.mean.max(1.0);
        Self {
            b: s.brightness.iter().map(|v| v / m * 100.0).collect(),
            e: s.edges.clone(),
        }
    }

    fn median(frames: &VecDeque<Grid>) -> Self {
        let pick = |f: &dyn Fn(&Grid) -> f32| {
            let mut v: Vec<f32> = frames.iter().map(f).collect();
            v.sort_by(|a, b| a.total_cmp(b));
            v[v.len() / 2]
        };
        Self {
            b: (0..CELLS).map(|c| pick(&|g| g.b[c])).collect(),
            e: (0..CELLS).map(|c| pick(&|g| g.e[c])).collect(),
        }
    }
}

/// Per-cell difference with each row's median difference taken out, so a
/// gantry or a shadow across the whole width doesn't count.
fn row_relative(diff: impl Fn(usize) -> f32) -> Vec<f32> {
    let mut out = vec![0.0; CELLS];
    for r in 0..ROWS {
        let mut row: Vec<f32> = (0..COLS).map(|c| diff(r * COLS + c)).collect();
        let mut sorted = row.clone();
        sorted.sort_by(|a, b| a.total_cmp(b));
        let median = sorted[COLS / 2];
        for v in &mut row {
            *v -= median;
        }
        out[r * COLS..r * COLS + COLS].copy_from_slice(&row);
    }
    out
}

const HISTORY: usize = 5;
/// How far back the "part moved" check compares.
const MOVE_LOOKBACK_S: f64 = 20.0;
/// Frames older than this don't count: the watcher falls back to reports.
const CAMERA_STALE_S: f64 = 30.0;

#[derive(Debug, Default)]
struct Timer {
    since: Option<f64>,
}

impl Timer {
    /// Seconds the condition has held, starting now if it just began.
    fn hold(&mut self, on: bool, now: f64) -> f64 {
        if !on {
            self.since = None;
            return 0.0;
        }
        now - *self.since.get_or_insert(now)
    }
}

/// The watcher for one printer. Feed it status reports and camera frames;
/// read [`Watch::verdict`].
#[derive(Debug)]
pub struct Watch {
    sensitivity: Sensitivity,
    /// Write temperatures in findings in °F instead of °C.
    fahrenheit: bool,
    job: String,
    last: Option<StatusInput>,
    dismissed: HashSet<FindingKind>,

    // Camera.
    frames: u32,
    last_frame_s: Option<f64>,
    last_mean: Option<f32>,
    dark: bool,
    history: VecDeque<Grid>,
    backgrounds: VecDeque<(f64, Grid)>,
    baseline: Option<Grid>,
    baseline_early: bool,
    footprint: [bool; COLS],
    part_seen: bool,
    spaghetti_run: u32,
    spaghetti_cells: usize,
    moved_run: u32,
    moved_cells: usize,
    nothing: bool,

    // Reports.
    nozzle_off: Timer,
    nozzle_way_off: Timer,
    bed_off: Timer,
    /// The last targets seen, and until when a heater that is still
    /// heating or cooling to a new target isn't judged.
    nozzle_goal: Option<f32>,
    nozzle_settle_until: f64,
    bed_goal: Option<f32>,
    bed_settle_until: f64,
    fan_off: Timer,
    layer: u32,
    layer_since: f64,
    layer_times: VecDeque<f64>,
    stalled_s: f64,
    stall_limit_s: f64,
    findings_reports: Vec<Finding>,
}

impl Watch {
    pub fn new(sensitivity: Sensitivity) -> Self {
        Self {
            sensitivity,
            fahrenheit: false,
            job: String::new(),
            last: None,
            dismissed: HashSet::new(),
            frames: 0,
            last_frame_s: None,
            last_mean: None,
            dark: false,
            history: VecDeque::new(),
            backgrounds: VecDeque::new(),
            baseline: None,
            baseline_early: false,
            footprint: [false; COLS],
            part_seen: false,
            spaghetti_run: 0,
            spaghetti_cells: 0,
            moved_run: 0,
            moved_cells: 0,
            nothing: false,
            nozzle_off: Timer::default(),
            nozzle_way_off: Timer::default(),
            bed_off: Timer::default(),
            nozzle_goal: None,
            nozzle_settle_until: 0.0,
            bed_goal: None,
            bed_settle_until: 0.0,
            fan_off: Timer::default(),
            layer: 0,
            layer_since: 0.0,
            layer_times: VecDeque::new(),
            stalled_s: 0.0,
            stall_limit_s: 600.0,
            findings_reports: Vec::new(),
        }
    }

    pub fn set_sensitivity(&mut self, s: Sensitivity) {
        self.sensitivity = s;
    }

    /// Write temperatures in findings in °F (true) or °C (false, the default).
    pub fn set_fahrenheit(&mut self, on: bool) {
        self.fahrenheit = on;
    }

    /// A temperature from the printer (°C) in the person's unit.
    fn temp(&self, celsius: f32) -> String {
        if self.fahrenheit {
            format!("{:.0} °F", celsius * 9.0 / 5.0 + 32.0)
        } else {
            format!("{celsius:.0} °C")
        }
    }

    /// Stop reporting this kind of finding until the next job.
    pub fn dismiss(&mut self, kind: FindingKind) {
        self.dismissed.insert(kind);
    }

    fn reset_job(&mut self, job: &str) {
        let (sensitivity, fahrenheit) = (self.sensitivity, self.fahrenheit);
        *self = Self::new(sensitivity);
        self.fahrenheit = fahrenheit;
        self.job = job.to_string();
    }

    /// Take a status report.
    pub fn update_status(&mut self, s: StatusInput) {
        if !s.active {
            if self.last.as_ref().is_some_and(|l| l.active) || !self.job.is_empty() {
                self.reset_job("");
            }
            self.last = Some(s);
            return;
        }
        if s.job != self.job {
            self.reset_job(&s.job);
        }
        let now = s.time_s;
        let dt = self.last.as_ref().map_or(0.0, |l| (now - l.time_s).max(0.0));
        // Paused or preparing time doesn't count towards a stalled layer.
        if !s.printing {
            self.layer_since += dt;
        }
        if s.layer != self.layer {
            if self.layer >= 2 && s.layer == self.layer + 1 {
                self.layer_times.push_back(now - self.layer_since);
                if self.layer_times.len() > 12 {
                    self.layer_times.pop_front();
                }
            }
            self.layer = s.layer;
            self.layer_since = now;
        }
        let mut found = Vec::new();
        if s.printing {
            self.check_reports(&s, now, &mut found);
        } else {
            self.nozzle_off.hold(false, now);
            self.nozzle_way_off.hold(false, now);
            self.bed_off.hold(false, now);
            self.fan_off.hold(false, now);
        }
        self.findings_reports = found;
        self.last = Some(s);
    }

    fn check_reports(&mut self, s: &StatusInput, now: f64, found: &mut Vec<Finding>) {
        // A new target (the person changed it, or a multi-colour job moved
        // to a filament printed hotter) gives the heater time to get there
        // before it's judged: a slow hotend in a cold room can take minutes.
        if let Some(goal) = s.nozzle_target {
            if self.nozzle_goal.is_some_and(|g| (g - goal).abs() >= 5.0) {
                self.nozzle_settle_until = now + 180.0;
            }
            self.nozzle_goal = Some(goal);
        }
        if let Some(goal) = s.bed_target {
            if self.bed_goal.is_some_and(|g| (g - goal).abs() >= 3.0) {
                self.bed_settle_until = now + 600.0;
            }
            self.bed_goal = Some(goal);
        }
        if let (Some(t), Some(goal)) = (s.nozzle, s.nozzle_target.filter(|g| *g >= 150.0)) {
            let off = (t - goal).abs();
            if now < self.nozzle_settle_until && off >= 12.0 {
                // Still on its way; once it arrives, the wait is over.
                self.nozzle_way_off.hold(false, now);
                self.nozzle_off.hold(false, now);
            } else {
                self.nozzle_settle_until = 0.0;
            }
            let judged = now >= self.nozzle_settle_until;
            let way = self.nozzle_way_off.hold(judged && off >= 25.0, now);
            let some = self.nozzle_off.hold(judged && off >= 12.0, now);
            if way >= 45.0 {
                found.push(finding(
                    FindingKind::NozzleTemperature,
                    Level::Alert,
                    0.8,
                    "Nozzle far off its temperature",
                    format!("{} for a target of {} for over 45 s. A failing heater, a loose thermistor or a blob of filament around the hotend can cause this.", self.temp(t), self.temp(goal)),
                ));
            } else if some >= 90.0 {
                found.push(finding(
                    FindingKind::NozzleTemperature,
                    Level::Watch,
                    0.55,
                    "Nozzle off its temperature",
                    format!("{} for a target of {} for over 90 s.", self.temp(t), self.temp(goal)),
                ));
            }
        }
        if let (Some(t), Some(goal)) = (s.bed, s.bed_target.filter(|g| *g >= 35.0)) {
            let off = (t - goal).abs() >= 8.0;
            if !(now < self.bed_settle_until && off) {
                self.bed_settle_until = 0.0;
            }
            let judged = now >= self.bed_settle_until;
            if self.bed_off.hold(judged && off, now) >= 180.0 {
                found.push(finding(
                    FindingKind::BedTemperature,
                    Level::Watch,
                    0.5,
                    "Bed off its temperature",
                    format!(
                        "{} for a target of {} for over 3 minutes. Parts can lift at the corners.",
                        self.temp(t),
                        self.temp(goal)
                    ),
                ));
            }
        }
        // A layer that doesn't advance: a clog, or the head printing in the air
        // after a part came loose. Judged against how long layers have taken.
        let mut typical = self.layer_times.iter().copied().collect::<Vec<_>>();
        typical.sort_by(|a, b| a.total_cmp(b));
        let median = typical.get(typical.len() / 2).copied().unwrap_or(0.0);
        self.stall_limit_s = (median * 4.0).max(600.0);
        self.stalled_s = now - self.layer_since;
        if s.layer >= 1 && s.total_layers > s.layer {
            let minutes = (self.stalled_s / 60.0).round();
            if self.stalled_s >= self.stall_limit_s * 2.0 {
                found.push(finding(
                    FindingKind::LayerStalled,
                    Level::Alert,
                    0.7,
                    "Print stopped advancing",
                    format!(
                        "Still on layer {} after {minutes:.0} minutes, far longer than its layers have taken.",
                        s.layer
                    ),
                ));
            } else if self.stalled_s >= self.stall_limit_s {
                found.push(finding(
                    FindingKind::LayerStalled,
                    Level::Watch,
                    0.5,
                    "Layer taking unusually long",
                    format!("Still on layer {} after {minutes:.0} minutes.", s.layer),
                ));
            }
        }
        let cooled = s
            .material
            .as_deref()
            .is_some_and(|m| m.to_ascii_uppercase().starts_with("PLA") || m.to_ascii_uppercase().starts_with("PETG"));
        if cooled && s.layer >= 4 && self.fan_off.hold(s.part_fan_percent == Some(0), now) >= 300.0 {
            found.push(finding(
                FindingKind::PartFanOff,
                Level::Watch,
                0.45,
                "Part cooling fan off",
                "The part fan has been off for 5 minutes on a material that needs it. Overhangs and small details may sag.".into(),
            ));
        }
        if let Some(left) = s.spool_left.filter(|l| *l <= 5) {
            if s.percent < 90 {
                found.push(finding(
                    FindingKind::SpoolLow,
                    Level::Watch,
                    0.6,
                    "Spool almost empty",
                    format!("About {left}% left with the job {}% done. The printer pauses when it runs out unless another slot holds the same filament with auto refill on.", s.percent),
                ));
            }
        }
    }

    /// Take a camera frame. Frames while nothing is printing are ignored.
    pub fn add_frame(&mut self, sample: &FrameSample, time_s: f64) {
        let Some(status) = self.last.clone() else { return };
        if !status.printing || !sample.is_valid() {
            return;
        }
        self.frames += 1;
        self.last_frame_s = Some(time_s);
        self.dark = sample.mean < DARK;
        if self.dark {
            self.history.clear();
            self.spaghetti_run = 0;
            self.moved_run = 0;
            return;
        }
        // The light changed (switched on, a door opened): start the moving
        // median again rather than mix two kinds of picture.
        if let Some(prev) = self.last_mean {
            if (sample.mean / prev.max(1.0) - 1.0).abs() > 0.3 {
                self.history.clear();
                self.backgrounds.clear();
            }
        }
        self.last_mean = Some(sample.mean);
        self.history.push_back(Grid::of(sample));
        if self.history.len() > HISTORY {
            self.history.pop_front();
        }
        if self.history.len() < 3 {
            return;
        }
        let bg = Grid::median(&self.history);
        self.backgrounds.push_back((time_s, bg.clone()));
        while self.backgrounds.len() > 2
            && self
                .backgrounds
                .get(1)
                .is_some_and(|(t, _)| time_s - t >= MOVE_LOOKBACK_S)
        {
            self.backgrounds.pop_front();
        }

        let Some(base) = self.baseline.clone() else {
            // Learn the plate during the first layers; a watcher that starts
            // late learns what it sees, and skips the checks that need an
            // empty plate.
            self.baseline_early = status.layer <= 2 || status.percent <= 2;
            self.baseline = Some(bg);
            return;
        };

        let de = row_relative(|c| bg.e[c] - base.e[c]);
        let db = row_relative(|c| bg.b[c] - base.b[c]);

        // Loose strands: many cells suddenly full of fine edges.
        let (gain, cells_needed, _) = self.sensitivity.spaghetti();
        let busy = (COLS..CELLS).filter(|&c| de[c] >= gain && bg.e[c] >= gain).count();
        self.spaghetti_cells = busy;
        if busy >= cells_needed {
            self.spaghetti_run += 1;
        } else {
            self.spaghetti_run = 0;
        }

        // A part that broke loose: abrupt changes at plate level beside
        // where the part was, compared with ~20 s ago.
        let jump = match self.backgrounds.front() {
            Some((t, old)) if time_s - t >= MOVE_LOOKBACK_S * 0.5 => row_relative(|c| bg.b[c] - old.b[c]),
            _ => vec![0.0; CELLS],
        };
        let near = |footprint: &[bool; COLS], col: usize| {
            (col.saturating_sub(1)..=(col + 1).min(COLS - 1)).any(|k| footprint[k])
        };
        let moved = if self.part_seen {
            (COLS * ROWS / 3..CELLS)
                .filter(|&c| jump[c].abs() >= 20.0 && !near(&self.footprint, c % COLS))
                .count()
        } else {
            0
        };
        self.moved_cells = moved;

        // Where the part is: columns clearly different from the plate. Free
        // to grow during the first layers; later only next to the part, and
        // only by gradual change, so a part that slid aside isn't learnt as
        // where it belongs.
        let learning = status.layer <= (status.total_layers / 10).max(3);
        if self.spaghetti_run == 0 && self.moved_run == 0 {
            for c in 0..CELLS {
                let col = c % COLS;
                let differs = db[c].abs() >= 12.0 || de[c] >= 0.12;
                let gradual = jump[c].abs() < 20.0;
                if differs && (learning || (gradual && near(&self.footprint, col))) {
                    self.footprint[col] = true;
                    self.part_seen = true;
                }
            }
        }
        if moved >= 2 {
            self.moved_run += 1;
        } else {
            self.moved_run = self.moved_run.saturating_sub(1);
        }

        self.nothing = self.baseline_early
            && !self.part_seen
            && status.percent >= 12
            && status.layer >= (status.total_layers / 8).max(15);
    }

    /// Everything the watcher thinks now. `now_s` is on the same clock as
    /// the reports and frames.
    pub fn verdict(&self, now_s: f64) -> Verdict {
        let Some(status) = self.last.as_ref().filter(|s| s.active) else {
            return Verdict {
                state: WatchState::Idle,
                findings: Vec::new(),
                frames: 0,
            };
        };
        let camera = self.last_frame_s.is_some_and(|t| now_s - t <= CAMERA_STALE_S);
        let mut findings = self.findings_reports.clone();
        let state = if !status.printing {
            WatchState::Watching
        } else if !camera || self.dark {
            WatchState::ReportsOnly
        } else if self.baseline.is_none() {
            WatchState::Learning
        } else {
            WatchState::Watching
        };
        if status.printing && camera && self.dark {
            findings.push(finding(
                FindingKind::CameraDark,
                Level::Info,
                1.0,
                "Camera too dark to watch",
                "Turn on the chamber light so the camera can check the print. Temperatures and progress are still checked.".into(),
            ));
        }
        if status.printing && camera && !self.dark {
            let (_, cells_needed, run_needed) = self.sensitivity.spaghetti();
            if self.spaghetti_run >= run_needed {
                let extra = (self.spaghetti_cells - cells_needed) as f32 * 0.05
                    + (self.spaghetti_run - run_needed) as f32 * 0.04;
                findings.push(finding(
                    FindingKind::Spaghetti,
                    Level::Alert,
                    (0.6 + extra).min(0.95),
                    "Looks like spaghetti",
                    format!(
                        "Loose strands of filament in {} areas of the picture, growing over the last frames.",
                        self.spaghetti_cells
                    ),
                ));
            } else if self.spaghetti_run >= 1 {
                findings.push(finding(
                    FindingKind::Spaghetti,
                    Level::Watch,
                    0.35,
                    "Possible loose strands",
                    "Fine detail appeared on the plate. Checking the next frames.".into(),
                ));
            }
            if self.moved_run >= 2 {
                findings.push(finding(
                    FindingKind::PartMoved,
                    Level::Alert,
                    (0.55 + self.moved_cells.saturating_sub(2) as f32 * 0.06).min(0.9),
                    "Part may have come loose",
                    "Something on the plate moved beside where the part was building.".into(),
                ));
            }
            if self.nothing {
                findings.push(finding(
                    FindingKind::NothingOnPlate,
                    Level::Watch,
                    0.45,
                    "Nothing seems to be building",
                    format!("The plate looks the same as at the start with the job {}% done. Very flat parts and filament the color of the plate are hard to see.", status.percent),
                ));
            }
        }
        findings.retain(|f| !self.dismissed.contains(&f.kind));
        findings.sort_by(|a, b| b.level.cmp(&a.level).then(b.confidence.total_cmp(&a.confidence)));
        Verdict {
            state,
            findings,
            frames: self.frames,
        }
    }
}

fn finding(kind: FindingKind, level: Level, confidence: f32, title: &str, detail: String) -> Finding {
    Finding {
        kind,
        level,
        confidence,
        title: title.into(),
        detail,
    }
}

#[cfg(test)]
mod tests;
