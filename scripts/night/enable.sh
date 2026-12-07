#!/usr/bin/env bash
# Installs the latest night job and turns the timers on.
# Jobs start only at their set times: a run missed while the server is off is skipped.
# Run with: sudo bash night/enable.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
units=/etc/systemd/system
[ -x /opt/homeserver/night/night-notes.sh ] && [ -f "$units/night-notes.timer" ] ||
  { echo "Run night/install.sh first." >&2; exit 1; }

install -m 755 "$here/night-notes.sh" /opt/homeserver/night/
sed -i 's/03:00/02:00/g; s/^Persistent=true$/Persistent=false/' "$units/night-notes.timer"
sed -i 's/^Persistent=true$/Persistent=false/' "$units/morning-report.timer"
systemctl daemon-reload
systemctl enable night-notes.timer
systemctl restart night-notes.timer morning-report.timer

grep -H -E '^(OnCalendar|Persistent)=' "$units/night-notes.timer" "$units/morning-report.timer"
systemctl list-timers --no-pager night-notes.timer morning-report.timer
echo "== Done"
