//! `p1s-slicer` command line. Run `p1s-slicer --help`.

use std::path::{Path, PathBuf};
use std::time::Duration;

use p1s_slicer::{new_token, Config, Profiles, Server};

const HELP: &str = "p1s-slicer: slices models for the P1S iPad app.

Usage: p1s-slicer [options]

  --slicer PATH       orca-slicer or bambu-studio program (found automatically
                      in the usual install folders and on PATH)
  --data DIR          where the token and profiles live
                      (default: %APPDATA%\\p1s-slicer or ~/.config/p1s-slicer)
  --listen ADDR       address and port to listen on (default 0.0.0.0:8765)
  --force-profiles    slice 3MF projects with your profiles too, instead of
                      the settings saved in the project
  --timeout MINUTES   stop a slice after this long (default 15)
  --new-token         make a new token (the app must be given it again)

Put machine.json, process.json and filament.json, complete P1S presets, in
DATA/profiles to slice STL, OBJ, STEP, PLY, OFF, AMF, glTF and GLB files
(the last five are converted to STL first). Without them only 3MF
projects with their own settings can be sliced.";

fn default_data_dir() -> PathBuf {
    if let Some(appdata) = std::env::var_os("APPDATA") {
        return PathBuf::from(appdata).join("p1s-slicer");
    }
    if let Some(xdg) = std::env::var_os("XDG_CONFIG_HOME") {
        return PathBuf::from(xdg).join("p1s-slicer");
    }
    std::env::var_os("HOME")
        .map(|h| PathBuf::from(h).join(".config").join("p1s-slicer"))
        .unwrap_or_else(|| PathBuf::from("p1s-slicer-data"))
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
        eprintln!("p1s-slicer: {e}");
        std::process::exit(1);
    }
}

fn run() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let mut slicer = None;
    let mut data = default_data_dir();
    let mut listen = format!("0.0.0.0:{}", p1s_explore::slicer::DEFAULT_PORT);
    let mut force_profiles = false;
    let mut timeout_min = 15u64;
    let mut renew = false;
    while let Some(a) = args.next() {
        let mut value = |flag: &str| args.next().ok_or_else(|| format!("{flag} needs a value"));
        match a.as_str() {
            "-h" | "--help" => {
                println!("{HELP}");
                return Ok(());
            }
            "--slicer" => slicer = Some(PathBuf::from(value("--slicer")?)),
            "--data" => data = PathBuf::from(value("--data")?),
            "--listen" => listen = value("--listen")?,
            "--force-profiles" => force_profiles = true,
            "--timeout" => {
                timeout_min = value("--timeout")?
                    .parse()
                    .map_err(|_| "--timeout takes a number of minutes".to_string())?
            }
            "--new-token" => renew = true,
            other => return Err(format!("unknown option {other}. Try --help")),
        }
    }
    let slicer = slicer
        .or_else(find_slicer)
        .ok_or("couldn't find OrcaSlicer or Bambu Studio. Pass --slicer PATH")?;
    if !slicer.is_file() {
        return Err(format!("{} doesn't exist", slicer.display()));
    }
    let profiles_dir = data.join("profiles");
    std::fs::create_dir_all(&profiles_dir).map_err(|e| format!("{}: {e}", profiles_dir.display()))?;
    let profiles = Profiles::from_dir(&profiles_dir);
    let token = load_token(&data, renew).map_err(|e| format!("token: {e}"))?;
    let config = Config {
        slicer,
        profiles,
        force_profiles,
        token: token.clone(),
        max_body: 300 * 1024 * 1024,
        slice_timeout: Duration::from_secs(timeout_min.max(1) * 60),
        work_dir: Some(data.join("work")),
    };

    let rt = tokio::runtime::Runtime::new().map_err(|e| e.to_string())?;
    rt.block_on(async move {
        let listener = tokio::net::TcpListener::bind(&listen)
            .await
            .map_err(|e| format!("can't listen on {listen}: {e}"))?;
        println!(
            "p1s-slicer {} using {}",
            env!("CARGO_PKG_VERSION"),
            config.slicer.display()
        );
        match &config.profiles {
            Some(p) => println!(
                "Profiles: {} + {} ({} filament)",
                p.machine.display(),
                p.process.display(),
                p.filaments.len()
            ),
            None => println!(
                "No profiles in {}: only 3MF projects can be sliced.",
                profiles_dir.display()
            ),
        }
        println!("Listening on {listen}");
        println!("In the app, open Explore › Settings and enter this computer's address and this token:");
        println!("  {token}");
        let server = Server::new(config);
        tokio::select! {
            r = server.serve(listener) => r.map_err(|e| e.to_string()),
            _ = tokio::signal::ctrl_c() => Ok(()),
        }
    })
}
