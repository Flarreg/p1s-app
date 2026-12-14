# P1S app

Control a Bambu Lab P1S directly over your home network, from an iPad app or
from the command line. The printer logic is written in Rust; the iPad app is a
thin SwiftUI shell over the same Rust core.

Status: the Rust core and the `p1s` command-line tool work and are tested
end to end against a simulated printer. They have **not yet been tried on a
real P1S**. The iPad app is in progress.

## What's here

| Crate | What it does |
| --- | --- |
| `bambu-proto` | The printer's MQTT protocol as Rust types: commands, status, error codes. No networking. |
| `bambu-tls` | TLS for the printer's self-signed certificate, pinned on first use. |
| `bambu-mqtt` | The live connection: status updates, commands, automatic reconnects. |
| `bambu-ftps` | File transfer to the SD card (implicit FTPS on port 990). |
| `bambu-cam` | The P1S camera stream (JPEG frames on port 6000). |
| `threemf` | Reads sliced 3MF files: plates, print time, filaments; matches filaments to AMS trays. |
| `p1s-core` | One `Printer` handle that ties the above together, used by the CLI and the iPad app. |
| `p1s-cli` | The `p1s` command. |
| `p1s-mock` | A simulated P1S (MQTT, FTPS and camera over TLS) for testing without a printer. |
| `p1s-library` | Saved models, favorites and a print queue that waits for you to clear the plate between prints. |
| `p1s-ffi` | Swift bindings (UniFFI) over `p1s-core` and `p1s-library`, used by the iPad app. |
| `ios/` | The SwiftUI iPad app: dashboard, camera, printing with tray matching, SD card, controls. |

## Before you start: put the printer in LAN Only + Developer Mode

Since firmware 01.08.02.00, a P1S only accepts control commands from other
apps in Developer Mode. **Developer Mode turns off Bambu Handy, cloud printing
and remote access** for as long as it's on; firmware updates then go by microSD
card or by switching back to cloud mode for a while.

1. On the printer screen open **Settings → WLAN** (the network page).
2. Turn on **LAN Only Mode**.
3. Restart the printer if it asks.
4. Turn on **Developer Mode** (it appears once LAN Only Mode is on).
5. Note the **IP address** and the 8-character **access code** on that page, and
   the **serial number** under **Settings → Device**.

The access code can change after a firmware update; run `p1s setup` again if
the app reports a wrong code. To go back, turn Developer Mode and LAN Only
Mode off and the printer rejoins Bambu's cloud.

## Command line (Linux, Windows, macOS)

You need Rust and a C compiler (for the TLS library):

- Arch Linux: `sudo pacman -S --needed rustup base-devel && rustup default stable`
- Windows: install Rust from rustup.rs and the "Desktop development with C++" tools it offers.

Then, from this folder:

```sh
cargo install --path crates/p1s-cli     # installs `p1s`
p1s setup --host 192.168.1.50 --serial 01P00A000000000 --code 12345678
p1s status --watch
```

Everyday commands:

```sh
p1s status                      # temperatures, progress, AMS trays, alerts
p1s print benchy.gcode.3mf      # shows plate, time and trays, asks, uploads, starts
p1s print part.3mf --plate 2 --trays 0,2 --timelapse
p1s pause | p1s resume | p1s stop
p1s temp bed 60                 # or: p1s temp nozzle 220
p1s fan chamber 50              # part, aux or chamber, in percent
p1s light off
p1s speed sport                 # silent, standard, sport, ludicrous
p1s files | p1s upload x.3mf | p1s delete x.3mf
p1s snapshot cam.jpg            # one camera frame
p1s info                        # firmware versions
```

`p1s print` needs a **sliced** 3MF: in Bambu Studio or OrcaSlicer use
*File → Export → Export plate sliced file*. Settings are saved in
`~/.config/p1s/printer.json` (readable only by you, since it holds the access
code).

### Trying it without a printer

```sh
cargo install --path crates/p1s-mock
p1s-mock --mqtt-port 18883 --ftps-port 18990 --camera-port 16000 --tick 0.2 --progress 2
# in another terminal:
p1s setup --host 127.0.0.1 --serial 01P00A000000001 --code 12345678 \
  --mqtt-port 18883 --ftps-port 18990 --camera-port 16000
```

Use `--bind 0.0.0.0` to reach the simulator from an iPad on the same Wi-Fi.

## iPad app

The app is SwiftUI on top of the Rust core through `p1s-ffi`. Screens:
dashboard (job, temperatures, fans, AMS, alerts, camera), camera, print a
sliced 3MF (plate picker, filament-to-tray matching, calibration options,
upload progress), SD card files, and controls (temperatures with presets,
fans, speed, light, axis moves, G-code console), a library of saved models
with favorites and search, and a print queue. The access code is kept in the
iPad's Keychain.

The queue never starts a print on its own. When a print ends it waits until
you tap "The plate is clear, start next", so a finished part is never printed
over. Each queued item keeps its plate, copies and print settings.

When the iPad wakes or Wi-Fi comes back, the app checks the link at once and
replaces a connection that died while asleep within a few seconds, instead of
waiting for the next reconnect attempt. Files on the SD card can be printed
again without uploading them, or saved to the library.

Building it needs a Mac with Xcode, so it's built on GitHub Actions
(`.github/workflows/ios.yml`) and the result is an unsigned `P1S.ipa` for
ESign or another sideloader to sign. On a Mac you can run the same thing:

```sh
brew install xcodegen
scripts/build-ios.sh          # → ios/build/P1S.ipa
```

To try the app without the printer, run `p1s-mock --bind 0.0.0.0 …` on a PC
on the same Wi-Fi and enter its address and custom ports under Advanced.

## How it talks to the printer

- **MQTT over TLS, port 8883.** User `bblp`, password = access code. The app
  subscribes to `device/<serial>/report`, asks for a full snapshot with
  `pushall`, then merges the small updates the printer streams. Commands go to
  `device/<serial>/request`.
- **FTPS, port 990.** Implicit TLS, passive mode. Data connections must resume
  the control connection's TLS session; the client prefers TLS 1.2 for that and
  reconnects automatically if the server refuses.
- **Camera, port 6000.** An 80-byte login packet, then a JPEG about once a second.
- **Certificates.** The printer's certificate is self-signed. The first
  connection records its SHA-256 fingerprint and every later connection must
  match, so another device can't pretend to be your printer. After replacing
  or resetting the printer run `p1s forget-certificate`.

## Development

```sh
cargo test --workspace          # unit tests + end-to-end tests against p1s-mock
cargo clippy --workspace --all-targets
```

## Known gaps

- Not yet run against a real P1S. The protocol follows Home Assistant's
  ha-bambulab, the openHAB binding and Bambu's published port list.
- The `url` used to start a print is `file:///sdcard/<name>`; some firmware may
  want `ftp:///<name>`. `PrintOptions::url` overrides it.
- rustls supports only modern TLS cipher suites; if the printer offered none of
  them, connecting would fail with a handshake error.
