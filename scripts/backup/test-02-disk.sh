#!/usr/bin/env bash
# Tests for 02-disk.sh with fake disk tools. No real disk is touched.
# Run: bash test-02-disk.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/02-disk.sh"
passed=0
failed=0

fake() { cat > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/dev"
  disk="$T/dev/ata-WDC_WD30EFRX-68E_TEST"
  : > "$disk"; : > "$disk-part1"; : > "$disk-part2"
  printf 'UUID=sys / ext4 defaults 0 1\n' > "$T/fstab"
  printf '#!/usr/bin/env bash
echo 0
' | fake id
  printf '#!/usr/bin/env bash
echo /dev/mapper/root
' | fake findmnt
  fake lsblk <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *-nsrpo*) echo "${FAKE_ROOTDISK:-/dev/nvme0n1} disk" ;;
  *-bdno*) echo "${FAKE_SIZE:-3000592982016}" ;;
  *-nro\ MOUNTPOINTS*) echo "${FAKE_MOUNTED:-}" ;;
  *) echo "NAME SIZE FSTYPE" ;;
esac
EOF
  fake blkid <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *LABEL*) echo "${FAKE_LABEL:-}" ;;
  *UUID*) echo "1111-2222" ;;
esac
EOF
  fake smartctl <<'EOF'
#!/usr/bin/env bash
case "$1" in
  -H) echo "SMART overall-health self-assessment test result: ${FAKE_HEALTH:-PASSED}" ;;
  -A) echo "  5 Reallocated_Sector_Ct 0x0033 200 200 140 Pre-fail Always - ${FAKE_REALLOC:-0}"
      echo "197 Current_Pending_Sector 0x0032 200 200 000 Old_age Always - 0"
      echo "198 Offline_Uncorrectable 0x0030 200 200 000 Old_age Offline - 0" ;;
  -l) echo "# 1  Short offline       ${FAKE_SELFTEST:-Completed without error}       00%     100   -" ;;
esac
EOF
  for tool in wipefs mkfs.ext4 chattr systemctl udevadm chown; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$T/calls"\n' "$tool" | fake "$tool"
  done
  printf '#!/usr/bin/env bash\necho "parted $*" >> "$T/calls"\n: > "$2-part1"\n' | fake parted
  printf '#!/usr/bin/env bash\necho "mount $*" >> "$T/calls"\n: > "$T/mounted"\n' | fake mount
  printf '#!/usr/bin/env bash\n[ -e "$T/mounted" ]\n' | fake mountpoint
}

run() { # typed answer
  printf '%s\n' "${1-ERASE}" | env T="$T" PATH="$T/bin:$PATH" DISK_GLOB="$T/dev/ata-WDC_WD30EFRX" \
    FSTAB="$T/fstab" MOUNT_DIR="$T/data" WAIT=0 bash "$script" > "$T/run.log" 2>&1
}

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
called() { grep -q "^$1" "$T/calls"; }
not_erased() {
  check "no wipe" bash -c '! grep -qE "^(wipefs|parted|mkfs)" "$1" 2>/dev/null' _ "$T/calls"
}
refused() { # exit code, text the reason must contain
  check "exit not 0" test "$1" -ne 0; not_erased
  check "reason: $2" grep -qF -- "$2" "$T/run.log"
  check "fstab unchanged" test "$(wc -l < "$T/fstab")" -eq 1
}

erases_formats_and_mounts_after_ERASE() {
  run ERASE; check "exit 0" test $? -eq 0
  check "wiped" called wipefs
  check "partitioned" called parted
  check "formatted with label" grep -q "^mkfs.ext4 .*-L serverdata" "$T/calls"
  check "boots without the disk" grep -qF "UUID=1111-2222 $T/data ext4 defaults,nofail" "$T/fstab"
  check "empty mount folder locked" called "chattr +i"
  check "mounted" called mount
  check "backup folder" test -d "$T/data/backups"
  check "fstab copy kept" bash -c 'ls "$1"/fstab.bak-*' _ "$T"
}
media_folder_belongs_to_the_installer() {
  SUDO_USER=owner run ERASE; check "exit 0" test $? -eq 0
  check "films folder" grep -qx "chown owner: $T/data/media" "$T/calls"
  check "backups stay with the system" bash -c '! grep -q "chown.*backups" "$1"' _ "$T/calls"
}
any_other_answer_erases_nothing() { run yes; refused $? "Nothing was erased"; }
lowercase_is_not_enough() { run erase; refused $? "Nothing was erased"; }
stops_when_the_disk_is_missing() { rm "$disk"*; run; refused $? "found 0"; }
stops_when_two_disks_match() { : > "$T/dev/ata-WDC_WD30EFRX-68E_OTHER"; run; refused $? "found 2"; }
never_touches_the_system_disk() { FAKE_ROOTDISK="$disk" run; refused $? "holds Ubuntu"; }
stops_on_unexpected_size() { FAKE_SIZE=1000204886016 run; refused $? "not a 3 TB disk"; }
stops_when_the_disk_is_in_use() { FAKE_MOUNTED=/mnt/x run; refused $? "in use"; }
stops_on_failed_health() { FAKE_HEALTH=FAILED! run; refused $? "bad health"; }
stops_on_bad_sectors() { FAKE_REALLOC=8 run; refused $? "bad or pending sectors"; }
stops_on_failed_self_test() { FAKE_SELFTEST="Completed: read failure" run; refused $? "self test did not pass"; }
a_prepared_disk_is_never_erased_again() {
  FAKE_LABEL=serverdata run nothing; check "exit 0" test $? -eq 0
  not_erased
  rm "$T/mounted"
  FAKE_LABEL=serverdata run nothing; check "second run ok" test $? -eq 0
  check "one fstab entry" test "$(grep -c 1111-2222 "$T/fstab")" -eq 1
}
stops_if_another_disk_already_uses_the_folder() {
  echo "UUID=other $T/data ext4 defaults 0 2" >> "$T/fstab"
  FAKE_LABEL=serverdata run; check "exit not 0" test $? -ne 0
  check "reason" grep -qF "already mounts something else" "$T/run.log"
  check "not added" bash -c '! grep -q 1111-2222 "$1"' _ "$T/fstab"
}

for t in erases_formats_and_mounts_after_ERASE media_folder_belongs_to_the_installer any_other_answer_erases_nothing lowercase_is_not_enough \
         stops_when_the_disk_is_missing stops_when_two_disks_match never_touches_the_system_disk \
         stops_on_unexpected_size stops_when_the_disk_is_in_use stops_on_failed_health stops_on_bad_sectors \
         stops_on_failed_self_test a_prepared_disk_is_never_erased_again \
         stops_if_another_disk_already_uses_the_folder; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  # A missing script must not count as a correct refusal.
  [ -f "$script" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" | head -n 6; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
