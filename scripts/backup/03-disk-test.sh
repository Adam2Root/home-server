#!/usr/bin/env bash
# Writes every sector of the 3 TB disk and reads it back. ERASES THE WHOLE DISK.
# Runs in the background for about 15 hours and sends a phone alert with the verdict.
# Start:    sudo bash backup/03-disk-test.sh
# Progress: sudo bash backup/03-disk-test.sh --status
set -uo pipefail

disk_glob="${DISK_GLOB:-/dev/disk/by-id/ata-WDC_WD30EFRX}"
state="${STATE_DIR:-/var/lib/homeserver/disk-test}"
install_dir="${INSTALL_DIR:-/opt/homeserver}"
alerts_env="${ALERTS_ENV:-/etc/homeserver/alerts.env}"
mode="${1:-start}"

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"

if [ "$mode" = --status ]; then
  if [ -f "$state/result.txt" ]; then
    cat "$state/result.txt"
  elif [ -f "$state/progress.log" ]; then
    tr '\b' '\n' < "$state/progress.log" | grep -v '^[[:space:]]*$' | tail -n 2
  else
    echo "No test has been started."
  fi
  exit 0
fi

# Found by model name, because names like /dev/sda can change between boots.
matches=()
for d in "$disk_glob"*; do
  [[ $d == *-part* || ! -e $d ]] && continue
  matches+=("$d")
done
[ "${#matches[@]}" -eq 1 ] || die "Expected exactly one WD 3 TB disk, found ${#matches[@]}."
disk="${matches[0]}"
real="$(readlink -f "$disk")"
system_disks="$(lsblk -nsrpo NAME,TYPE "$(findmnt -no SOURCE /)" | awk '$2 == "disk" { print $1 }')"
[ -n "$system_disks" ] || die "Cannot tell which disk Ubuntu is on."
grep -qxF "$real" <<< "$system_disks" && die "$real holds Ubuntu. It will not be touched."
size="$(lsblk -bdno SIZE "$real")"
[ "$size" -gt 2900000000000 ] && [ "$size" -lt 3100000000000 ] || die "$real is not a 3 TB disk."
[ -z "$(lsblk -nro MOUNTPOINTS "$real" | tr -d '[:space:]')" ] || die "The disk is in use (mounted)."

# The raw value of one SMART row, or "?" if it cannot be read.
smart() {
  smartctl -A "$disk" | awk -v id="$1" '$1 == id { print $10 + 0; found = 1 } END { if (!found) print "?" }'
}

if [ "$mode" = --worker ]; then
  mkdir -p "$state"
  replaced0="$(smart 5)"; pending0="$(smart 197)"; hours="$(smart 9)"
  badblocks -wsv -b 4096 -c 4096 -t 0x00 -o "$state/bad-blocks.txt" "$disk" > "$state/progress.log" 2>&1
  code=$?
  replaced="$(smart 5)"; pending="$(smart 197)"; unreadable="$(smart 198)"
  bad="$(grep -c . "$state/bad-blocks.txt" 2>/dev/null)"

  if [ "$code" -ne 0 ] || [ "${bad:-1}" != 0 ] || [ "$pending" != 0 ] || [ "$unreadable" != 0 ] || [ "$replaced" = "?" ]; then
    verdict=FAILED; title="Disk test failed: do not use it"
  elif [ "$replaced" != 0 ]; then
    verdict=CAUTION; title="Disk test passed with caution"
  else
    verdict=PASSED; title="Disk test passed"
  fi
  {
    echo "Disk test: $verdict"
    echo "bad blocks found: ${bad:-unknown} (test exit code $code)"
    echo "sectors replaced $replaced0 -> $replaced"
    echo "sectors pending $pending0 -> $pending"
    echo "sectors unreadable now: $unreadable"
    echo "disk age: $hours hours"
    echo "finished: $(date '+%F %H:%M')"
  } > "$state/result.txt"

  NTFY_URL=""
  # shellcheck disable=SC1090
  [ -r "$alerts_env" ] && . "$alerts_env"
  [ -n "$NTFY_URL" ] && curl -fsS --max-time 30 -H "Title: $title" \
    --data-raw "$(cat "$state/result.txt")" "$NTFY_URL" >/dev/null
  [ "$verdict" != FAILED ]
  exit
fi

systemctl is-active --quiet disk-test && die "A test is already running. See: $0 --status"
lsblk -o NAME,SIZE,MODEL,FSTYPE,LABEL "$real"
echo "This test erases everything on the disk above. It cannot be undone."
echo "It runs about 15 hours. Keep the server switched on until the phone alert arrives."
read -r -p "Type ERASE to start: " answer
[ "$answer" = ERASE ] || die "Nothing was erased."

mkdir -p "$install_dir" "$state" || die "Cannot create folders."
cp "$0" "$install_dir/disk-test.sh" || die "Cannot install the test script."
rm -f "$state/result.txt" "$state/progress.log"
systemd-run --unit=disk-test --collect /bin/bash "$install_dir/disk-test.sh" --worker ||
  die "Could not start the background test."
echo "== Started. You can close this window. Progress: sudo bash $0 --status"
