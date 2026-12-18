# p1s-server for Arch Linux

The PC side of the P1S iPad app. It is optional: the app does everything
on its own, and with a paired PC it hands over the heavy work.

- **Failure detection**: the iPad sends a camera frame about every two
  seconds while a print runs; the PC measures it and sends back a few
  kilobytes of numbers. The iPad still decides and raises the alert, so a
  PC that goes to sleep only means the iPad does the measuring again.
- **Slicing**: with OrcaSlicer or Bambu Studio installed, models from
  Explore and the CAD tab are sliced here.
- **Security**: everything goes over HTTPS with a certificate made on your
  PC. Pairing uses a one-time code (10 minutes, 5 tries) that also carries
  the start of the certificate's fingerprint, so the iPad checks it reached
  your PC before it sends anything; the QR code carries the whole
  fingerprint. After pairing the iPad refuses any other certificate and
  uses a random 256-bit token, which the PC stores only as a SHA-256 hash.

## Install

With pacman (recommended), from this folder:

    makepkg -si
    systemctl --user enable --now p1s-server

Or without pacman, for your user only:

    sh install.sh

To keep it running when you're logged out:

    sudo loginctl enable-linger $USER

If you use a firewall, allow TCP port 8766 from your home network, for
example `sudo ufw allow from 192.168.0.0/16 to any port 8766 proto tcp`.

## Pair the iPad

    p1s-server pair

It prints a QR code, the address and a 20-character code. In the app open
**Settings › PC server › Pair** and scan the QR code, or type the address
and code. The app shows the fingerprint's first 16 characters: check they
match what the terminal printed.

## Manage

    p1s-server devices          list paired iPads
    p1s-server unpair "iPad"    remove one
    p1s-server unpair --all     remove all
    journalctl --user -u p1s-server -f    watch the log
    systemctl --user restart p1s-server   after installing a slicer

Files live in `~/.config/p1s-server`: `cert.der` and `key.der` (deleting
them makes a new certificate, and every iPad must pair again),
`devices.json`, and `profiles/` for slicing.

## Slicing

Install OrcaSlicer (`orca-slicer` from the AUR, or the Flatpak) or Bambu
Studio, then restart the service. To slice STL and other meshes, export a
complete P1S printer, process and filament preset from the slicer as
`machine.json`, `process.json` and `filament.json` into
`~/.config/p1s-server/profiles`. 3MF projects with their own settings
slice without them.

## Build from source

    cargo build --release -p p1s-slicer
    # the program is target/release/p1s-server
