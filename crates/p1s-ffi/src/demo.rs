//! The demo printer: a simulated P1S that runs inside the app, for trying
//! every screen without a printer.
//!
//! It is the same simulator the tests use (`p1s-mock`), listening on
//! 127.0.0.1 only. The app connects to it exactly as to a real printer:
//! MQTT over TLS for status and commands, FTPS for files, the port 6000
//! protocol for the camera. Nothing leaves the iPad.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use p1s_mock::{Fault, MockConfig, MockPrinter, DEMO_SERIAL};

use crate::{on_runtime, P1sError, PrinterSettings};

static DEMO: Mutex<Option<Arc<MockPrinter>>> = Mutex::new(None);

/// How fast the demo printer works.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DemoPace {
    /// Ten times real speed: the calibration cube takes about 2 minutes.
    Quick,
    /// Like a real printer: the calibration cube takes about 15 minutes.
    RealTime,
}

impl DemoPace {
    fn factor(self) -> f64 {
        match self {
            Self::Quick => 10.0,
            Self::RealTime => 1.0,
        }
    }
}

/// Things the demo printer can be made to do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DemoEvent {
    /// The AMS slot in use runs out: the print pauses. Resuming counts as a
    /// new spool loaded.
    FilamentRunout,
    /// The hotend can't hold its temperature: the print pauses.
    NozzleTemperatureFault,
    /// The heatbreak fan is too slow: the print pauses.
    HeatbreakFanFault,
    /// The printer drops off the network for 15 seconds and keeps printing.
    GoOffline,
    /// The running print finishes at once.
    FinishNow,
    /// The print turns to spaghetti. Only the camera shows it, as on a real
    /// printer: try the failure detection with it.
    Spaghetti,
    /// The part breaks loose and slides aside. Only the camera shows it.
    PartLoose,
}

/// Lasting conditions the demo printer can be put in, to try the alerts.
/// Each stays until turned off, and clears exactly as on a real printer:
/// the printer stops reporting it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum DemoCondition {
    /// The SD card is out.
    NoSdCard,
    /// The AMS reports its wettest humidity level.
    AmsWet,
    /// The AMS is one level from its wettest.
    AmsDamp,
    /// The hotend fan reports 0% while the nozzle is hot. Heat the nozzle
    /// to see it.
    HotendFanStopped,
    /// The printer reports a fatal error.
    FatalError,
}

/// Turn a demo condition on or off.
#[uniffi::export]
pub fn set_demo_condition(condition: DemoCondition, on: bool) -> Result<(), P1sError> {
    let m = current().ok_or_else(|| P1sError::NotConnected {
        message: "the demo printer isn't running".into(),
    })?;
    m.with_state(|s| match condition {
        DemoCondition::NoSdCard => s.sd_card = !on,
        DemoCondition::AmsWet => s.ams_humidity = if on { 1 } else { 4 },
        DemoCondition::AmsDamp => s.ams_humidity = if on { 2 } else { 4 },
        DemoCondition::HotendFanStopped => s.hotend_fan_stopped = on,
        DemoCondition::FatalError => s.fatal_error = on,
    });
    m.publish_now();
    Ok(())
}

/// The demo conditions that are on now, read from the demo printer itself,
/// so a screen that reopens shows what's really set.
#[uniffi::export]
pub fn demo_conditions() -> Vec<DemoCondition> {
    let Some(m) = current() else {
        return Vec::new();
    };
    let s = m.state();
    let mut on = Vec::new();
    if !s.sd_card {
        on.push(DemoCondition::NoSdCard);
    }
    match s.ams_humidity {
        1 => on.push(DemoCondition::AmsWet),
        2 => on.push(DemoCondition::AmsDamp),
        _ => {}
    }
    if s.hotend_fan_stopped {
        on.push(DemoCondition::HotendFanStopped);
    }
    if s.fatal_error {
        on.push(DemoCondition::FatalError);
    }
    on
}

/// Turn every demo condition off.
#[uniffi::export]
pub fn clear_demo_conditions() {
    if let Some(m) = current() {
        m.with_state(|s| {
            s.sd_card = true;
            s.ams_humidity = 4;
            s.hotend_fan_stopped = false;
            s.fatal_error = false;
        });
        m.publish_now();
    }
}

/// A sliced 3MF to try printing with.
#[derive(Debug, Clone, uniffi::Record)]
pub struct DemoSample {
    pub file_name: String,
    pub title: String,
    pub data: Vec<u8>,
}

/// Whether `serial` is the demo printer's.
#[uniffi::export]
pub fn is_demo_printer(serial: String) -> bool {
    serial.trim().eq_ignore_ascii_case(DEMO_SERIAL)
}

/// Whether the demo printer is running in this app.
#[uniffi::export]
pub fn demo_printer_running() -> bool {
    current().is_some()
}

fn current() -> Option<Arc<MockPrinter>> {
    DEMO.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Start the demo printer (or keep the running one) and return settings to
/// connect to it. Its two sample prints are already on its SD card.
#[uniffi::export(async_runtime = "tokio")]
pub async fn start_demo_printer(pace: DemoPace) -> Result<PrinterSettings, P1sError> {
    if let Some(m) = current() {
        m.set_pace(pace.factor());
        return Ok(settings(&m));
    }
    let m = on_runtime(async move {
        let printer = MockPrinter::start(MockConfig::demo(pace.factor())).await?;
        for s in p1s_mock::demo::samples() {
            printer.put_file(&s.file_name, s.bytes);
        }
        Ok::<_, p1s_mock::Error>(printer)
    })
    .await
    .map_err(|e| P1sError::Network {
        message: format!("the demo printer couldn't start: {e}"),
    })?;
    let m = Arc::new(m);
    let mut slot = DEMO.lock().unwrap_or_else(|e| e.into_inner());
    // Another call may have started one meanwhile; keep that one.
    let m = slot.get_or_insert(m).clone();
    Ok(settings(&m))
}

/// Stop the demo printer. Its SD card and state are lost.
#[uniffi::export]
pub fn stop_demo_printer() {
    let printer = DEMO.lock().unwrap_or_else(|e| e.into_inner()).take();
    if let Some(p) = printer {
        // Its servers stop when the last handle goes, on the runtime they run on.
        crate::RUNTIME.spawn(async move { drop(p) });
    }
}

#[uniffi::export]
pub fn set_demo_pace(pace: DemoPace) {
    if let Some(m) = current() {
        m.set_pace(pace.factor());
    }
}

/// Make the demo printer do something a real one does on its own.
#[uniffi::export]
pub fn trigger_demo_event(event: DemoEvent) -> Result<(), P1sError> {
    let m = current().ok_or_else(|| P1sError::NotConnected {
        message: "the demo printer isn't running".into(),
    })?;
    let refused = |e: p1s_mock::DemoRefusal| P1sError::Refused { message: e.to_string() };
    match event {
        DemoEvent::FilamentRunout => m.inject(Fault::FilamentRunout).map_err(refused),
        DemoEvent::NozzleTemperatureFault => m.inject(Fault::NozzleTemperature).map_err(refused),
        DemoEvent::HeatbreakFanFault => m.inject(Fault::HeatbreakFan).map_err(refused),
        DemoEvent::FinishNow => m.finish_now().map_err(refused),
        DemoEvent::Spaghetti => m.inject(Fault::Spaghetti).map_err(refused),
        DemoEvent::PartLoose => m.inject(Fault::PartLoose).map_err(refused),
        DemoEvent::GoOffline => {
            let _guard = crate::RUNTIME.enter();
            m.go_offline(Duration::from_secs(15));
            Ok(())
        }
    }
}

/// The demo's sample prints, to put in the library.
#[uniffi::export]
pub fn demo_sample_prints() -> Vec<DemoSample> {
    p1s_mock::demo::samples()
        .into_iter()
        .map(|s| DemoSample {
            file_name: s.file_name,
            title: s.title,
            data: s.bytes,
        })
        .collect()
}

/// Files for the app's UI tests: a sliced 3MF with a 600,000-triangle model.
#[uniffi::export]
pub fn ui_test_samples() -> Vec<DemoSample> {
    let s = p1s_mock::demo::stress_sample(600_000);
    vec![DemoSample {
        file_name: s.file_name,
        title: s.title,
        data: s.bytes,
    }]
}

fn settings(m: &MockPrinter) -> PrinterSettings {
    PrinterSettings {
        name: "Demo P1S".into(),
        host: "127.0.0.1".into(),
        serial: m.serial.clone(),
        access_code: m.access_code.clone(),
        cert_fingerprint: Some(m.fingerprint.clone()),
        mqtt_port: Some(m.mqtt_addr.port()),
        ftps_port: Some(m.ftps_addr.port()),
        camera_port: Some(m.camera_addr.port()),
    }
}
