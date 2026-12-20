//! What needs the person's attention before the next print, in three levels:
//!
//! - **Minor**: something is due soon. The app shows a badge.
//! - **Serious**: overdue, or likely to spoil prints. Starting a print asks
//!   once, listing what could go wrong.
//! - **Critical**: could damage the printer or be unsafe. Printing is held
//!   behind three confirmations.
//!
//! Levels come only from what the printer reports and from the person's own
//! maintenance log. Nothing here estimates wear the printer can't measure.
//! Each alert says where it came from, so the app can say "the printer
//! reports" or "from your maintenance log" and never claim to detect
//! something it can't.

use crate::{AlertSeverity, StatusSnapshot};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, uniffi::Enum)]
pub enum AlertLevel {
    Minor,
    Serious,
    Critical,
}

/// Where an alert comes from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AlertOrigin {
    /// The printer reports it; it clears the moment the printer stops.
    Printer,
    /// From the maintenance log; it clears when the person marks the job done.
    MaintenanceLog,
    /// Forced on from the demo printer's options, for trying the alerts out.
    Demo,
    /// The app's own count of what's left on a spool; it clears when the
    /// person swaps the roll or corrects the count.
    SpoolTracker,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct IssueAlert {
    /// Stable id: `hms:<code>`, `maint:<id>`, `fan:heatbreak`, …
    pub id: String,
    pub level: AlertLevel,
    pub origin: AlertOrigin,
    pub title: String,
    /// Why it matters, in a sentence.
    pub why: String,
    /// What happens if you print anyway, for the confirmation.
    pub risk: String,
    /// What fixes it.
    pub fix: String,
}

/// One maintenance job from the app's log.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct MaintenanceDue {
    pub id: String,
    pub title: String,
    pub why: String,
    pub interval_hours: f64,
    /// Print hours until it's due; negative once overdue.
    pub hours_left: f64,
}

/// When maintenance moves up a level. Set in Settings.
#[derive(Debug, Clone, Copy, PartialEq, uniffi::Record)]
pub struct AlertThresholds {
    /// Minor from this many print hours before it's due.
    pub minor_hours_before: f64,
    /// Critical once overdue by this share of its interval (1.0 = a whole
    /// interval late).
    pub critical_overdue_share: f64,
    /// When false, critical alerts are shown as serious and don't hold
    /// printing. Turning this off asks first in the app.
    pub critical_gate: bool,
}

#[uniffi::export]
pub fn default_alert_thresholds() -> AlertThresholds {
    AlertThresholds {
        minor_hours_before: 20.0,
        critical_overdue_share: 1.0,
        critical_gate: true,
    }
}

/// An alert forced on in the demo printer's options.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct DemoAlert {
    /// The id of a real alert to raise to `level`, or any new id.
    pub id: String,
    pub level: AlertLevel,
}

/// What starting a print has to go through.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum PrintGate {
    /// Nothing serious: print straight away.
    Clear,
    /// One "Are you sure?" listing these.
    Confirm { alerts: Vec<IssueAlert> },
    /// Three confirmations, the last two with a 3 second wait; the last also asks for "print anyway" typed.
    Critical { alerts: Vec<IssueAlert> },
}

fn alert(
    id: &str,
    level: AlertLevel,
    origin: AlertOrigin,
    title: &str,
    why: &str,
    risk: &str,
    fix: &str,
) -> IssueAlert {
    IssueAlert {
        id: id.into(),
        level,
        origin,
        title: title.into(),
        why: why.into(),
        risk: risk.into(),
        fix: fix.into(),
    }
}

/// A plain name and the part at risk for an HMS code such as
/// `0300_0100_0001_0001`, from its module (the first word) and, for the
/// motion controller, its group (the second word). Codes this doesn't know
/// get a general name rather than a guess.
fn hms_part(code: &str) -> (&'static str, &'static str) {
    let mut words = code.split('_');
    let module = words.next().unwrap_or("");
    let group = words.next().unwrap_or("");
    match (module, group.get(..2).unwrap_or("")) {
        ("0300", "01") => ("Heatbed heater fault", "the heatbed and its heater"),
        ("0300", _) => ("Heating or motion fault", "the heaters, fans or motors"),
        ("0500", _) => ("Mainboard fault", "the printer's mainboard"),
        ("0800", _) => ("Toolhead fault", "the toolhead"),
        ("0C00", _) => ("Camera or sensor fault", "the camera and its sensors"),
        (m, _) if m.starts_with("07") => ("AMS fault", "the AMS"),
        _ => ("Printer fault", "the part that's failing"),
    }
}

/// Everything that needs attention now, most urgent first.
#[uniffi::export]
pub fn evaluate_alerts(
    status: Option<StatusSnapshot>,
    maintenance: Vec<MaintenanceDue>,
    thresholds: AlertThresholds,
    demo: Vec<DemoAlert>,
) -> Vec<IssueAlert> {
    use AlertLevel::*;
    use AlertOrigin::*;
    let mut out: Vec<IssueAlert> = Vec::new();

    if let Some(s) = status.as_ref().filter(|s| s.has_data) {
        for a in &s.alerts {
            let level = match a.severity {
                AlertSeverity::Fatal => Critical,
                AlertSeverity::Serious => Serious,
                AlertSeverity::Common => Minor,
                AlertSeverity::Info => continue,
            };
            let (name, part) = hms_part(&a.code);
            out.push(alert(
                &format!("hms:{}", a.code),
                level,
                Printer,
                name,
                &format!(
                    "The printer reports fault {} with {part}. This clears once the printer stops reporting it.",
                    a.code
                ),
                &match level {
                    Critical => {
                        format!("This can severely damage your printer. Printing now can damage {part} further.")
                    }
                    Serious => format!("The print is likely to fail or come out wrong. The printer points at {part}."),
                    Minor => format!("A warning about {part}. Printing is usually fine."),
                },
                &format!(
                    "Look up fault {} on the printer's screen or its help page, and follow the steps there.",
                    a.code
                ),
            ));
        }

        // The hotend fan keeps heat out of the cold side. Hot nozzle, fan at
        // zero for a status report: heat creep and clogs, worst case melted
        // parts.
        if let (Some(t), Some(0)) = (s.nozzle_temp, s.heatbreak_fan_percent) {
            if t >= 80.0 {
                out.push(alert(
                    "fan:heatbreak",
                    Critical,
                    Printer,
                    "Hotend fan isn't spinning",
                    "The nozzle is hot but the printer reports its hotend fan at 0%.",
                    "This can severely damage your printer. Without that fan, heat climbs up into the heatbreak: filament melts where it shouldn't and jams the hotend solid, and the plastic parts of the toolhead can soften and warp. A hotend ruined this way has to be replaced.",
                    "Let the nozzle cool, then check the fan for a loose plug or a string of filament.",
                ));
            }
        }

        if s.sd_card == Some(false) {
            out.push(alert(
                "sd:missing",
                Serious,
                Printer,
                "No SD card in the printer",
                "The printer says there's no card. Files sent from the app are stored on it before printing.",
                "The print can't start without a card.",
                "Put the card back in the slot on the front of the printer.",
            ));
        }

        for unit in &s.ams {
            match unit.humidity_level {
                Some(1) => out.push(alert(
                    &format!("ams:{}:humidity", unit.index),
                    Serious,
                    Printer,
                    &format!("AMS {} is damp", unit.index + 1),
                    "The AMS reports its wettest humidity level. Filament soaks up water and prints get stringy and weak.",
                    "Expect stringing, bubbles and rough surfaces, worst with PETG, TPU and nylon.",
                    "Swap the desiccant and dry the filament.",
                )),
                Some(2) => out.push(alert(
                    &format!("ams:{}:humidity", unit.index),
                    Minor,
                    Printer,
                    &format!("AMS {} is getting damp", unit.index + 1),
                    "The AMS humidity is one step from its wettest level.",
                    "Some stringing on moisture-sensitive filament.",
                    "Swap the desiccant soon.",
                )),
                _ => {}
            }
        }

        let active = s.active_tray.and_then(|i| {
            s.ams
                .iter()
                .flat_map(|u| u.trays.iter())
                .chain(s.external_spool.iter())
                .find(|t| t.index == i)
        });
        if let Some(pct) = active
            .and_then(|t| t.remaining_percent)
            .filter(|&p| (0..10).contains(&p))
        {
            out.push(alert(
                "filament:low",
                Minor,
                Printer,
                "Loaded spool is nearly empty",
                &format!("The AMS estimates {pct}% left on the spool that's loaded."),
                "A long print may run out part way.",
                "Load a fuller spool, or turn on switching to a matching spool.",
            ));
        }
    }

    let minor_window = thresholds.minor_hours_before.max(0.0);
    let critical_share = thresholds.critical_overdue_share.max(0.1);
    for m in &maintenance {
        if !m.hours_left.is_finite() || !m.interval_hours.is_finite() {
            continue;
        }
        let level = if m.hours_left <= -(m.interval_hours * critical_share) {
            Critical
        } else if m.hours_left <= 0.0 {
            Serious
        } else if m.hours_left <= minor_window {
            Minor
        } else {
            continue;
        };
        let when = if m.hours_left <= 0.0 {
            format!("Overdue by {:.0} print hours.", -m.hours_left)
        } else {
            format!("Due in {:.0} print hours.", m.hours_left.ceil())
        };
        out.push(alert(
            &format!("maint:{}", m.id),
            level,
            MaintenanceLog,
            &m.title,
            &format!("{when} {}", m.why),
            match level {
                Critical => "This can damage your printer. Running this far past due wears out the parts this job looks after, and can end in a repair.",
                Serious => "Overdue upkeep shows up as noise, worse prints and faster wear.",
                Minor => "Nothing yet. It's coming up.",
            },
            "Do the job, then mark it done in Maintenance.",
        ));
    }

    for d in &demo {
        if let Some(existing) = out.iter_mut().find(|a| a.id == d.id) {
            existing.level = d.level;
            existing.origin = Demo;
        } else {
            out.push(alert(
                &d.id,
                d.level,
                Demo,
                &format!("Test alert: {}", d.id),
                "Raised from the demo printer's options so you can see how alerts behave.",
                "Nothing real. This is a test.",
                "Clear it in the demo printer's options.",
            ));
        }
    }

    if !thresholds.critical_gate {
        for a in &mut out {
            if a.level == Critical {
                a.level = Serious;
            }
        }
    }
    out.sort_by(|a, b| b.level.cmp(&a.level).then_with(|| a.id.cmp(&b.id)));
    out
}

/// A spool the app keeps count of.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SpoolLevel {
    pub tray: u32,
    /// How the person knows it: `AMS slot 2, black PLA`.
    pub label: String,
    pub grams_left: f64,
    /// The person's "running low" mark.
    pub low_grams: f64,
}

/// Below this a spool is nearly out: about 7 m of 1.75 mm PLA.
pub const SPOOL_NEARLY_OUT_G: f64 = 20.0;

/// Alerts for spools running low, by the app's own count. Never critical:
/// the printer pauses when filament runs out, so running dry spoils time,
/// not the printer.
#[uniffi::export]
pub fn spool_alerts(spools: Vec<SpoolLevel>) -> Vec<IssueAlert> {
    let mut out = Vec::new();
    for s in &spools {
        if !s.grams_left.is_finite() || !s.low_grams.is_finite() {
            continue;
        }
        let left = s.grams_left.max(0.0);
        let (level, title, risk) = if left <= SPOOL_NEARLY_OUT_G.min(s.low_grams) {
            (
                AlertLevel::Serious,
                format!("{} is nearly out", s.label),
                "Most prints need more than this. The printer pauses when it runs out, and a long pause can leave a line on the print.",
            )
        } else if left <= s.low_grams {
            (
                AlertLevel::Minor,
                format!("{} is running low", s.label),
                "Nothing yet. A big print might not fit on what's left.",
            )
        } else {
            continue;
        };
        out.push(alert(
            &format!("spool:{}", s.tray),
            level,
            AlertOrigin::SpoolTracker,
            &title,
            &format!("About {left:.0} g left, by this app's count of what's been printed."),
            risk,
            "Load a new roll, or fix the count in Settings, Filament and cost.",
        ));
    }
    out
}

/// What starting a print needs, given the current alerts.
#[uniffi::export]
pub fn print_gate(alerts: Vec<IssueAlert>) -> PrintGate {
    let critical: Vec<IssueAlert> = alerts
        .iter()
        .filter(|a| a.level == AlertLevel::Critical)
        .cloned()
        .collect();
    if !critical.is_empty() {
        return PrintGate::Critical { alerts: critical };
    }
    let serious: Vec<IssueAlert> = alerts.into_iter().filter(|a| a.level == AlertLevel::Serious).collect();
    if serious.is_empty() {
        PrintGate::Clear
    } else {
        PrintGate::Confirm { alerts: serious }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn due(id: &str, interval: f64, left: f64) -> MaintenanceDue {
        MaintenanceDue {
            id: id.into(),
            title: id.into(),
            why: "Because.".into(),
            interval_hours: interval,
            hours_left: left,
        }
    }

    #[test]
    fn maintenance_levels_follow_the_log() {
        let t = default_alert_thresholds();
        let a = evaluate_alerts(None, vec![due("rods", 200.0, 50.0)], t, vec![]);
        let spool = |g| SpoolLevel {
            tray: 1,
            label: "AMS slot 2".into(),
            grams_left: g,
            low_grams: 100.0,
        };
        assert!(spool_alerts(vec![spool(300.0)]).is_empty());
        assert_eq!(spool_alerts(vec![spool(80.0)])[0].level, AlertLevel::Minor);
        assert_eq!(spool_alerts(vec![spool(10.0)])[0].level, AlertLevel::Serious);
        assert_eq!(spool_alerts(vec![spool(f64::NAN)]).len(), 0);
        assert!(a.is_empty(), "not due yet: nothing");
        let a = evaluate_alerts(None, vec![due("rods", 200.0, 10.0)], t, vec![]);
        assert_eq!(a[0].level, AlertLevel::Minor);
        assert_eq!(a[0].origin, AlertOrigin::MaintenanceLog);
        let a = evaluate_alerts(None, vec![due("rods", 200.0, -1.0)], t, vec![]);
        assert_eq!(a[0].level, AlertLevel::Serious);
        let a = evaluate_alerts(None, vec![due("rods", 200.0, -200.0)], t, vec![]);
        assert_eq!(a[0].level, AlertLevel::Critical);
        // Marked done: hours_left back to the interval, alert gone.
        let a = evaluate_alerts(None, vec![due("rods", 200.0, 200.0)], t, vec![]);
        assert!(a.is_empty());
        // Junk numbers never raise anything.
        let a = evaluate_alerts(
            None,
            vec![due("x", f64::NAN, -5.0), due("y", 10.0, f64::INFINITY)],
            t,
            vec![],
        );
        assert!(a.is_empty());
    }

    #[test]
    fn gate_follows_the_worst_alert_and_can_be_softened() {
        let mut t = default_alert_thresholds();
        let crit = evaluate_alerts(
            None,
            vec![due("rods", 200.0, -400.0), due("belts", 500.0, -1.0)],
            t,
            vec![],
        );
        assert!(matches!(print_gate(crit.clone()), PrintGate::Critical { ref alerts } if alerts.len() == 1));
        assert_eq!(crit[0].level, AlertLevel::Critical, "most urgent first");
        t.critical_gate = false;
        let soft = evaluate_alerts(None, vec![due("rods", 200.0, -400.0)], t, vec![]);
        assert!(matches!(print_gate(soft), PrintGate::Confirm { .. }));
        let minor = evaluate_alerts(None, vec![due("rods", 200.0, 5.0)], t, vec![]);
        assert_eq!(print_gate(minor), PrintGate::Clear);
        assert_eq!(print_gate(vec![]), PrintGate::Clear);
    }

    #[test]
    fn demo_alerts_raise_and_override() {
        let t = default_alert_thresholds();
        let a = evaluate_alerts(
            None,
            vec![due("rods", 200.0, 10.0)],
            t,
            vec![
                DemoAlert {
                    id: "maint:rods".into(),
                    level: AlertLevel::Critical,
                },
                DemoAlert {
                    id: "custom".into(),
                    level: AlertLevel::Serious,
                },
            ],
        );
        assert_eq!(a.len(), 2);
        assert_eq!(a[0].id, "maint:rods");
        assert_eq!(a[0].level, AlertLevel::Critical);
        assert_eq!(a[0].origin, AlertOrigin::Demo);
        assert_eq!(a[1].origin, AlertOrigin::Demo);
    }
}
