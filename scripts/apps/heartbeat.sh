#!/usr/bin/env bash
# Tells Uptime Kuma that a job is alive.
# Usage: heartbeat.sh morning-report | night-notes | vault-sync
set -uo pipefail
env_file="${MONITORS_ENV:-/etc/homeserver/monitors.env}"

case "${1:-}" in
  morning-report) key=PUSH_MORNING_REPORT ;;
  night-notes) key=PUSH_NIGHT_NOTES ;;
  vault-sync)
    key=PUSH_VAULT_SYNC
    systemctl is-active --quiet obsidian-sync || { echo "Vault sync is not running."; exit 0; }
    ;;
  *) echo "Unknown job: ${1:-}" >&2; exit 2 ;;
esac

[ -r "$env_file" ] || { echo "Monitors are not set up yet."; exit 0; }
url="$(sed -n "s/^$key=//p" "$env_file" | head -n 1)"   # read as text, never executed
[ -n "$url" ] || { echo "No address for $1."; exit 0; }
[[ $url =~ ^http://[0-9.]+:3001/api/push/[A-Za-z0-9_-]+$ ]] ||
  { echo "The address for $1 is not an Uptime Kuma push address." >&2; exit 1; }
curl -fsS --max-time 20 -o /dev/null "$url?status=up&msg=OK"
