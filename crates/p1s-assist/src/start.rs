//! Start later: the rules for whether a scheduled print may start now.
//!
//! The P1S has no start-at-a-time command over LAN, so the app itself sends
//! the start at the chosen time, which only works while it's open. A heated
//! machine starting with nobody there needs every check a normal print has,
//! and must never start late by surprise: past the grace period it doesn't
//! start at all.

/// How late a start may still go ahead, in seconds.
pub const GRACE_SECS: f64 = 120.0;
/// The furthest ahead a start can be set, in seconds.
pub const MAX_AHEAD_SECS: f64 = 24.0 * 3600.0;
/// A bed warmer than this may still have the last print on it, °C.
pub const WARM_BED_C: f32 = 40.0;

/// What the printer reported last, and what else the app knows.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Check {
    /// Idle or finished, with no job loaded.
    pub printer_idle: bool,
    /// An error code or a warning that would stop a normal print.
    pub has_problem: bool,
    pub bed_temp: Option<f32>,
    /// The latest report is fresh (the printer is answering).
    pub connected: bool,
    /// A print ran (started or ended) after the start was set, so the
    /// plate-clear confirmation no longer holds.
    pub printed_since_scheduled: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Decision {
    Wait,
    Start,
    /// Too late; tell the person, start nothing.
    Missed,
    /// Can't start safely; tell the person why, start nothing.
    Blocked(Block),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Block {
    NotConnected,
    PrinterBusy,
    Problem,
    BedWarm,
    PrintedSince,
}

impl Block {
    pub fn message(self) -> &'static str {
        match self {
            Self::NotConnected => "The printer wasn't answering at the start time, so the print didn't start.",
            Self::PrinterBusy => "The printer was busy at the start time, so the print didn't start.",
            Self::Problem => "A warning needed your attention at the start time, so the print didn't start.",
            Self::BedWarm => {
                "The bed was still warm at the start time, so a print may still be on it. The print didn't start."
            }
            Self::PrintedSince => {
                "Another print ran after you set the start time, so the plate may not be clear. The print didn't start."
            }
        }
    }
}

/// Whether a time can be chosen: in the future and within 24 hours.
pub fn valid_time(start_at: f64, now: f64) -> bool {
    start_at.is_finite() && now.is_finite() && start_at > now && start_at - now <= MAX_AHEAD_SECS
}

/// `start_at` and `now` are wall-clock seconds. Checks run only once the
/// time has come; before then it waits whatever the printer is doing.
pub fn decide(start_at: f64, now: f64, check: Check) -> Decision {
    if !start_at.is_finite() || !now.is_finite() {
        return Decision::Missed;
    }
    if now < start_at {
        return Decision::Wait;
    }
    if now - start_at > GRACE_SECS {
        return Decision::Missed;
    }
    if check.printed_since_scheduled {
        return Decision::Blocked(Block::PrintedSince);
    }
    if !check.connected {
        return Decision::Blocked(Block::NotConnected);
    }
    if !check.printer_idle {
        return Decision::Blocked(Block::PrinterBusy);
    }
    if check.has_problem {
        return Decision::Blocked(Block::Problem);
    }
    match check.bed_temp {
        Some(t) if t.is_finite() && t <= WARM_BED_C => Decision::Start,
        Some(t) if t.is_finite() => Decision::Blocked(Block::BedWarm),
        // No reading at all: not enough to start a heated machine alone.
        _ => Decision::Blocked(Block::NotConnected),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const OK: Check = Check {
        printer_idle: true,
        has_problem: false,
        bed_temp: Some(24.0),
        connected: true,
        printed_since_scheduled: false,
    };

    #[test]
    fn waits_until_the_time() {
        assert_eq!(decide(1000.0, 999.0, OK), Decision::Wait);
        // Before the time it waits even if the printer is busy now.
        assert_eq!(
            decide(
                1000.0,
                500.0,
                Check {
                    printer_idle: false,
                    ..OK
                }
            ),
            Decision::Wait
        );
    }

    #[test]
    fn starts_at_the_time_when_everything_is_clear() {
        assert_eq!(decide(1000.0, 1000.0, OK), Decision::Start);
        assert_eq!(decide(1000.0, 1000.0 + GRACE_SECS, OK), Decision::Start);
    }

    #[test]
    fn never_starts_late_by_surprise() {
        assert_eq!(decide(1000.0, 1000.0 + GRACE_SECS + 1.0, OK), Decision::Missed);
        assert_eq!(decide(1000.0, 1000.0 + 8.0 * 3600.0, OK), Decision::Missed);
    }

    #[test]
    fn every_check_blocks() {
        let at = 1000.0;
        assert_eq!(
            decide(at, at, Check { connected: false, ..OK }),
            Decision::Blocked(Block::NotConnected)
        );
        assert_eq!(
            decide(
                at,
                at,
                Check {
                    printer_idle: false,
                    ..OK
                }
            ),
            Decision::Blocked(Block::PrinterBusy)
        );
        assert_eq!(
            decide(
                at,
                at,
                Check {
                    has_problem: true,
                    ..OK
                }
            ),
            Decision::Blocked(Block::Problem)
        );
        assert_eq!(
            decide(
                at,
                at,
                Check {
                    bed_temp: Some(55.0),
                    ..OK
                }
            ),
            Decision::Blocked(Block::BedWarm)
        );
        assert_eq!(
            decide(
                at,
                at,
                Check {
                    printed_since_scheduled: true,
                    ..OK
                }
            ),
            Decision::Blocked(Block::PrintedSince)
        );
    }

    #[test]
    fn no_bed_reading_does_not_start() {
        assert_eq!(
            decide(1000.0, 1000.0, Check { bed_temp: None, ..OK }),
            Decision::Blocked(Block::NotConnected)
        );
        assert_eq!(
            decide(
                1000.0,
                1000.0,
                Check {
                    bed_temp: Some(f32::NAN),
                    ..OK
                }
            ),
            Decision::Blocked(Block::NotConnected)
        );
    }

    #[test]
    fn a_print_since_scheduling_outranks_everything() {
        let c = Check {
            printed_since_scheduled: true,
            connected: false,
            printer_idle: false,
            ..OK
        };
        assert_eq!(decide(1000.0, 1000.0, c), Decision::Blocked(Block::PrintedSince));
    }

    #[test]
    fn broken_clocks_never_start() {
        assert_eq!(decide(f64::NAN, 1000.0, OK), Decision::Missed);
        assert_eq!(decide(1000.0, f64::INFINITY, OK), Decision::Missed);
    }

    #[test]
    fn times_must_be_within_a_day() {
        assert!(valid_time(1060.0, 1000.0));
        assert!(!valid_time(1000.0, 1000.0));
        assert!(!valid_time(900.0, 1000.0));
        assert!(!valid_time(1000.0 + MAX_AHEAD_SECS + 1.0, 1000.0));
        assert!(!valid_time(f64::NAN, 1000.0));
    }

    #[test]
    fn every_block_has_a_message() {
        for b in [
            Block::NotConnected,
            Block::PrinterBusy,
            Block::Problem,
            Block::BedWarm,
            Block::PrintedSince,
        ] {
            assert!(b.message().contains("didn't start"));
        }
    }
}
