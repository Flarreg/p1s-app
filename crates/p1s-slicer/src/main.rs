//! `p1s-server` command line. Run `p1s-server --help`.

use std::path::{Path, PathBuf};
use std::time::Duration;

use p1s_slicer::devices::{now_unix, DeviceStore, PAIRING_SECONDS};
use p1s_slicer::tls::{host_name, lan_address, Identity};
use p1s_slicer::{new_token, Config, Profiles, Server};

const HELP: &str = "p1s-server: the PC side of the P1S iPad app.

It pairs with the app over an encrypted connection, analyses camera frames
for failure detection, and slices models with OrcaSlicer or Bambu Studio if
one is installed. The app works without it.

Usage:
  p1s-server [serve] [options]   run the server (what the systemd service does)
  p1s-server pair                show a QR code and a code to pair an iPad
  p1s-server devices             list paired iPads
  p1s-server unpair NAME         remove one iPad
  p1s-server unpair --all        remove every iPad

Options:
  --data DIR          where the certificate, devices and profiles live
                      (default: ~/.config/p1s-server)
  --listen ADDR       address and port (default 0.0.0.0:8766)
  --slicer PATH       orca-slicer or bambu-studio program (found automatically
                      in the usual install folders, Flatpak and PATH)
  --no-slicer         don't slice, only pair and analyse frames
  --force-profiles    slice 3MF projects with your profiles too, instead of
                      the settings saved in the project
  --timeout MINUTES   stop a slice after this long (default 15)
  --plain             the old p1s-slicer mode: plain HTTP with a shared
                      token, no pairing (default port 8765)
  --new-token         with --plain, make a new token

Put machine.json, process.json and filament.json, complete P1S presets, in
DATA/profiles to slice STL, OBJ, STEP, PLY, OFF, AMF, glTF and GLB files.
Without them only 3MF projects with their own settings can be sliced.";

fn default_data_dir() -> PathBuf {
    if let Some(appdata) = std::env::var_os("APPDATA") {
        return PathBuf::from(appdata).join("p1s-server");
    }
    if let Some(xdg) = std::env::var_os("XDG_CONFIG_HOME") {
        return PathBuf::from(xdg).join("p1s-server");
    }
    std::env::var_os("HOME")
        .map(|h| PathBuf::from(h).join(".config").join("p1s-server"))
        .unwrap_or_else(|| PathBuf::from("p1s-server-data"))
}

fn find_slicer() -> Option<PathBuf> {
    let fixed = [
        r"C:\Program Files\OrcaSlicer\orca-slicer.exe",
        r"C:\Program Files\Bambu Studio\bambu-studio.exe",
        "/usr/bin/orca-slicer",
        "/usr/local/bin/orca-slicer",
        "/opt/orca-slicer/bin/orca-slicer",
        "/usr/bin/bambu-studio",
        "/Applications/OrcaSlicer.app/Contents/MacOS/OrcaSlicer",
        "/Applications/BambuStudio.app/Contents/MacOS/BambuStudio",
    ];
    if let Some(p) = fixed.iter().map(PathBuf::from).find(|p| p.is_file()) {
        return Some(p);
    }
    // Flatpak installs (the usual way on a Steam Deck), system-wide or per user.
    let mut exports = vec![PathBuf::from("/var/lib/flatpak/exports/bin")];
    if let Some(home) = std::env::var_os("HOME") {
        exports.push(PathBuf::from(home).join(".local/share/flatpak/exports/bin"));
    }
    for dir in exports {
        for id in ["io.github.softfever.OrcaSlicer", "com.bambulab.BambuStudio"] {
            let p = dir.join(id);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    let path = std::env::var_os("PATH")?;
    for dir in std::env::split_paths(&path) {
        for name in ["orca-slicer", "orca-slicer.exe", "bambu-studio", "bambu-studio.exe"] {
            let p = dir.join(name);
            if p.is_file() {
                return Some(p);
            }
        }
    }
    None
}

fn load_token(data: &Path, renew: bool) -> std::io::Result<String> {
    let path = data.join("token.txt");
    if !renew {
        if let Ok(t) = std::fs::read_to_string(&path) {
            let t = t.trim().to_string();
            if t.len() >= 16 {
                return Ok(t);
            }
        }
    }
    let t = new_token()?;
    std::fs::create_dir_all(data)?;
    std::fs::write(&path, &t)?;
    Ok(t)
}

fn main() {
    if let Err(e) = run() {
        eprintln!("p1s-server: {e}");
        std::process::exit(1);
    }
}

struct Options {
    command: String,
    target: Option<String>,
    all: bool,
    data: PathBuf,
    listen: Option<String>,
    slicer: Option<PathBuf>,
    no_slicer: bool,
    force_profiles: bool,
    timeout_min: u64,
    plain: bool,
    renew: bool,
}

fn parse_args() -> Result<Option<Options>, String> {
    let mut args = std::env::args().skip(1).peekable();
    let command = match args.peek().map(String::as_str) {
        Some("serve" | "pair" | "devices" | "unpair") => args.next().unwrap(),
        _ => "serve".into(),
    };
    let mut o = Options {
        command,
        target: None,
        all: false,
        data: default_data_dir(),
        listen: None,
        slicer: None,
        no_slicer: false,
        force_profiles: false,
        timeout_min: 15,
        plain: false,
        renew: false,
    };
    while let Some(a) = args.next() {
        let mut value = |flag: &str| args.next().ok_or_else(|| format!("{flag} needs a value"));
        match a.as_str() {
            "-h" | "--help" => {
                println!("{HELP}");
                return Ok(None);
            }
            "-V" | "--version" => {
                println!("p1s-server {}", env!("CARGO_PKG_VERSION"));
                return Ok(None);
            }
            "--data" => o.data = PathBuf::from(value("--data")?),
            "--listen" => o.listen = Some(value("--listen")?),
            "--slicer" => o.slicer = Some(PathBuf::from(value("--slicer")?)),
            "--no-slicer" => o.no_slicer = true,
            "--force-profiles" => o.force_profiles = true,
            "--timeout" => {
                o.timeout_min = value("--timeout")?
                    .parse()
                    .map_err(|_| "--timeout takes a number of minutes".to_string())?
            }
            "--plain" => o.plain = true,
            "--new-token" => o.renew = true,
            "--all" if o.command == "unpair" => o.all = true,
            other if o.command == "unpair" && !other.starts_with('-') && o.target.is_none() => {
                o.target = Some(other.to_string())
            }
            other => return Err(format!("unknown option {other}. Try --help")),
        }
    }
    Ok(Some(o))
}

fn run() -> Result<(), String> {
    let Some(o) = parse_args()? else {
        return Ok(());
    };
    std::fs::create_dir_all(&o.data).map_err(|e| format!("{}: {e}", o.data.display()))?;
    match o.command.as_str() {
        "pair" => pair(&o),
        "devices" => {
            let store = DeviceStore::open(&o.data);
            if store.devices().is_empty() {
                println!("No iPads paired. Run `p1s-server pair` to add one.");
            }
            for d in store.devices() {
                println!("{}  (paired {})", d.name, ago(d.paired_unix));
            }
            Ok(())
        }
        "unpair" => {
            if o.target.is_none() && !o.all {
                return Err("say which iPad: p1s-server unpair NAME, or --all".into());
            }
            let mut store = DeviceStore::open(&o.data);
            let n = store
                .unpair(if o.all { None } else { o.target.as_deref() })
                .map_err(|e| e.to_string())?;
            println!("Removed {n} device{}.", if n == 1 { "" } else { "s" });
            Ok(())
        }
        _ => serve(o),
    }
}

fn ago(unix: u64) -> String {
    let s = now_unix().saturating_sub(unix);
    match s {
        0..=119 => "just now".into(),
        120..=7199 => format!("{} minutes ago", s / 60),
        7200..=172_799 => format!("{} hours ago", s / 3600),
        _ => format!("{} days ago", s / 86_400),
    }
}

/// The port the service listens on, saved by `serve` for `pair`.
fn saved_port(data: &Path) -> u16 {
    std::fs::read_to_string(data.join("port"))
        .ok()
        .and_then(|s| s.trim().parse().ok())
        .unwrap_or(p1s_explore::pairing::DEFAULT_PORT)
}

fn pair(o: &Options) -> Result<(), String> {
    let id = Identity::load_or_create(&o.data, &[]).map_err(|e| format!("certificate: {e}"))?;
    let fp = id.fingerprint();
    let store = DeviceStore::open(&o.data);
    let secret = store.open_pairing().map_err(|e| format!("can't open pairing: {e}"))?;
    let code = p1s_explore::pairing::make_code(&fp, secret).ok_or("bad certificate fingerprint")?;
    let host = lan_address().map(|ip| ip.to_string());
    let port = saved_port(&o.data);
    println!();
    match &host {
        Some(h) => {
            let link = p1s_explore::pairing::qr_link(h, port, &code, &fp);
            match qrcode::QrCode::with_error_correction_level(link.as_bytes(), qrcode::EcLevel::M) {
                Ok(qr) => {
                    let art = qr
                        .render::<qrcode::render::unicode::Dense1x2>()
                        .dark_color(qrcode::render::unicode::Dense1x2::Light)
                        .light_color(qrcode::render::unicode::Dense1x2::Dark)
                        .quiet_zone(true)
                        .build();
                    println!("{art}");
                }
                Err(e) => println!("(couldn't draw the QR code: {e})"),
            }
            println!("In the app: Settings › PC server › Pair, then scan this code.");
            println!("Or type the address and code:");
            println!();
            println!("  Address  {h}:{port}");
        }
        None => {
            println!("Couldn't tell this computer's address. In the app, type its");
            println!("address (ip addr shows it) with port {port}, and this code:");
            println!();
        }
    }
    println!("  Code     {code}");
    println!();
    println!(
        "The code works once, for {} minutes. Check the app shows this fingerprint:",
        PAIRING_SECONDS / 60
    );
    println!("  {}", &fp[..16]);
    if !o.data.join("port").exists() {
        println!();
        println!("The server doesn't seem to be running. Start it with:");
        println!("  systemctl --user enable --now p1s-server");
    }
    Ok(())
}

fn serve(o: Options) -> Result<(), String> {
    let slicer = if o.no_slicer {
        None
    } else {
        match o.slicer.clone().or_else(find_slicer) {
            Some(p) if p.is_file() => Some(p),
            Some(p) => return Err(format!("{} doesn't exist", p.display())),
            None => None,
        }
    };
    let profiles_dir = o.data.join("profiles");
    std::fs::create_dir_all(&profiles_dir).map_err(|e| format!("{}: {e}", profiles_dir.display()))?;
    let profiles = Profiles::from_dir(&profiles_dir);
    let default_port = if o.plain {
        p1s_explore::slicer::DEFAULT_PORT
    } else {
        p1s_explore::pairing::DEFAULT_PORT
    };
    let listen = o.listen.clone().unwrap_or_else(|| format!("0.0.0.0:{default_port}"));
    let token = if o.plain {
        if slicer.is_none() {
            return Err("--plain only slices, and no OrcaSlicer or Bambu Studio was found. Pass --slicer PATH".into());
        }
        Some(load_token(&o.data, o.renew).map_err(|e| format!("token: {e}"))?)
    } else {
        None
    };
    let name = host_name();
    let config = Config {
        slicer: slicer.clone(),
        profiles,
        force_profiles: o.force_profiles,
        token: token.clone(),
        data_dir: (!o.plain).then(|| o.data.clone()),
        name: name.clone(),
        max_body: 300 * 1024 * 1024,
        slice_timeout: Duration::from_secs(o.timeout_min.max(1) * 60),
        work_dir: Some(o.data.join("work")),
    };
    let tls = if o.plain {
        None
    } else {
        let hosts: Vec<String> = lan_address().map(|ip| ip.to_string()).into_iter().collect();
        let id = Identity::load_or_create(&o.data, &hosts).map_err(|e| format!("certificate: {e}"))?;
        println!("Certificate fingerprint {}", id.fingerprint());
        Some(id.acceptor().map_err(|e| format!("TLS: {e}"))?)
    };

    let rt = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    rt.block_on(async move {
        let listener = tokio::net::TcpListener::bind(&listen)
            .await
            .map_err(|e| format!("can't listen on {listen}: {e}"))?;
        if let Ok(addr) = listener.local_addr() {
            if !o.plain {
                let _ = std::fs::write(o.data.join("port"), addr.port().to_string());
            }
        }
        println!("p1s-server {} on {name}", env!("CARGO_PKG_VERSION"));
        match &slicer {
            Some(s) => println!("Slicing with {}", s.display()),
            None => println!("No slicer: pairing and failure detection only."),
        }
        println!(
            "Listening on {listen}{}",
            if o.plain { " (plain HTTP)" } else { " (HTTPS)" }
        );
        match token {
            Some(t) => {
                println!("In the app, open Explore › Settings and enter this computer's address and this token:");
                println!("  {t}");
            }
            None => {
                let paired = DeviceStore::open(&o.data).devices().len();
                println!(
                    "{paired} iPad{} paired. Run `p1s-server pair` to add one.",
                    if paired == 1 { "" } else { "s" }
                );
            }
        }
        let server = Server::new(config);
        let result = tokio::select! {
            r = server.serve_with(listener, tls) => r.map_err(|e| e.to_string()),
            _ = shutdown() => Ok(()),
        };
        let _ = std::fs::remove_file(o.data.join("port"));
        result
    })
}

/// Ctrl-C, or SIGTERM from systemd.
async fn shutdown() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{signal, SignalKind};
        let mut term = match signal(SignalKind::terminate()) {
            Ok(s) => s,
            Err(_) => {
                let _ = tokio::signal::ctrl_c().await;
                return;
            }
        };
        tokio::select! {
            _ = tokio::signal::ctrl_c() => {}
            _ = term.recv() => {}
        }
    }
    #[cfg(not(unix))]
    {
        let _ = tokio::signal::ctrl_c().await;
    }
}
