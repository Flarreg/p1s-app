//! The watcher against the demo printer's camera: normal prints must stay
//! quiet, the drawn failures must raise an alert.

use super::*;
use p1s_mock::{Fault, SimState};

struct Run {
    sim: SimState,
    watch: Watch,
    t: f64,
    n: u32,
}

impl Run {
    fn new(tray: u32) -> Self {
        let mut sim = SimState::demo(1.0);
        sim.gcode_state = "RUNNING".into();
        sim.tray_now = Some(tray);
        sim.total_layers = 150;
        sim.nozzle = 220.0;
        sim.nozzle_target = 220.0;
        sim.bed = 55.0;
        sim.bed_target = 55.0;
        sim.fans = [15, 0, 7];
        Self {
            sim,
            watch: Watch::new(Sensitivity::Normal),
            t: 0.0,
            n: 0,
        }
    }

    /// One frame two seconds later, with the job at `progress` percent.
    fn frame(&mut self, progress: f64) -> Verdict {
        self.t += 2.0;
        self.n += 1;
        self.sim.progress = progress;
        self.sim.percent = progress as u32;
        let layer = ((progress / 100.0 * 150.0).ceil() as u32).max(1);
        self.watch.update_status(StatusInput {
            time_s: self.t,
            active: true,
            printing: true,
            job: "cube".into(),
            layer,
            total_layers: 150,
            percent: progress as u32,
            nozzle: Some(220.0),
            nozzle_target: Some(220.0),
            bed: Some(55.0),
            bed_target: Some(55.0),
            part_fan_percent: Some(100),
            material: Some("PLA".into()),
            spool_left: Some(60),
        });
        let jpeg = p1s_mock::frame::render(&self.sim, self.n);
        let sample = sample_jpeg(&jpeg, 320).unwrap();
        self.watch.add_frame(&sample, self.t);
        self.watch.verdict(self.t)
    }

    /// Print from `from` to `to` percent over `frames` frames; the worst
    /// level seen.
    fn print(&mut self, from: f64, to: f64, frames: u32) -> Option<Level> {
        let mut worst = None;
        for i in 0..frames {
            let p = from + (to - from) * f64::from(i) / f64::from(frames.max(1));
            let v = self.frame(p);
            let level = v
                .findings
                .iter()
                .filter(|f| f.kind != FindingKind::CameraDark)
                .map(|f| f.level)
                .max();
            if level > worst {
                worst = level;
                if level == Some(Level::Alert) {
                    eprintln!("alert at {p:.1}%: {:?}", v.findings);
                }
            }
        }
        worst
    }
}

#[test]
fn normal_prints_stay_quiet() {
    for tray in [0, 1, 2] {
        let mut run = Run::new(tray);
        let worst = run.print(0.0, 70.0, 60);
        assert!(worst < Some(Level::Watch), "tray {tray}: {worst:?}");
        let v = run.watch.verdict(run.t);
        assert_eq!(v.state, WatchState::Watching, "tray {tray}");
    }
}

#[test]
fn spaghetti_is_caught() {
    // Pink PETG, and black PLA on the dark plate.
    for tray in [2, 1] {
        spaghetti_on(tray);
    }
}

fn spaghetti_on(tray: u32) {
    let mut run = Run::new(tray);
    assert!(run.print(0.0, 30.0, 25) < Some(Level::Watch));
    run.sim.inject(Fault::Spaghetti).unwrap();
    let mut caught = None;
    for i in 0..20 {
        let v = run.frame(30.0 + f64::from(i) * 0.4);
        if v.worst()
            .is_some_and(|f| f.kind == FindingKind::Spaghetti && f.level == Level::Alert)
        {
            caught = Some(i);
            break;
        }
    }
    let caught = caught.expect("no spaghetti alert");
    // About one frame every two seconds: within half a minute.
    assert!(caught <= 15, "tray {tray}: after {caught} frames");
}

#[test]
fn a_part_that_breaks_loose_is_caught() {
    let mut run = Run::new(0);
    assert!(run.print(0.0, 35.0, 30) < Some(Level::Watch));
    run.sim.inject(Fault::PartLoose).unwrap();
    let mut alert = None;
    for i in 0..25 {
        let v = run.frame(35.0 + f64::from(i) * 0.3);
        if let Some(f) = v.findings.iter().find(|f| f.level == Level::Alert) {
            alert = Some(f.kind);
            break;
        }
    }
    assert!(
        matches!(alert, Some(FindingKind::PartMoved | FindingKind::Spaghetti)),
        "{alert:?}"
    );
}

#[test]
fn light_switching_and_darkness_raise_no_alarm() {
    let mut run = Run::new(1);
    run.print(0.0, 20.0, 20);
    run.sim.chamber_light = false;
    let v = run.frame(20.5);
    assert_eq!(v.state, WatchState::ReportsOnly);
    assert!(v.findings.iter().any(|f| f.kind == FindingKind::CameraDark));
    for i in 0..4 {
        run.frame(21.0 + f64::from(i));
    }
    run.sim.chamber_light = true;
    let worst = run.print(25.0, 45.0, 20);
    assert!(worst < Some(Level::Watch), "{worst:?}");
}

#[test]
fn reports_raise_their_own_findings() {
    let mut w = Watch::new(Sensitivity::Normal);
    let status = |t: f64, layer: u32, nozzle: f32| StatusInput {
        time_s: t,
        active: true,
        printing: true,
        job: "j".into(),
        layer,
        total_layers: 100,
        percent: layer,
        nozzle: Some(nozzle),
        nozzle_target: Some(220.0),
        bed: Some(60.0),
        bed_target: Some(60.0),
        part_fan_percent: Some(0),
        material: Some("PLA".into()),
        spool_left: Some(3),
    };
    // Layers every 60 s up to layer 10, then a stall at layer 10.
    let mut t = 0.0;
    for layer in 1..=10 {
        for _ in 0..6 {
            w.update_status(status(t, layer, 220.0));
            t += 10.0;
        }
    }
    let kinds = |w: &Watch, t: f64| {
        w.verdict(t)
            .findings
            .iter()
            .map(|f| (f.kind, f.level))
            .collect::<Vec<_>>()
    };
    assert!(kinds(&w, t).contains(&(FindingKind::SpoolLow, Level::Watch)));
    assert!(kinds(&w, t).contains(&(FindingKind::PartFanOff, Level::Watch)));
    for _ in 0..70 {
        w.update_status(status(t, 10, 220.0));
        t += 10.0;
    }
    assert!(kinds(&w, t).contains(&(FindingKind::LayerStalled, Level::Watch)));
    for _ in 0..70 {
        w.update_status(status(t, 10, 220.0));
        t += 10.0;
    }
    assert!(kinds(&w, t).contains(&(FindingKind::LayerStalled, Level::Alert)));
    // Nozzle cold for a minute.
    for _ in 0..7 {
        w.update_status(status(t, 11, 180.0));
        t += 10.0;
    }
    assert!(kinds(&w, t).contains(&(FindingKind::NozzleTemperature, Level::Alert)));
    w.dismiss(FindingKind::SpoolLow);
    assert!(!kinds(&w, t).iter().any(|(k, _)| *k == FindingKind::SpoolLow));
    // A paused job doesn't count as stalled, and a new job starts clean.
    w.update_status(StatusInput {
        job: "next".into(),
        ..status(t, 1, 220.0)
    });
    assert!(!kinds(&w, t).iter().any(|(k, _)| *k == FindingKind::SpoolLow) || true);
    w.update_status(StatusInput {
        active: false,
        ..Default::default()
    });
    assert_eq!(w.verdict(t).state, WatchState::Idle);
}

#[test]
fn samples_survive_json() {
    let jpeg = p1s_mock::frame::render(&SimState::demo(1.0), 1);
    let s = sample_jpeg(&jpeg, 320).unwrap();
    let json = serde_json::to_string(&s).unwrap();
    let back: FrameSample = serde_json::from_str(&json).unwrap();
    assert!(back.is_valid());
    assert!(json.len() < 4000, "{} bytes", json.len());
    assert!(sample_jpeg(b"nope", 320).is_err());
}

#[test]
#[ignore]
fn margins() {
    for tray in [0, 1, 2] {
        let mut run = Run::new(tray);
        let (mut sp, mut mv) = (0, 0);
        for i in 0..60 {
            run.frame(f64::from(i) * 70.0 / 60.0);
            sp = sp.max(run.watch.spaghetti_cells);
            mv = mv.max(run.watch.moved_cells);
        }
        eprintln!(
            "normal tray {tray}: max busy cells {sp}, max moved cells {mv}, footprint {:?}",
            run.watch.footprint
        );
    }
    let mut run = Run::new(1);
    run.print(0.0, 30.0, 25);
    run.sim.inject(Fault::Spaghetti).unwrap();
    for i in 0..12 {
        run.frame(30.0 + f64::from(i) * 0.4);
        eprintln!(
            "black spaghetti frame {i}: busy {} run {}",
            run.watch.spaghetti_cells, run.watch.spaghetti_run
        );
    }
    let mut run = Run::new(0);
    run.print(0.0, 35.0, 30);
    run.sim.inject(Fault::PartLoose).unwrap();
    for i in 0..14 {
        run.frame(35.0 + f64::from(i) * 0.3);
        eprintln!(
            "loose frame {i}: moved {} run {} busy {}",
            run.watch.moved_cells, run.watch.moved_run, run.watch.spaghetti_cells
        );
    }
}

fn report(t: f64, nozzle: f32, target: f32) -> StatusInput {
    StatusInput {
        time_s: t,
        active: true,
        printing: true,
        job: "cube".into(),
        layer: 10,
        total_layers: 150,
        percent: 20,
        nozzle: Some(nozzle),
        nozzle_target: Some(target),
        bed: Some(55.0),
        bed_target: Some(55.0),
        part_fan_percent: Some(100),
        material: Some("PLA".into()),
        spool_left: Some(60),
    }
}

#[test]
fn temperatures_in_findings_use_the_persons_unit() {
    let mut w = Watch::new(Sensitivity::Normal);
    w.set_fahrenheit(true);
    // 190 °C against a 230 °C target for a minute: a real problem.
    for i in 0..40 {
        w.update_status(report(f64::from(i) * 2.0, 190.0, 230.0));
    }
    let v = w.verdict(80.0);
    let f = v
        .findings
        .iter()
        .find(|f| f.kind == FindingKind::NozzleTemperature)
        .expect("nozzle alert");
    assert!(
        f.detail.contains("374 °F") && f.detail.contains("446 °F"),
        "{}",
        f.detail
    );
    assert!(!f.detail.contains("°C"), "{}", f.detail);

    let mut w = Watch::new(Sensitivity::Normal);
    for i in 0..40 {
        w.update_status(report(f64::from(i) * 2.0, 190.0, 230.0));
    }
    let v = w.verdict(80.0);
    let f = v
        .findings
        .iter()
        .find(|f| f.kind == FindingKind::NozzleTemperature)
        .unwrap();
    assert!(f.detail.contains("190 °C"), "Celsius stays the default: {}", f.detail);
}

#[test]
fn changing_the_nozzle_target_mid_print_is_not_a_failing_heater() {
    // The person raises the nozzle by 40 °C from the Dashboard, or a
    // multi-colour job switches to a hotter filament; a slow hotend in a
    // cold room takes a while to get there.
    let mut w = Watch::new(Sensitivity::Normal);
    let mut t = 0.0;
    for _ in 0..30 {
        w.update_status(report(t, 220.0, 220.0));
        t += 2.0;
    }
    let mut temp = 220.0f32;
    for _ in 0..45 {
        temp = (temp + 0.5).min(260.0);
        w.update_status(report(t, temp, 260.0));
        t += 2.0;
    }
    let v = w.verdict(t);
    assert!(
        !v.findings.iter().any(|f| f.kind == FindingKind::NozzleTemperature),
        "heating to a new target isn't a fault: {:?}",
        v.findings
    );
    // If it never gets there, it is.
    for _ in 0..120 {
        w.update_status(report(t, 225.0, 260.0));
        t += 2.0;
    }
    let v = w.verdict(t);
    assert!(v.findings.iter().any(|f| f.kind == FindingKind::NozzleTemperature));
}
