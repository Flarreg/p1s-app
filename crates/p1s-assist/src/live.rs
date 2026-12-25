//! Lock Screen progress (Live Activity): when to start, update and end it.
//!
//! iPadOS limits how often an app may update a Live Activity, and each
//! update costs battery, so only changes someone would notice go through:
//! a new state, a whole percent, the finish time moving by 2 minutes or
//! more, or 5 minutes without an update.

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LiveState {
    Printing,
    Paused,
    /// Preparing: heating, levelling.
    Preparing,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Shown {
    pub state: LiveState,
    pub percent: u8,
    /// Wall-clock seconds the print should finish.
    pub finish_at: f64,
    /// When this was sent, wall-clock seconds.
    pub sent_at: f64,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Step {
    Nothing,
    Start,
    Update,
    End,
}

pub const MIN_FINISH_MOVE_SECS: f64 = 120.0;
pub const REFRESH_SECS: f64 = 300.0;

/// `now_state` is `None` when no job is running.
pub fn step(shown: Option<Shown>, now_state: Option<LiveState>, percent: u8, finish_at: f64, now: f64) -> Step {
    match (shown, now_state) {
        (None, None) => Step::Nothing,
        (Some(_), None) => Step::End,
        (None, Some(_)) => Step::Start,
        (Some(s), Some(state)) => {
            let moved = finish_at.is_finite()
                && s.finish_at.is_finite()
                && (finish_at - s.finish_at).abs() >= MIN_FINISH_MOVE_SECS;
            let stale = !now.is_finite() || now - s.sent_at >= REFRESH_SECS || now < s.sent_at;
            if s.state != state || s.percent != percent || moved || stale {
                Step::Update
            } else {
                Step::Nothing
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shown() -> Shown {
        Shown {
            state: LiveState::Printing,
            percent: 40,
            finish_at: 10_000.0,
            sent_at: 1_000.0,
        }
    }

    #[test]
    fn starts_and_ends_with_the_job() {
        assert_eq!(step(None, Some(LiveState::Preparing), 0, 9_000.0, 0.0), Step::Start);
        assert_eq!(step(Some(shown()), None, 0, 0.0, 1_010.0), Step::End);
        assert_eq!(step(None, None, 0, 0.0, 0.0), Step::Nothing);
    }

    #[test]
    fn small_changes_wait() {
        assert_eq!(
            step(Some(shown()), Some(LiveState::Printing), 40, 10_060.0, 1_100.0),
            Step::Nothing
        );
    }

    #[test]
    fn noticeable_changes_go_through() {
        let s = Some(shown());
        assert_eq!(step(s, Some(LiveState::Paused), 40, 10_000.0, 1_010.0), Step::Update);
        assert_eq!(step(s, Some(LiveState::Printing), 41, 10_000.0, 1_010.0), Step::Update);
        assert_eq!(step(s, Some(LiveState::Printing), 40, 10_120.0, 1_010.0), Step::Update);
        assert_eq!(step(s, Some(LiveState::Printing), 40, 10_000.0, 1_300.0), Step::Update);
    }

    #[test]
    fn a_broken_clock_refreshes_rather_than_freezing() {
        let s = Some(shown());
        assert_eq!(step(s, Some(LiveState::Printing), 40, 10_000.0, 500.0), Step::Update);
        assert_eq!(step(s, Some(LiveState::Printing), 40, f64::NAN, f64::NAN), Step::Update);
    }
}
