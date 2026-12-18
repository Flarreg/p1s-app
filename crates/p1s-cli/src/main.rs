//! `p1s`: control a Bambu Lab P1S from the terminal.
//!
//! Save the printer once with `p1s setup`, then use `p1s status`, `p1s print`,
//! `p1s pause` and friends. Every command also accepts `--host`, `--serial`
//! and `--code` (or `P1S_HOST`, `P1S_SERIAL`, `P1S_CODE`) to skip the saved file.

use std::io::{IsTerminal, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;

use clap::{Args, Parser, Subcommand, ValueEnum};
use indicatif::{ProgressBar, ProgressStyle};
use p1s_core::{
    Command, Connection, Fan, GcodeState, Light, Outcome, PrintOptions, Printer, PrinterInfo, PrinterStatus, SpeedLevel,
};

const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Parser)]
#[command(name = "p1s", version, about = "Control a Bambu Lab P1S on your local network")]
struct Cli {
    #[command(flatten)]
    conn: ConnArgs,
    /// Show protocol details (repeat for more).
    #[arg(short, long, action = clap::ArgAction::Count, global = true)]
    verbose: u8,
    #[command(subcommand)]
    cmd: Cmd,
}

#[derive(Args, Clone)]
struct ConnArgs {
    /// Printer IP address.
    #[arg(long, env = "P1S_HOST", global = true)]
    host: Option<String>,
    /// Printer serial number.
    #[arg(long, env = "P1S_SERIAL", global = true)]
    serial: Option<String>,
    /// 8-character access code from the printer screen.
    #[arg(long, env = "P1S_CODE", global = true, hide_env_values = true)]
    code: Option<String>,
    /// Use a different saved-printer file.
    #[arg(long, env = "P1S_CONFIG", global = true)]
    config: Option<PathBuf>,
    /// Non-standard MQTT port (for the simulator).
    #[arg(long, global = true, hide = true)]
    mqtt_port: Option<u16>,
    #[arg(long, global = true, hide = true)]
    ftps_port: Option<u16>,
    #[arg(long, global = true, hide = true)]
    camera_port: Option<u16>,
}

#[derive(Subcommand)]
enum Cmd {
    /// Test the connection and save the printer for next time.
    Setup {
        #[arg(long, default_value = "P1S")]
        name: String,
    },
    /// Show the printer's state.
    Status {
        /// Keep updating until Ctrl+C.
        #[arg(short, long)]
        watch: bool,
        /// Print the merged raw JSON instead.
        #[arg(long)]
        json: bool,
    },
    /// Pause the current print.
    Pause,
    /// Resume a paused print.
    Resume,
    /// Stop (cancel) the current print.
    Stop {
        /// Don't ask for confirmation.
        #[arg(short, long)]
        yes: bool,
    },
    /// Set a temperature target in °C (0 turns the heater off).
    Temp { heater: Heater, celsius: u16 },
    /// Set a fan speed in percent.
    Fan { fan: FanArg, percent: u8 },
    /// Turn the chamber light on or off.
    Light { state: OnOff },
    /// Change the print speed profile.
    Speed { level: SpeedArg },
    /// Home all axes.
    Home,
    /// Send raw G-code (careful: runs as given).
    Gcode { line: String },
    /// List files on the SD card.
    Files,
    /// Upload a file to the SD card without printing it.
    Upload {
        file: PathBuf,
        /// Name on the SD card (defaults to the file name).
        #[arg(long = "as")]
        remote: Option<String>,
    },
    /// Delete a file from the SD card.
    Delete {
        name: String,
        #[arg(short, long)]
        yes: bool,
    },
    /// Upload a sliced 3MF and start printing it.
    Print(PrintArgs),
    /// Save one camera frame as a JPEG.
    Snapshot {
        #[arg(default_value = "p1s-snapshot.jpg")]
        out: PathBuf,
    },
    /// Show firmware and module versions.
    Info,
    /// Forget the saved printer certificate (after replacing or resetting the printer).
    ForgetCertificate,
}

#[derive(Args)]
struct PrintArgs {
    file: PathBuf,
    /// Plate number in the 3MF (default: first sliced plate).
    #[arg(long)]
    plate: Option<u32>,
    /// Print from the external spool instead of the AMS.
    #[arg(long)]
    no_ams: bool,
    /// AMS trays to use, one per filament, e.g. `0,2` (overrides automatic matching).
    #[arg(long, value_delimiter = ',')]
    trays: Vec<i32>,
    #[arg(long)]
    timelapse: bool,
    /// Skip automatic bed leveling.
    #[arg(long)]
    no_leveling: bool,
    /// Skip flow calibration.
    #[arg(long)]
    no_flow_calibration: bool,
    /// Don't ask for confirmation.
    #[arg(short, long)]
    yes: bool,
}

#[derive(Clone, Copy, ValueEnum)]
enum Heater {
    Nozzle,
    Bed,
}

#[derive(Clone, Copy, ValueEnum)]
enum FanArg {
    Part,
    Aux,
    Chamber,
}

#[derive(Clone, Copy, ValueEnum)]
enum OnOff {
    On,
    Off,
}

#[derive(Clone, Copy, ValueEnum)]
enum SpeedArg {
    Silent,
    Standard,
    Sport,
    Ludicrous,
}

type CliResult = Result<(), String>;

#[tokio::main]
async fn main() -> ExitCode {
    let cli = Cli::parse();
    let filter = match cli.verbose {
        0 => "warn",
        1 => "info",
        2 => "debug",
        _ => "trace",
    };
    tracing_subscriber::fmt()
        .with_env_filter(filter)
        .with_writer(std::io::stderr)
        .init();
    match run(cli).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

fn config_path(args: &ConnArgs) -> PathBuf {
    args.config.clone().unwrap_or_else(|| {
        dirs::config_dir()
            .unwrap_or_else(|| PathBuf::from("."))
            .join("p1s")
            .join("printer.json")
    })
}

fn load_saved(path: &Path) -> Option<PrinterInfo> {
    serde_json::from_slice(&std::fs::read(path).ok()?).ok()
}

fn save(path: &Path, info: &PrinterInfo) -> CliResult {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir).map_err(|e| format!("can't create {}: {e}", dir.display()))?;
    }
    let json = serde_json::to_vec_pretty(info).expect("serializes");
    write_private(path, &json).map_err(|e| format!("can't save {}: {e}", path.display()))
}

/// The file holds the access code, so keep it readable by this user only.
fn write_private(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    opts.open(path)?.write_all(bytes)
}

/// Saved printer, overridden by any flags given.
fn resolve(args: &ConnArgs) -> Result<PrinterInfo, String> {
    let saved = load_saved(&config_path(args));
    let mut info = match (&saved, &args.host, &args.serial, &args.code) {
        (_, Some(h), Some(s), Some(c)) => {
            let mut i = PrinterInfo::new("P1S", h, s, c);
            // Keep the saved pin when the flags describe the same printer.
            if let Some(sv) = saved.as_ref().filter(|sv| sv.serial == *s) {
                i.cert_fingerprint = sv.cert_fingerprint.clone();
            }
            i
        }
        (Some(sv), h, s, c) => {
            let mut i = sv.clone();
            if let Some(h) = h {
                i.host = h.clone();
            }
            if let Some(s) = s {
                i.serial = s.clone();
            }
            if let Some(c) = c {
                i.access_code = c.clone();
            }
            i
        }
        (None, ..) => {
            return Err(
                "no printer saved yet. Run: p1s setup --host <IP> --serial <SERIAL> --code <ACCESS CODE>\n\
                 (all three are on the printer screen; see the README for LAN Only and Developer Mode)"
                    .into(),
            )
        }
    };
    if let Some(p) = args.mqtt_port {
        info.mqtt_port = p;
    }
    if let Some(p) = args.ftps_port {
        info.ftps_port = p;
    }
    if let Some(p) = args.camera_port {
        info.camera_port = p;
    }
    Ok(info)
}

async fn connect(info: PrinterInfo) -> Result<Printer, String> {
    let printer = Printer::connect(info).map_err(|e| e.to_string())?;
    match printer.wait_connected(CONNECT_TIMEOUT).await {
        Ok(()) => {}
        Err(Connection::Failed(reason)) => return Err(reason.to_string()),
        Err(Connection::Reconnecting { reason, .. }) => return Err(format!("can't reach the printer: {reason}")),
        Err(other) => return Err(format!("can't reach the printer ({other:?})")),
    }
    printer
        .wait_for_status(CONNECT_TIMEOUT)
        .await
        .ok_or("connected, but the printer sent no status; is Developer Mode on?")?;
    Ok(printer)
}

/// Record the certificate the first time it's seen.
fn persist_pin(args: &ConnArgs, printer: &Printer) {
    let path = config_path(args);
    if let Some(mut saved) = load_saved(&path) {
        let fp = printer.info().cert_fingerprint;
        if saved.serial == printer.info().serial && saved.cert_fingerprint.is_none() && fp.is_some() {
            saved.cert_fingerprint = fp;
            let _ = save(&path, &saved);
        }
    }
}

async fn run(cli: Cli) -> CliResult {
    let args = cli.conn.clone();
    match cli.cmd {
        Cmd::Setup { name } => setup(&args, name).await,
        Cmd::ForgetCertificate => {
            let path = config_path(&args);
            let mut saved = load_saved(&path).ok_or("no printer saved")?;
            saved.cert_fingerprint = None;
            save(&path, &saved)?;
            println!("Forgot the certificate. The next connection will trust the printer's current one.");
            Ok(())
        }
        cmd => {
            let printer = connect(resolve(&args)?).await?;
            persist_pin(&args, &printer);
            let result = dispatch(&printer, cmd).await;
            persist_pin(&args, &printer);
            result
        }
    }
}

async fn setup(args: &ConnArgs, name: String) -> CliResult {
    let (Some(host), Some(serial), Some(code)) = (&args.host, &args.serial, &args.code) else {
        return Err("setup needs --host, --serial and --code".into());
    };
    let mut info = PrinterInfo::new(name, host, serial, code);
    if let Some(p) = args.mqtt_port {
        info.mqtt_port = p;
    }
    if let Some(p) = args.ftps_port {
        info.ftps_port = p;
    }
    if let Some(p) = args.camera_port {
        info.camera_port = p;
    }
    println!("Connecting to {host}…");
    let printer = connect(info).await?;
    let status = printer.current_status();
    print!("Connected. ");
    print_status_line(&status);
    print!("Checking file access… ");
    std::io::stdout().flush().ok();
    match printer.list_files().await {
        Ok(f) => println!("ok ({} files on the SD card)", f.len()),
        Err(e) => println!("failed: {e}"),
    }
    let path = config_path(args);
    save(&path, &printer.info())?;
    println!("Saved to {}", path.display());
    if let Some(fp) = printer.info().cert_fingerprint {
        println!("Printer certificate pinned: {fp}");
    }
    Ok(())
}

async fn dispatch(p: &Printer, cmd: Cmd) -> CliResult {
    match cmd {
        Cmd::Status { watch, json } => status(p, watch, json).await,
        Cmd::Pause => outcome("Paused", p.pause().await),
        Cmd::Resume => outcome("Resumed", p.resume().await),
        Cmd::Stop { yes } => {
            let s = p.current_status();
            if !s.state.as_ref().is_some_and(GcodeState::is_active) {
                return Err("nothing is printing".into());
            }
            let job = s.job_name.clone().unwrap_or_else(|| "the current job".into());
            if !yes && !confirm(&format!("Stop {job}? It can't be resumed.")) {
                return Err("cancelled".into());
            }
            outcome("Stopped", p.stop().await)
        }
        Cmd::Temp { heater, celsius } => {
            let (cmd, label) = match heater {
                Heater::Nozzle => (Command::SetNozzleTemp(celsius), "Nozzle"),
                Heater::Bed => (Command::SetBedTemp(celsius), "Bed"),
            };
            outcome(&format!("{label} target set to {celsius} °C"), p.command(cmd).await)
        }
        Cmd::Fan { fan, percent } => {
            let f = match fan {
                FanArg::Part => Fan::Part,
                FanArg::Aux => Fan::Aux,
                FanArg::Chamber => Fan::Chamber,
            };
            outcome(
                &format!("Fan set to {percent}%"),
                p.command(Command::SetFan(f, percent)).await,
            )
        }
        Cmd::Light { state } => {
            let on = matches!(state, OnOff::On);
            outcome(
                if on { "Light on" } else { "Light off" },
                p.command(Command::SetLight(Light::Chamber, on)).await,
            )
        }
        Cmd::Speed { level } => {
            let l = match level {
                SpeedArg::Silent => SpeedLevel::Silent,
                SpeedArg::Standard => SpeedLevel::Standard,
                SpeedArg::Sport => SpeedLevel::Sport,
                SpeedArg::Ludicrous => SpeedLevel::Ludicrous,
            };
            outcome(
                &format!("Speed set to {}", l.label()),
                p.command(Command::SetSpeed(l)).await,
            )
        }
        Cmd::Home => outcome("Homing", p.command(Command::Home).await),
        Cmd::Gcode { line } => outcome("Sent", p.command(Command::Gcode(line.replace("\\n", "\n"))).await),
        Cmd::Files => {
            let files = p.list_files().await.map_err(|e| e.to_string())?;
            if files.is_empty() {
                println!("The SD card is empty.");
            }
            for f in files {
                let kind = if f.is_dir { "dir " } else { "" };
                println!("{:>10}  {}  {kind}{}", human_bytes(f.size), f.modified, f.name);
            }
            Ok(())
        }
        Cmd::Upload { file, remote } => {
            let bytes = read_file(&file)?;
            let name = remote.unwrap_or_else(|| file_name(&file));
            let bar = progress_bar(bytes.len() as u64);
            let mut ftp = p.files().await.map_err(|e| e.to_string())?;
            ftp.upload_bytes(&bytes, &name, |sent, _| bar.set_position(sent))
                .await
                .map_err(|e| e.to_string())?;
            bar.finish_and_clear();
            let _ = ftp.quit().await;
            println!("Uploaded {name} ({})", human_bytes(bytes.len() as u64));
            Ok(())
        }
        Cmd::Delete { name, yes } => {
            if !yes && !confirm(&format!("Delete {name} from the SD card?")) {
                return Err("cancelled".into());
            }
            p.delete_file(&name).await.map_err(|e| e.to_string())?;
            println!("Deleted {name}");
            Ok(())
        }
        Cmd::Print(a) => print(p, a).await,
        Cmd::Snapshot { out } => {
            let mut cam = p.camera().await.map_err(|e| e.to_string())?;
            let frame = cam.next_frame().await.map_err(|e| e.to_string())?;
            std::fs::write(&out, &frame.jpeg).map_err(|e| format!("can't write {}: {e}", out.display()))?;
            println!("Saved {} ({})", out.display(), human_bytes(frame.jpeg.len() as u64));
            Ok(())
        }
        Cmd::Info => {
            let mut events = p.events();
            p.command(Command::GetVersion).await.map_err(|e| e.to_string())?;
            let versions = tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let Ok(p1s_core::Event::Version(v)) = events.recv().await {
                        return v;
                    }
                }
            })
            .await
            .map_err(|_| "the printer didn't report its versions")?;
            let info = p.info();
            println!("{} ({})", info.name, info.serial);
            for m in versions {
                println!("  {:<10} {}", m.name, m.sw_ver.unwrap_or_default());
            }
            Ok(())
        }
        Cmd::Setup { .. } | Cmd::ForgetCertificate => unreachable!("handled before connecting"),
    }
}

async fn print(p: &Printer, a: PrintArgs) -> CliResult {
    let bytes = read_file(&a.file)?;
    let plan = p.plan_print(&bytes, a.plate).map_err(|e| e.to_string())?;
    let plate = plan.project.plate(plan.plate).expect("plan picked an existing plate");
    let name = file_name(&a.file);

    println!("{name}, plate {}", plan.plate);
    if let Some(sec) = plate.print_seconds {
        println!("  time      {}", human_duration(sec));
    }
    if let Some(g) = plate.weight_grams {
        println!("  filament  {g:.1} g");
    }
    let status = p.current_status();
    let use_ams = !a.no_ams;
    let mapping = if !a.trays.is_empty() {
        a.trays.clone()
    } else {
        plan.mapping.mapping.clone()
    };
    for f in &plate.filaments {
        let tray = mapping.get(f.id as usize - 1).copied().unwrap_or(-1);
        let source = if !use_ams {
            "external spool".to_string()
        } else if tray < 0 {
            "NO MATCHING TRAY".to_string()
        } else {
            describe_tray(&status, tray)
        };
        println!("  {} {} → {}", f.material, f.color, source);
    }
    if use_ams && a.trays.is_empty() && !plan.mapping.is_complete() {
        return Err("some filaments have no matching AMS tray; load them, pass --trays, or use --no-ams".into());
    }
    if !a.yes && !confirm("Start this print? Make sure the build plate is clear.") {
        return Err("cancelled".into());
    }

    let mut opts = PrintOptions::new(&name);
    opts.plate = plan.plate;
    opts.use_ams = use_ams;
    opts.ams_mapping = if use_ams { mapping } else { Vec::new() };
    opts.timelapse = a.timelapse;
    opts.bed_leveling = !a.no_leveling;
    opts.flow_calibration = !a.no_flow_calibration;

    let bar = progress_bar(bytes.len() as u64);
    let res = p
        .upload_and_print(&bytes, &name, opts, |sent, _| bar.set_position(sent))
        .await;
    bar.finish_and_clear();
    outcome("Print started", res)?;
    println!("Follow it with: p1s status --watch");
    Ok(())
}

fn describe_tray(status: &PrinterStatus, index: i32) -> String {
    if index == 254 {
        return "external spool".into();
    }
    let (unit, slot) = (index / 4, index % 4);
    let tray = status
        .ams
        .iter()
        .find(|u| u.id as i32 == unit)
        .and_then(|u| u.trays.iter().find(|t| t.id as i32 == slot));
    match tray {
        Some(t) => format!(
            "AMS {} slot {} ({} {})",
            unit + 1,
            slot + 1,
            t.name.clone().or(t.material.clone()).unwrap_or_default(),
            t.color
                .as_deref()
                .map(|c| format!("#{}", c.chars().take(6).collect::<String>()))
                .unwrap_or_default()
        ),
        None => format!("tray {index}"),
    }
}

async fn status(p: &Printer, watch: bool, json: bool) -> CliResult {
    if json {
        let raw = p.raw_status().borrow().clone();
        println!("{}", serde_json::to_string_pretty(&*raw).expect("serializes"));
        return Ok(());
    }
    if !watch {
        print_status(&p.current_status());
        return Ok(());
    }
    let mut rx = p.status();
    let mut conn = p.connection();
    let tty = std::io::stdout().is_terminal();
    loop {
        if tty {
            print!("\x1b[2J\x1b[H");
        }
        let c = conn.borrow().clone();
        if c != Connection::Connected {
            println!("[{c:?}]");
        }
        print_status(&rx.borrow_and_update());
        if tty {
            println!("\n(Ctrl+C to quit)");
        }
        tokio::select! {
            r = rx.changed() => if r.is_err() { return Ok(()) },
            r = conn.changed() => if r.is_err() { return Ok(()) },
            _ = tokio::signal::ctrl_c() => return Ok(()),
        }
        // At most a few redraws a second.
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

fn print_status_line(s: &PrinterStatus) {
    let state = s.state.as_ref().map(GcodeState::label).unwrap_or("Unknown");
    println!(
        "{state}. Nozzle {}, bed {}.",
        temp(s.nozzle_temp, s.nozzle_target),
        temp(s.bed_temp, s.bed_target)
    );
}

fn print_status(s: &PrinterStatus) {
    let state = s.state.as_ref().map(GcodeState::label).unwrap_or("Unknown");
    println!("State      {state}");
    if s.state.as_ref().is_some_and(GcodeState::is_active) {
        if let Some(job) = &s.job_name {
            println!("Job        {job}");
        }
        if let Some(stage) = s.stage.filter(|st| st.0 != 0) {
            println!("Stage      {}", stage.label());
        }
        let pct = s.progress().map(|p| (p * 100.0).round() as u32).unwrap_or(0);
        let filled = (pct as usize * 30) / 100;
        println!("Progress   [{}{}] {pct}%", "#".repeat(filled), "-".repeat(30 - filled));
        if let (Some(l), Some(t)) = (s.layer, s.total_layers) {
            println!("Layer      {l} / {t}");
        }
        if let Some(m) = s.remaining_minutes {
            println!("Time left  {}", human_duration(m * 60));
        }
    }
    println!("Nozzle     {}", temp(s.nozzle_temp, s.nozzle_target));
    println!("Bed        {}", temp(s.bed_temp, s.bed_target));
    if let Some(c) = s.chamber_temp {
        println!("Chamber    {c:.0} °C");
    }
    let pct = |v: Option<u8>| v.map(|v| format!("{v}%")).unwrap_or_else(|| "–".into());
    println!(
        "Fans       part {}, aux {}, chamber {}",
        pct(s.part_fan_percent),
        pct(s.aux_fan_percent),
        pct(s.chamber_fan_percent)
    );
    if let Some(l) = s.speed_level {
        println!("Speed      {}", l.label());
    }
    if let Some(on) = s.chamber_light {
        println!("Light      {}", if on { "on" } else { "off" });
    }
    for unit in &s.ams {
        let hum = unit
            .humidity_level
            .map(|h| format!(", humidity {h}/5"))
            .unwrap_or_default();
        println!("AMS {}{hum}", unit.id + 1);
        for t in &unit.trays {
            let global = unit.id * 4 + t.id;
            let active = if s.active_tray == Some(global) {
                " ◀ in use"
            } else {
                ""
            };
            if t.is_loaded() {
                let left = t.remaining_percent.map(|r| format!(", {r}% left")).unwrap_or_default();
                println!(
                    "  slot {}   {} #{}{left}{active}",
                    t.id + 1,
                    t.name.clone().or(t.material.clone()).unwrap_or_default(),
                    t.color
                        .as_deref()
                        .map_or_else(|| "??????".to_string(), |c| c.chars().take(6).collect())
                );
            } else {
                println!("  slot {}   empty", t.id + 1);
            }
        }
    }
    if let Some(e) = s.print_error.filter(|e| !e.is_cancellation()) {
        println!("Error      {} ({})", e.id(), e.wiki_url());
    }
    for h in &s.hms {
        println!("Alert      HMS_{} ({})", h.id(), h.wiki_url());
    }
}

fn temp(cur: Option<f32>, target: Option<f32>) -> String {
    match (cur, target) {
        (Some(c), Some(t)) if t > 0.0 => format!("{c:.0} °C → {t:.0} °C"),
        (Some(c), _) => format!("{c:.0} °C"),
        _ => "–".into(),
    }
}

fn outcome(done: &str, r: Result<Outcome, p1s_core::Error>) -> CliResult {
    match r.map_err(|e| e.to_string())? {
        Outcome::Confirmed => println!("{done}."),
        Outcome::Sent => println!("{done} (sent; the printer didn't confirm, check `p1s status`)."),
    }
    Ok(())
}

fn confirm(question: &str) -> bool {
    if !std::io::stdin().is_terminal() {
        eprintln!("{question} Refusing without a terminal; pass --yes.");
        return false;
    }
    print!("{question} [y/N] ");
    std::io::stdout().flush().ok();
    let mut line = String::new();
    std::io::stdin().read_line(&mut line).ok();
    matches!(line.trim().to_ascii_lowercase().as_str(), "y" | "yes")
}

fn read_file(path: &Path) -> Result<Vec<u8>, String> {
    std::fs::read(path).map_err(|e| format!("can't read {}: {e}", path.display()))
}

fn file_name(path: &Path) -> String {
    path.file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| "upload.3mf".into())
}

fn progress_bar(total: u64) -> Arc<ProgressBar> {
    let bar = ProgressBar::new(total);
    bar.set_style(
        ProgressStyle::with_template("Uploading [{bar:30}] {bytes}/{total_bytes} {bytes_per_sec}")
            .expect("valid template")
            .progress_chars("#>-"),
    );
    Arc::new(bar)
}

fn human_bytes(n: u64) -> String {
    match n {
        n if n >= 1 << 20 => format!("{:.1} MB", n as f64 / (1u64 << 20) as f64),
        n if n >= 1 << 10 => format!("{:.0} KB", n as f64 / 1024.0),
        n => format!("{n} B"),
    }
}

fn human_duration(sec: u32) -> String {
    let (h, m) = (sec / 3600, (sec % 3600) / 60);
    if h > 0 {
        format!("{h} h {m} min")
    } else {
        format!("{m} min")
    }
}
