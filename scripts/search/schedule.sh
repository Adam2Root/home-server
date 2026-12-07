#!/usr/bin/env bash
# Sets the search index to run ONCE, at the next 03:00. Run only after you approved the dry run.
# Run with: sudo bash search/schedule.sh      Cancel with: sudo bash search/schedule.sh --off
set -euo pipefail

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
here="$(cd "$(dirname "$0")" && pwd)"
units="${UNIT_DIR:-/etc/systemd/system}"
vault="${VAULT_DIR:-/srv/vault}"
guard="${GUARD_SCRIPT:-$here/../guard/install.sh}"

if [ "${1:-}" = "--off" ]; then
  systemctl disable --now search-index.timer
  echo "== Cancelled. The search index will not run."
  exit 0
fi
[ -z "${1:-}" ] || die "Unknown option: $1"
[ -f "$units/search-index.service" ] || die "Run search/install.sh first."
[ -f "$guard" ] || die "Copy the guard folder too."
compgen -G "$vault/Life/Reports/* Search Index (dry run)*.md" >/dev/null ||
  die "There is no dry run report yet. Run search/install.sh and read the dry run first."

today="${TODAY:-$(date +%F)}"
now="${NOW:-$(date +%H:%M)}"
day="$today"
[[ $now < 03:00 ]] || day="$(date -d "$today + 1 day" +%F)"

cat > "$units/search-index.timer" <<UNIT
[Unit]
Description=Search index once, $day 03:00

[Timer]
OnCalendar=$day 03:00:00
Persistent=false

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
echo "== Only at its set time"
bash "$guard"
systemctl enable search-index.timer
systemctl restart search-index.timer
systemctl list-timers --no-pager search-index.timer
echo "== The search index runs once, $day at 03:00. If the server is off then, it does not run later."
