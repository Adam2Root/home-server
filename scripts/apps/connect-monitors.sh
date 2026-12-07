#!/usr/bin/env bash
# Saves the three Uptime Kuma push addresses and makes the server report to them.
# Run after creating the three "Push" monitors: sudo bash apps/connect-monitors.sh
set -euo pipefail
env_file="${MONITORS_ENV:-/etc/homeserver/monitors.env}"
units="${UNIT_DIR:-/etc/systemd/system}"
heartbeat="${HEARTBEAT:-/opt/homeserver/heartbeat.sh}"

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
[ -f "$heartbeat" ] || die "Run apps/install.sh first."

ask() { # job name; prints the cleaned address
  local url
  read -r -p "Push address for $1: " url
  url="$(printf '%s' "$url" | tr -d '[:space:]')"
  url="${url%%\?*}"
  [[ $url =~ ^http://[0-9.]+:3001/api/push/[A-Za-z0-9_-]+$ ]] ||
    die "That is not a push address from Uptime Kuma. Nothing was saved."
  printf '%s' "$url"
}
report="$(ask morning-report)"
night="$(ask night-notes)"
sync="$(ask vault-sync)"

umask 027
mkdir -p "$(dirname "$env_file")"
printf 'PUSH_MORNING_REPORT=%s\nPUSH_NIGHT_NOTES=%s\nPUSH_VAULT_SYNC=%s\n' "$report" "$night" "$sync" > "$env_file"
chown root:homealerts "$env_file"
chmod 640 "$env_file"

# Runs only after the job succeeded. The leading "-" means a failed beat never fails the job.
for job in morning-report night-notes; do
  mkdir -p "$units/$job.service.d"
  printf '[Service]\nExecStartPost=-%s %s\n' "$heartbeat" "$job" > "$units/$job.service.d/heartbeat.conf"
  chmod 644 "$units/$job.service.d/heartbeat.conf"
done
cat > "$units/homeserver-heartbeat.service" <<UNIT
[Unit]
Description=Tell Uptime Kuma that vault sync is running

[Service]
Type=oneshot
ExecStart=$heartbeat vault-sync
UNIT
cat > "$units/homeserver-heartbeat.timer" <<'UNIT'
[Unit]
Description=Vault sync heartbeat every 5 minutes

[Timer]
OnCalendar=*:0/5
AccuracySec=30s

[Install]
WantedBy=timers.target
UNIT
chmod 644 "$units/homeserver-heartbeat.service" "$units/homeserver-heartbeat.timer"
systemctl daemon-reload
systemctl enable --now homeserver-heartbeat.timer

echo "== Sending one test beat to each monitor"
failed=0
for job in morning-report night-notes vault-sync; do
  if bash "$heartbeat" "$job"; then echo "OK    $job"; else echo "FAIL  $job"; failed=1; fi
done
[ "$failed" -eq 0 ] || die "At least one monitor did not answer."
echo "== Done"
