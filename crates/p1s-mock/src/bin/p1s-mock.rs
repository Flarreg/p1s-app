//! Run a simulated P1S on this computer, to try the CLI or the iPad app
//! without a printer.

use std::path::PathBuf;
use std::time::Duration;

use clap::Parser;
use p1s_mock::{Identity, MockConfig, MockPrinter};

#[derive(Parser)]
#[command(version, about = "A simulated Bambu Lab P1S for testing")]
struct Args {
    /// Address to listen on. Use 0.0.0.0 to reach it from an iPad on the same Wi-Fi.
    #[arg(long, default_value = "127.0.0.1")]
    bind: String,
    #[arg(long, default_value = "01P00A000000001")]
    serial: String,
    #[arg(long, default_value = "12345678")]
    access_code: String,
    #[arg(long, default_value_t = 8883)]
    mqtt_port: u16,
    #[arg(long, default_value_t = 990)]
    ftps_port: u16,
    #[arg(long, default_value_t = 6000)]
    camera_port: u16,
    /// Seconds per simulation step.
    #[arg(long, default_value_t = 1.0)]
    tick: f64,
    /// Percent of a job done per step.
    #[arg(long, default_value_t = 1)]
    progress: u32,
    /// Behave like the iPad app's demo printer (real timing, drawn camera).
    #[arg(long)]
    demo: bool,
    /// With --demo: simulated seconds per real second.
    #[arg(long, default_value_t = 1.0)]
    pace: f64,
    /// Keep the certificate here so its fingerprint survives restarts.
    #[arg(long)]
    cert_dir: Option<PathBuf>,
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()))
        .init();
    let args = Args::parse();
    let identity = match &args.cert_dir {
        Some(dir) => Some(load_or_create(dir, &args.serial)?),
        None => None,
    };
    let cfg = MockConfig {
        serial: args.serial.clone(),
        access_code: args.access_code.clone(),
        bind: args.bind.clone(),
        mqtt_port: args.mqtt_port,
        ftps_port: args.ftps_port,
        camera_port: args.camera_port,
        tick: Duration::from_secs_f64(args.tick.max(0.01)),
        progress_per_tick: args.progress,
        camera_interval: Duration::from_secs(1),
        require_tls_reuse: true,
        tls13_only: false,
        identity,
        demo: args.demo,
        pace: args.pace,
    };
    let printer = MockPrinter::start(cfg).await?;
    println!("Mock P1S running");
    println!("  serial       {}", printer.serial);
    println!("  access code  {}", printer.access_code);
    println!("  MQTT         {}", printer.mqtt_addr);
    println!("  FTPS         {}", printer.ftps_addr);
    println!("  camera       {}", printer.camera_addr);
    println!("  certificate  {}", printer.fingerprint);
    println!("Press Ctrl+C to stop.");
    tokio::signal::ctrl_c().await?;
    Ok(())
}

fn load_or_create(dir: &PathBuf, serial: &str) -> Result<Identity, Box<dyn std::error::Error>> {
    let cert = dir.join("mock-cert.der");
    let key = dir.join("mock-key.der");
    if cert.exists() && key.exists() {
        return Ok(Identity {
            cert_der: std::fs::read(cert)?,
            key_der: std::fs::read(key)?,
        });
    }
    std::fs::create_dir_all(dir)?;
    let id = Identity::generate(serial)?;
    std::fs::write(cert, &id.cert_der)?;
    std::fs::write(key, &id.key_der)?;
    Ok(id)
}
