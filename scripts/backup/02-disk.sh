#!/usr/bin/env bash
# Backup, step 2: check the 3 TB disk, erase it, and mount it at /srv/data.
# ERASES THE WHOLE DISK after you type ERASE. A disk already prepared by this script is
# never erased again. Run with: sudo bash backup/02-disk.sh
set -uo pipefail

disk_glob="${DISK_GLOB:-/dev/disk/by-id/ata-WDC_WD30EFRX}"
fstab="${FSTAB:-/etc/fstab}"
mount_dir="${MOUNT_DIR:-/srv/data}"
wait_seconds="${WAIT:-150}"
label=serverdata

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"

# Found by model name, because names like /dev/sda can change between boots.
matches=()
for d in "$disk_glob"*; do
  [[ $d == *-part* || ! -e $d ]] && continue
  matches+=("$d")
done
[ "${#matches[@]}" -eq 1 ] || die "Expected exactly one WD 3 TB disk, found ${#matches[@]}."
disk="${matches[0]}"
real="$(readlink -f "$disk")"
part="$disk-part1"

system_disks="$(lsblk -nsrpo NAME,TYPE "$(findmnt -no SOURCE /)" | awk '$2 == "disk" { print $1 }')"
[ -n "$system_disks" ] || die "Cannot tell which disk Ubuntu is on."
grep -qxF "$real" <<< "$system_disks" && die "$real holds Ubuntu. It will not be touched."
size="$(lsblk -bdno SIZE "$real")"
[ "$size" -gt 2900000000000 ] && [ "$size" -lt 3100000000000 ] || die "$real is not a 3 TB disk."

if [ -e "$part" ] && [ "$(blkid -o value -s LABEL "$part")" = "$label" ]; then
  echo "== The disk is already prepared. Nothing will be erased."
else
  [ -z "$(lsblk -nro MOUNTPOINTS "$real" | tr -d '[:space:]')" ] || die "The disk is in use (mounted)."

  command -v smartctl >/dev/null || apt-get install -y --no-install-recommends smartmontools ||
    die "Could not install smartmontools."
  echo "== Health check"
  health="$(smartctl -H "$disk")"
  echo "$health" | grep -E 'result|Status'
  grep -qE '(result|Status): (PASSED|OK)$' <<< "$health" || die "The disk reports bad health. Not erased."
  numbers="$(smartctl -A "$disk" | awk '$1 == 5 || $1 == 197 || $1 == 198')"
  echo "$numbers"
  [ -n "$numbers" ] || die "Could not read the disk's wear numbers. Not erased."
  awk '$10 + 0 != 0 { bad = 1 } END { exit bad }' <<< "$numbers" ||
    die "The disk has bad or pending sectors. Not erased. Show this to Claude."
  echo "== Short self test (about 2 minutes)"
  smartctl -t short "$disk" >/dev/null
  sleep "$wait_seconds"
  test_line="$(smartctl -l selftest "$disk" | grep -m 1 -E '^# *1 ')"
  echo "$test_line"
  grep -q 'Completed without error' <<< "$test_line" || die "The self test did not pass. Not erased."

  echo
  lsblk -o NAME,SIZE,MODEL,FSTYPE,LABEL "$real"
  echo "Everything on this disk will be erased. This cannot be undone."
  read -r -p "Type ERASE to continue: " answer
  [ "$answer" = ERASE ] || die "Nothing was erased."

  for old in "$disk"-part*; do
    [ -e "$old" ] && wipefs -a "$old"
  done
  wipefs -a "$disk" || die "Could not wipe the disk."
  parted -s "$disk" mklabel gpt mkpart "$label" ext4 1MiB 100% || die "Could not partition the disk."
  udevadm settle
  [ -e "$part" ] || die "The new partition did not appear."
  mkfs.ext4 -q -F -L "$label" -m 1 "$part" || die "Could not format the partition."
fi

uuid="$(blkid -o value -s UUID "$part")"
[ -n "$uuid" ] || die "The partition has no identifier."
mkdir -p "$mount_dir"
# Locks the empty folder, so nothing can be written to the system disk if this one is missing.
mountpoint -q "$mount_dir" || chattr +i "$mount_dir"

if ! grep -q "^UUID=$uuid " "$fstab"; then
  awk -v dir="$mount_dir" '$1 !~ /^#/ && $2 == dir { found = 1 } END { exit !found }' "$fstab" &&
    die "$fstab already mounts something else at $mount_dir."
  cp "$fstab" "$fstab.bak-$(date +%F-%H%M%S)" || die "Could not back up $fstab."
  echo "UUID=$uuid $mount_dir ext4 defaults,nofail,x-systemd.device-timeout=30s 0 2" >> "$fstab"
fi
systemctl daemon-reload
mountpoint -q "$mount_dir" || mount "$mount_dir" || die "Could not mount $mount_dir."
mountpoint -q "$mount_dir" || die "$mount_dir is not mounted."
install -d -m 700 "$mount_dir/backups"
install -d -m 755 "$mount_dir/media"
# Films are copied in by the person who runs this, without sudo.
[ -z "${SUDO_USER:-}" ] || chown "$SUDO_USER:" "$mount_dir/media"

df -h "$mount_dir"
echo "== Done"
