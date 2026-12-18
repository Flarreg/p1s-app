#!/bin/sh
# Installs p1s-server for your user only, without pacman:
#   ~/.local/bin/p1s-server and a systemd user service.
# Run it from this folder:  sh install.sh
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bin="$HOME/.local/bin"
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"

mkdir -p "$bin" "$units"
install -m755 "$here/p1s-server" "$bin/p1s-server"
sed "s|/usr/bin/p1s-server|$bin/p1s-server|" "$here/p1s-server.service" > "$units/p1s-server.service"

systemctl --user daemon-reload
systemctl --user enable --now p1s-server
echo
echo "p1s-server is running. To pair your iPad, run:"
echo "  $bin/p1s-server pair"
echo
echo "To keep it running while you're logged out:"
echo "  sudo loginctl enable-linger $USER"
