#!/usr/bin/env bash
# Tests for 03-disk-test.sh with fake disk tools. No real disk is touched.
# Run: bash test-03-disk-test.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/03-disk-test.sh"
passed=0
failed=0

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/dev" "$T/state"
  disk="$T/dev/ata-WDC_WD30EFRX-68E_TEST"
  : > "$disk"
  echo "NTFY_URL=http://ntfy.test/topic" > "$T/alerts.env"
  echo 'echo 0' | fake id
  echo 'echo /dev/mapper/root' | fake findmnt
  fake lsblk <<'EOF'
case "$*" in
  *-nsrpo*) echo "${FAKE_ROOTDISK:-/dev/nvme0n1} disk" ;;
  *-bdno*) echo 3000592982016 ;;
  *-nro\ MOUNTPOINTS*) echo "${FAKE_MOUNTED:-}" ;;
  *) echo "NAME SIZE" ;;
esac
EOF
  # Before badblocks runs the disk has 62 pending sectors; afterwards FAKE_* decide.
  fake smartctl <<'EOF'
if [ -e "$T/badblocks-ran" ]; then r="${FAKE_REALLOC:-0}"; p="${FAKE_PENDING:-0}"; else r=0; p=62; fi
echo "  5 Reallocated_Sector_Ct 0x0033 200 200 140 Pre-fail Always - $r"
echo "  9 Power_On_Hours 0x0032 070 070 000 Old_age Always - 22000"
echo "197 Current_Pending_Sector 0x0032 200 200 000 Old_age Always - $p"
echo "198 Offline_Uncorrectable 0x0030 200 200 000 Old_age Offline - 0"
EOF
  fake badblocks <<'EOF'
echo "badblocks $*" >> "$T/calls"
: > "$T/badblocks-ran"
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
: > "$out"
[ -n "${FAKE_BADBLOCK:-}" ] && echo "$FAKE_BADBLOCK" > "$out"
printf '  12.00%% done, 1:00:00 elapsed\b\b\b\b' >&2
exit "${FAKE_BADBLOCKS_EXIT:-0}"
EOF
  fake systemd-run <<'EOF'
echo "systemd-run $*" >> "$T/calls"
EOF
  fake systemctl <<'EOF'
[ -n "${FAKE_RUNNING:-}" ]
EOF
  fake curl <<'EOF'
printf '%s\n' "$*" >> "$T/alerts.log"
EOF
}

run() { # typed answer, then script arguments
  local answer="$1"; shift
  printf '%s\n' "$answer" | env T="$T" PATH="$T/bin:$PATH" DISK_GLOB="$T/dev/ata-WDC_WD30EFRX" \
    STATE_DIR="$T/state" INSTALL_DIR="$T/opt" ALERTS_ENV="$T/alerts.env" \
    bash "$script" "$@" > "$T/run.log" 2>&1
}

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
not_started() { check "not started" bash -c '! grep -qE "^(systemd-run|badblocks)" "$1" 2>/dev/null' _ "$T/calls"; }

starts_in_the_background_after_ERASE() {
  run ERASE; check "exit 0" test $? -eq 0
  check "background unit" has "$T/calls" "--unit=disk-test"
  check "worker mode" has "$T/calls" "--worker"
  check "script installed" test -f "$T/opt/disk-test.sh"
  check "test not run in front" bash -c '! grep -q "^badblocks" "$1"' _ "$T/calls"
}
other_answer_starts_nothing() {
  run no; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "Nothing was erased"
  not_started
}
never_tests_the_system_disk() {
  FAKE_ROOTDISK="$disk" run ERASE; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "holds Ubuntu"
  not_started
}
refuses_a_mounted_disk() {
  FAKE_MOUNTED=/srv/data run ERASE; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "in use"
  not_started
}
refuses_to_start_twice() {
  FAKE_RUNNING=1 run ERASE; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "already running"
  not_started
}
clean_disk_passes() {
  run x --worker; check "exit 0" test $? -eq 0
  check "write and verify" has "$T/calls" "badblocks -wsv"
  check "verdict" has "$T/state/result.txt" "PASSED"
  check "before and after" bash -c 'grep -q "pending 62 -> 0" "$1"' _ "$T/state/result.txt"
  check "age shown" has "$T/state/result.txt" "22000 hours"
  check "alert" has "$T/alerts.log" "Disk test passed"
}
sectors_still_pending_fail() {
  FAKE_PENDING=8 run x --worker; check "exit not 0" test $? -ne 0
  check "verdict" has "$T/state/result.txt" "FAILED"
  check "alert" has "$T/alerts.log" "do not use"
}
a_bad_block_fails() {
  FAKE_BADBLOCK=12345 run x --worker; check "exit not 0" test $? -ne 0
  check "verdict" has "$T/state/result.txt" "FAILED"
}
a_crashed_test_fails() {
  FAKE_BADBLOCKS_EXIT=1 run x --worker; check "exit not 0" test $? -ne 0
  check "verdict" has "$T/state/result.txt" "FAILED"
}
replaced_sectors_mean_caution() {
  FAKE_REALLOC=62 run x --worker; check "exit 0" test $? -eq 0
  check "verdict" has "$T/state/result.txt" "CAUTION"
  check "count" has "$T/state/result.txt" "replaced 0 -> 62"
  check "alert" has "$T/alerts.log" "caution"
}
status_shows_progress() {
  printf 'Testing\n  12.00%% done\b\b\b' > "$T/state/progress.log"
  run x --status; check "exit 0" test $? -eq 0
  check "percent" has "$T/run.log" "12.00% done"
}

for t in starts_in_the_background_after_ERASE other_answer_starts_nothing never_tests_the_system_disk \
         refuses_a_mounted_disk refuses_to_start_twice clean_disk_passes sectors_still_pending_fail \
         a_bad_block_fails a_crashed_test_fails replaced_sectors_mean_caution status_shows_progress; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  [ -f "$script" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" 2>/dev/null | head -n 6; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
