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
    /// What fixes it, in one line (the print gate's short form).
    pub fix: String,
    /// The fix as numbered steps, one act each, naming the part or button.
    pub steps: Vec<String>,
    /// What the person sees once it's fixed.
    pub fixed_when: String,
    /// The screen in the app where the fix starts, for a button there.
    pub go_to: Option<AlertPlace>,
    /// Small print under the steps, such as the printer's fault code.
    pub code_note: String,
}

/// A screen in the app a fix can start on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum AlertPlace {
    Controls,
    Device,
    Maintenance,
    SdCard,
    Settings,
}

impl IssueAlert {
    /// The fix as steps, what fixed looks like, and where to start.
    fn steps(mut self, steps: &[&str], fixed_when: &str, go_to: Option<AlertPlace>) -> Self {
        self.steps = steps.iter().map(|s| s.to_string()).collect();
        self.fixed_when = fixed_when.into();
        self.go_to = go_to;
        self
    }
}

/// An HMS code as Bambu's help site searches for it: `0300-0100-0001-0001`.
fn hms_search(code: &str) -> String {
    code.replace('_', "-")
}

/// What Bambu's own page for a code says is wrong, and its fix, in our
/// words. Only codes whose page was read and that page (or the P1 guide it
/// points to) gives steps for; checked Dec 24, 2026 against
/// wiki.bambulab.com/en/x1/troubleshooting/hmscode/<code>, which Bambu
/// says covers the P1 series too. Steps the person can't do safely at home
/// (mains wiring, soldering) are left to Bambu's support, and the steps
/// say so.
fn hms_known(code: &str) -> Option<(&'static str, &'static [&'static str])> {
    // Power off and unplug, and let it cool: every hardware step starts
    // there, as Bambu's pages do.
    Some(match code {
        // "The heatbed temperature is abnormal; the heater may be short
        // circuit / open circuit, or the thermal switch may be open." The
        // code pages give no steps; Bambu's P1 guide for a bed that won't
        // heat covers the checks.
        "0300_0100_0001_0001" | "0300_0100_0001_0002" => (
            "The bed's heater reads as shorted or broken, so the printer can't heat the bed safely.",
            &[
                "Turn the bed heater off with the Bed off button, and stop the print if one is running.",
                "Switch the printer off at the power switch on its back and unplug it. The bed runs on mains power.",
                "Take off the back panel and check the bed's power cable and the cable from the mainboard to the power board are pushed fully in.",
                "Plug in and switch on. If the fault comes back, the bed or its power board needs checking or replacing: contact Bambu Lab support before printing again.",
            ],
        ),
        // "The heatbed temperature is abnormal; the sensor may have a short
        // circuit." The page only says to power off first.
        "0300_0100_0001_0006" => (
            "The bed's temperature sensor reads as shorted, so the printer can't tell how hot the bed is.",
            &[
                "Turn the bed heater off with the Bed off button, and stop the print if one is running.",
                "Switch the printer off at the power switch on its back and unplug it. The bed runs on mains power.",
                "Contact Bambu Lab support with this code. Don't print until it's fixed: the bed could overheat with nothing to stop it.",
            ],
        ),
        // "The nozzle temperature is abnormal, the heater may be short
        // circuit."
        "0300_0200_0001_0001" => (
            "The nozzle's heater reads as shorted.",
            &[
                "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running.",
                "Switch the printer off and unplug it. Let the nozzle cool for 10 minutes.",
                "Take off the toolhead's front cover and look at the heater's two wires: the plastic on them shouldn't be torn, and they shouldn't touch.",
                "Check the heater's plug sits square in its socket.",
                "Plug in and switch on. If the fault comes back, the heater needs replacing: contact Bambu Lab support.",
            ],
        ),
        // "The nozzle temperature is abnormal, the heater is over
        // temperature."
        "0300_0200_0001_0003" => (
            "The nozzle got hotter than it should.",
            &[
                "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running.",
                "Let the nozzle cool, then switch the printer off and unplug it.",
                "Check the silicone sock on the hotend is on properly and not torn. Replace it if it is.",
                "Take off the toolhead's front cover and unplug and replug the 10-pin plug, checking it for burn marks.",
                "If the fault comes back, the heater, its sensor or the toolhead board needs replacing: contact Bambu Lab support.",
            ],
        ),
        // "The nozzle temperature is abnormal, the sensor may be open
        // circuit."
        "0300_0200_0001_0007" => (
            "The nozzle's temperature sensor reads as disconnected, so the printer can't tell how hot the nozzle is.",
            &[
                "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running.",
                "Let the nozzle cool, then switch the printer off and unplug it.",
                "Take off the toolhead's front cover and unplug and replug the sensor's cable.",
                "Unplug and replug the 10-pin plug on the toolhead board, checking it for burn marks.",
                "Plug in and switch on. If the fault comes back, the sensor or its wire is broken: contact Bambu Lab support.",
            ],
        ),
        // "The speed of the hotend fan is too slow or stopped."
        "0300_0300_0001_0001" => (
            "The hotend fan is too slow or stopped, so heat can creep up and jam the hotend.",
            &[
                "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running. The fan stops by itself below 50 °C (122 °F).",
                "Take off the toolhead's front cover and spin the fan with a pen or screwdriver, never a finger. Take out any filament caught in it.",
                "Unplug the fan's small 4-pin plug and push it back in firmly.",
                "Unplug and replug the 10-pin plug on the toolhead board.",
                "Heat the nozzle to 51 °C (124 °F) and check that the fan spins and the fault clears. If not, the fan or the toolhead board needs replacing: contact Bambu Lab support.",
            ],
        ),
        _ => return None,
    })
}

/// An HMS code as Bambu's help site searches for it: `0300-0100-0001-0001`.
fn hms_code_note(code: &str) -> String {
    format!("Printer code {}", hms_search(code))
}

/// Steps for a fault the printer reports. Codes Bambu documents get their
/// own steps; any other code gets the safe moves for its part, all things
/// the warning's own controls or the person can do now, and its code in
/// small print.
fn hms_steps(code: &str, level: AlertLevel) -> (Vec<String>, String, Option<AlertPlace>) {
    let fixed = "The printer stops reporting the fault, and this warning closes by itself.".to_string();
    if let Some((_, steps)) = hms_known(code) {
        return (steps.iter().map(|s| s.to_string()).collect(), fixed, None);
    }
    let mut parts = code.split('_');
    let (m, g) = (parts.next().unwrap_or(""), parts.next().unwrap_or(""));
    let critical = level == AlertLevel::Critical;
    let steps: Vec<String> = match (m, g.get(..2).unwrap_or("")) {
        ("0300", "01") => vec![
            "Turn the bed heater off with the Bed off button, and stop the print if one is running.".into(),
            "Switch the printer off at the power switch on its back and unplug it. The bed runs on mains power.".into(),
            "Check the bed's power cable at the back is pushed fully in, then switch on again.".into(),
            "If the fault comes back, contact Bambu Lab support with the code below. Don't print until it's fixed.".into(),
        ],
        ("0300", "02") => vec![
            "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running.".into(),
            "Let the nozzle cool, then switch the printer off and unplug it.".into(),
            "Take off the toolhead's front cover and check the heater and sensor plugs sit square in their sockets.".into(),
            "If the fault comes back, contact Bambu Lab support with the code below.".into(),
        ],
        ("0300", "03") | ("0300", "04") => vec![
            "Turn the nozzle heater off with the Nozzle off button, and stop the print if one is running.".into(),
            "Take off the toolhead's front cover and spin the fans with a pen or screwdriver, never a finger. Take out any filament caught in them.".into(),
            "Push each fan's plug back in firmly, then switch on again.".into(),
            "If the fault comes back, contact Bambu Lab support with the code below.".into(),
        ],
        _ => vec![
            if critical {
                "Stop the print with the Stop print button, and turn both heaters off.".into()
            } else {
                "Finish or pause what's printing.".into()
            },
            "Switch the printer off with the power switch on its back, wait a minute, and switch it on again.".into(),
            "If the fault comes back, contact Bambu Lab support with the code below. Don't print until they say it's safe.".into(),
        ],
    };
    (steps, fixed, if critical { None } else { Some(AlertPlace::Controls) })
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
        steps: Vec::new(),
        fixed_when: String::new(),
        go_to: None,
        code_note: String::new(),
    }
}

/// "MQTT command verification failed": the printer turned down a command
/// it couldn't verify, which on LAN means Developer Mode is off or hasn't
/// taken effect yet.
const DEVELOPER_MODE_CODE: &str = "0500_0500_0001_0007";

fn developer_mode_alert(code: &str) -> IssueAlert {
    let mut a = alert(
        &format!("hms:{code}"),
        AlertLevel::Serious,
        AlertOrigin::Printer,
        "The printer is turning down commands",
        "Developer Mode is off, or it was turned on and the printer hasn't been restarted since. The printer still sends its status, but ignores commands like print, pause and heat from this app.",
        "Prints you start won't begin, and pause, stop and temperature changes won't happen.",
        "Turn on Developer Mode on the printer and restart it.",
    )
    .steps(
        &[
            "On the printer's screen, open Settings, then WLAN, and check LAN Only Mode is on.",
            "Scroll down to Developer Mode and turn it on. It only shows once LAN Only Mode is on.",
            "Switch the printer off and on again with the switch on its back. Developer Mode doesn't apply until it restarts.",
            "Read the access code on that WLAN page again. It changes whenever LAN Only Mode or Developer Mode is switched, so enter the new one in Settings, Printer connection.",
        ],
        "Commands from the app work again, and this warning closes by itself.",
        Some(AlertPlace::Settings),
    );
    a.code_note = hms_code_note(code);
    a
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
        ("0500", _) => ("Printer system problem", "the printer's system"),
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
            // Developer Mode off (or on but not yet restarted): the printer
            // marks it fatal, but nothing is at risk. It only turns down
            // commands, so say that and how to fix it rather than call it a
            // mainboard fault and hold printing behind the critical gate.
            if a.code == DEVELOPER_MODE_CODE {
                out.push(developer_mode_alert(&a.code));
                continue;
            }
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
                // What Bambu's page says, in plain words, when it has one;
                // the code itself goes in the small print.
                &hms_known(&a.code).map_or_else(
                    || format!("The printer found a problem with {part}."),
                    |(why, _)| why.to_string(),
                ),
                &match level {
                    // The 0500 module is the printer's system (storage,
                    // network, files), not a part that can burn out.
                    Critical if a.code.starts_with("0500") => {
                        "The printer won't print until this is sorted out.".to_string()
                    }
                    Critical => {
                        format!("Printing now can severely damage {part}.")
                    }
                    Serious => format!("The print is likely to fail or come out wrong. The printer points at {part}."),
                    Minor => format!("A warning about {part}. Printing is usually fine."),
                },
                // The code is already in the line above; saying it twice
                // only made the card longer.
                "Turn the heaters off, then follow the steps on the warning.",
            ));
            let (steps, fixed, place) = hms_steps(&a.code, level);
            if let Some(last) = out.last_mut() {
                last.steps = steps;
                last.fixed_when = fixed;
                last.go_to = place;
                last.code_note = hms_code_note(&a.code);
            }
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
                    "Without that fan, heat climbs up into the heatbreak: filament melts where it shouldn't and jams the hotend solid, and the plastic parts of the toolhead can soften and warp. A hotend ruined this way has to be replaced.",
                    "Let the nozzle cool, then check the fan for a loose plug or a string of filament.",
                ).steps(
                    &[
                        "Turn the nozzle heater off: Controls, Nozzle, Turn off.",
                        "Wait until the nozzle is below 50 °C (122 °F).",
                        "Pull off the toolhead's front cover and spin the fan with a pen or screwdriver, never a finger. Take out any filament caught in it.",
                        "Unplug the fan's small 4-pin plug and push it back in firmly.",
                        "Heat the nozzle to 51 °C (124 °F) and check that the fan starts.",
                    ],
                    "The Device screen shows the hotend fan above 0% while the nozzle is hot, and this warning closes by itself.",
                    Some(AlertPlace::Controls),
                ));
            }
        }

        if s.sd_card == Some(false) {
            out.push(
                alert(
                    "sd:missing",
                    Serious,
                    Printer,
                    "No SD card in the printer",
                    "The printer says there's no card. Files sent from the app are stored on it before printing.",
                    "The print can't start without a card.",
                    "Put the card back in the slot on the front of the printer.",
                )
                .steps(
                    &[
                        "Find the microSD slot on the front of the printer, next to the screen.",
                        "Push the card in until it clicks.",
                    ],
                    "The SD card screen in the app lists the card's files, and this warning closes by itself.",
                    Some(AlertPlace::SdCard),
                ),
            );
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
                ).steps(
                    &[
                        "Open the AMS lid and take out the desiccant packs inside.",
                        "Put in fresh or dried desiccant.",
                        "Dry damp filament in a filament dryer before printing with it.",
                        "Close the lid firmly so the seal holds.",
                    ],
                    "Within a few hours the AMS humidity reading drops, and this warning closes by itself.",
                    Some(AlertPlace::Device),
                )),
                Some(2) => out.push(alert(
                    &format!("ams:{}:humidity", unit.index),
                    Minor,
                    Printer,
                    &format!("AMS {} is getting damp", unit.index + 1),
                    "The AMS humidity is one step from its wettest level.",
                    "Some stringing on moisture-sensitive filament.",
                    "Swap the desiccant soon.",
                ).steps(
                    &[
                        "Open the AMS lid and take out the desiccant packs inside.",
                        "Put in fresh or dried desiccant, then close the lid firmly.",
                    ],
                    "The AMS humidity reading drops, and this note goes away.",
                    Some(AlertPlace::Device),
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
            out.push(
                alert(
                    "filament:low",
                    Minor,
                    Printer,
                    "Loaded spool is nearly empty",
                    &format!("The AMS estimates {pct}% left on the spool that's loaded."),
                    "A long print may run out part way.",
                    "Load a fuller spool, or turn on switching to a matching spool.",
                )
                .steps(
                    &[
                        "Put a fuller spool of the same filament in another AMS slot.",
                        "Turn on AMS auto refill in the printer's settings, so it switches when this one runs out.",
                    ],
                    "The loaded spool shows more than 10% left, or another slot holds the same filament.",
                    Some(AlertPlace::Device),
                ),
            );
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
        ).steps(
            &[
                "Open Maintenance and tap this job to see how to do it.",
                "Do the job on the printer.",
                "Tap Mark as done.",
            ],
            "The job shows its next due time in Maintenance, and this warning closes.",
            Some(AlertPlace::Maintenance),
        ));
    }

    for d in &demo {
        if let Some(existing) = out.iter_mut().find(|a| a.id == d.id) {
            existing.level = d.level;
            existing.origin = Demo;
        } else {
            out.push(
                alert(
                    &d.id,
                    d.level,
                    Demo,
                    &format!("Test alert: {}", d.id),
                    "Raised from the demo printer's options so you can see how alerts behave.",
                    "Nothing real. This is a test.",
                    "Clear it in the demo printer's options.",
                )
                .steps(
                    &[
                        "Open Settings, then the demo printer's options.",
                        "Turn the test alert off.",
                    ],
                    "The test alert is gone.",
                    Some(AlertPlace::Settings),
                ),
            );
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
        out.push(
            alert(
                &format!("spool:{}", s.tray),
                level,
                AlertOrigin::SpoolTracker,
                &title,
                &format!("About {left:.0} g left, by this app's count of what's been printed."),
                risk,
                "Load a new roll, or fix the count in Settings, Filament and cost.",
            )
            .steps(
                &[
                    "Load a new roll in this slot.",
                    "Or, if the count is wrong, open Settings, Filament and cost, and correct it.",
                ],
                "The app's count shows more than your low mark, and this note goes away.",
                Some(AlertPlace::Settings),
            ),
        );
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

#[cfg(test)]
mod step_tests {
    use super::*;

    #[test]
    fn every_alert_says_how_to_fix_it_step_by_step() {
        let t = default_alert_thresholds();
        let maint = vec![MaintenanceDue {
            id: "rods".into(),
            title: "Clean and oil the rods".into(),
            why: "Because.".into(),
            interval_hours: 100.0,
            hours_left: -150.0,
        }];
        let demo = vec![DemoAlert {
            id: "made-up".into(),
            level: AlertLevel::Critical,
        }];
        let spools = vec![SpoolLevel {
            tray: 1,
            label: "Slot 2".into(),
            grams_left: 5.0,
            low_grams: 100.0,
        }];
        let mut all = evaluate_alerts(None, maint, t, demo);
        all.extend(spool_alerts(spools));
        for code in [
            "0300_0100_0001_0001",
            "0300_0100_0001_0006",
            "0300_0200_0001_0001",
            "0300_0200_0001_0003",
            "0300_0200_0001_0007",
            "0300_0300_0001_0001",
            "0300_0100_0001_0009",
            "0500_0300_0001_0002",
        ] {
            let (steps, fixed, _) = hms_steps(code, AlertLevel::Critical);
            assert!(steps.len() >= 3, "{code}");
            // No step sends the person off to look the fix up.
            assert!(steps.iter().all(|s| !s.to_lowercase().contains("look up")), "{code}");
            assert!(!fixed.is_empty());
        }
        assert!(hms_known("0300_0200_0001_0007").is_some());
        assert!(
            hms_known("0300_0100_0001_0009").is_none(),
            "no invented steps for an unread page"
        );
        assert_eq!(hms_code_note("0300_0200_0001_0007"), "Printer code 0300-0200-0001-0007");
        assert!(all.len() >= 3);
        for a in &all {
            assert!(a.steps.len() >= 2, "{}", a.id);
            assert!(!a.fixed_when.is_empty(), "{}", a.id);
            assert!(a.steps.iter().all(|s| s.ends_with('.')), "{}", a.id);
        }
        let m = all.iter().find(|a| a.id == "maint:rods").unwrap();
        assert_eq!(m.go_to, Some(AlertPlace::Maintenance));
    }
}

#[cfg(test)]
mod developer_mode_tests {
    use super::*;

    fn with_hms(attr: u32, code: u32) -> StatusSnapshot {
        let v = serde_json::json!({"gcode_state": "IDLE", "hms": [{"attr": attr, "code": code}]});
        StatusSnapshot::from_status(&bambu_proto::PrinterStatus::from_value(&v))
    }

    #[test]
    fn developer_mode_off_says_so_and_doesnt_hold_printing() {
        let s = with_hms(0x0500_0500, 0x0001_0007);
        assert_eq!(s.alerts[0].code, DEVELOPER_MODE_CODE);
        let a = evaluate_alerts(Some(s), vec![], default_alert_thresholds(), vec![]);
        assert_eq!(a.len(), 1);
        assert_eq!(a[0].level, AlertLevel::Serious);
        assert!(a[0].why.contains("Developer Mode"));
        assert!(a[0]
            .steps
            .iter()
            .any(|x| x.contains("restart") || x.contains("off and on")));
        assert!(!matches!(print_gate(a), PrintGate::Critical { .. }));
    }

    #[test]
    fn system_codes_dont_claim_damage() {
        let s = with_hms(0x0500_0300, 0x0001_000A);
        let a = evaluate_alerts(Some(s), vec![], default_alert_thresholds(), vec![]);
        assert_eq!(a[0].title, "Printer system problem");
        assert!(!a[0].risk.contains("damage"), "{}", a[0].risk);
    }
}
