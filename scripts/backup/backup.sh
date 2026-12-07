#!/usr/bin/env bash
# Nightly encrypted backup to the data disk. The apps are paused during the copy, so their
# databases are saved whole. Old versions are removed only after a complete new one.
# Usage: backup.sh [--check]     (--check also verifies the storage, as on the 1st of a month)
set -uo pipefail

data="${DATA_MOUNT:-/srv/data}"
repo="${REPO:-$data/backups/restic}"
pass_file="${PASS_FILE:-/etc/homeserver/backup.pass}"
state="${STATE_DIR:-/var/lib/homeserver/backup}"
alerts_env="${ALERTS_ENV:-/etc/homeserver/alerts.env}"
required="${REQUIRED_PATH:-/srv/vault}"
read -r -a wanted <<< "${BACKUP_PATHS:-/srv/vault /srv/library/books /var/lib/homeserver /opt/homeserver /etc}"
volumes=(homeserver-apps_uptime-kuma-data)
apps=(uptime-kuma jellyfin kavita)
today="${TODAY:-$(date +%F)}"

mkdir -p "$state" && chmod 755 "$state"
record() { printf '%s\n' "$1" > "$state/last.txt" && chmod 644 "$state/last.txt"; }
fail() {
  echo "FAILED: $1" >&2
  record "FAILED $today $(date +%H:%M) $1"
  NTFY_URL=""
  # shellcheck disable=SC1090
  [ -r "$alerts_env" ] && . "$alerts_env"
  [ -n "$NTFY_URL" ] && curl -fsS --max-time 30 -H "Title: Backup FAILED" --data-raw "$1" "$NTFY_URL" >/dev/null
  exit 1
}

if command -v flock >/dev/null; then
  exec 9> "$state/lock"
  flock -n 9 || { echo "A backup is already running."; exit 0; }
fi

# Without the disk, the folder is an empty one on the system drive: never write there.
mountpoint -q "$data" || fail "The backup disk is not mounted. Nothing was backed up."
[ -s "$pass_file" ] || fail "The backup password file is missing. Run setup-backup.sh."
[ -e "$required" ] || fail "The vault folder is missing: $required"
export RESTIC_REPOSITORY="$repo" RESTIC_PASSWORD_FILE="$pass_file"
restic cat config >/dev/null 2>&1 || fail "The backup storage cannot be opened."

paths=()
for path in "${wanted[@]}"; do
  if [ -e "$path" ]; then paths+=("$path"); else echo "Not there, skipped: $path"; fi
done
for volume in "${volumes[@]}"; do
  folder="$(docker volume inspect -f '{{.Mountpoint}}' "$volume" 2>/dev/null)"
  [ -n "$folder" ] && paths+=("$folder")
done

stopped=()
restart_apps() {
  local app broken=""
  for app in "${stopped[@]}"; do docker start "$app" >/dev/null || broken="$broken $app"; done
  stopped=()
  [ -z "$broken" ] || fail "An app did not restart:$broken"
}
trap 'restart_apps' EXIT
for app in "${apps[@]}"; do
  if [ "$(docker inspect -f '{{.State.Running}}' "$app" 2>/dev/null)" = true ]; then
    stopped+=("$app")
    docker stop "$app" >/dev/null || fail "Could not pause $app for the copy."
  fi
done

output="$(restic backup "${paths[@]}" --tag nightly \
  --exclude "$pass_file" --exclude /var/lib/homeserver/night \
  --exclude /var/lib/homeserver/jellyfin/cache --exclude /var/lib/homeserver/kavita/config/cache 2>&1)"
code=$?
echo "$output"
restart_apps
trap - EXIT
# Exit code 3 means some files could not be read: the copy is incomplete.
[ "$code" -eq 0 ] || fail "The files could not be saved completely (restic exit $code): $(tail -n 3 <<< "$output")"

restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune || fail "Old versions could not be removed."
if [ "${today##*-}" = 01 ] || [ "${1:-}" = "--check" ]; then
  restic check || fail "The storage failed its integrity check."
fi

snapshot="$(grep -oE 'snapshot [0-9a-f]+ saved' <<< "$output" | awk '{print $2}')"
record "OK $today $(date +%H:%M) snapshot ${snapshot:-unknown}"
echo "Backup done."
