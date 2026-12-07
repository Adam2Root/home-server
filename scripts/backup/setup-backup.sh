#!/usr/bin/env bash
# Sets up the nightly backup on the data disk, makes the first copy, proves one file can be
# restored, and only then turns the 01:00 timer on. Safe to run again.
# Run with: sudo bash backup/setup-backup.sh      (copy the guard folder too)
set -euo pipefail

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
here="$(cd "$(dirname "$0")" && pwd)"
data="${DATA_MOUNT:-/srv/data}"
repo="${REPO:-$data/backups/restic}"
pass_file="${PASS_FILE:-/etc/homeserver/backup.pass}"
app="${APP_DIR:-/opt/homeserver}"
units="${UNIT_DIR:-/etc/systemd/system}"
vault="${VAULT_DIR:-/srv/vault}"

[ -f "$here/backup.sh" ] || die "Missing $here/backup.sh"
[ -f "$here/../guard/install.sh" ] || die "Copy the guard folder too."
mountpoint -q "$data" || die "The backup disk is not mounted at $data. Run 02-disk.sh first."

command -v restic >/dev/null || apt-get install -y restic || die "Could not install restic."

if [ ! -s "$pass_file" ]; then
  echo "== Choose the backup password (at least 12 characters)"
  echo "Keep a copy somewhere other than this server. Without it the backups cannot be read."
  read -r -s -p "Password: " first; echo
  read -r -s -p "Again: " second; echo
  [ "$first" = "$second" ] || die "The two passwords do not match. Nothing was saved."
  [ "${#first}" -ge 12 ] || die "Use at least 12 characters. Nothing was saved."
  mkdir -p "$(dirname "$pass_file")"
  ( umask 077; printf '%s\n' "$first" > "$pass_file" )
  chmod 600 "$pass_file"
  unset first second
fi

export RESTIC_REPOSITORY="$repo" RESTIC_PASSWORD_FILE="$pass_file"
mkdir -p "$(dirname "$repo")"
restic cat config >/dev/null 2>&1 || restic init || die "Could not create the backup storage."

echo "== Install"
install -d -m 755 "$app" "$app/backup"
install -m 755 "$here/backup.sh" "$app/backup/backup.sh"
cat > "$units/backup.service" <<UNIT
[Unit]
Description=Nightly backup
After=docker.service obsidian-sync.service

[Service]
Type=oneshot
ExecStart=$app/backup/backup.sh
TimeoutStartSec=3000
UNIT
cat > "$units/backup.timer" <<'UNIT'
[Unit]
Description=Backup every day at 01:00

[Timer]
OnCalendar=*-*-* 01:00:00
Persistent=false

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
bash "$here/../guard/install.sh"

echo "== First backup (the apps pause for a moment)"
"$app/backup/backup.sh" || die "The first backup failed. The timer stays off."

echo "== Test restore"
sample="$vault/CLAUDE.md"
target="$(mktemp -d)"
trap 'rm -rf "$target"' EXIT
restic restore latest --target "$target" --include "$sample" >/dev/null || die "The restore failed. The timer stays off."
cmp -s "$sample" "$target$sample" || die "The restored file does not match the original. The timer stays off."
echo "OK    a restored file matches the original"
restic stats latest 2>/dev/null | grep -i 'size' || true

systemctl enable --now backup.timer
echo "== Done. Backups run daily at 01:00. Save your password somewhere off this server now."
