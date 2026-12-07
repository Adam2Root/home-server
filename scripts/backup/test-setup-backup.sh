#!/usr/bin/env bash
# Tests for setup-backup.sh with fake tools. Nothing real is installed or backed up.
# Run: bash test-setup-backup.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/setup-backup.sh"
passed=0
failed=0

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/data/backups" "$T/vault" "$T/etc" "$T/units" "$T/app" "$T/src/backup" "$T/src/guard"
  echo "vault rules" > "$T/vault/CLAUDE.md"
  cp "$here/setup-backup.sh" "$T/src/backup/" 2>/dev/null
  echo '#!/usr/bin/env bash
echo "backup run" >> "$T/calls"; exit "${FAKE_BACKUP_EXIT:-0}"' > "$T/src/backup/backup.sh"
  echo '#!/usr/bin/env bash
echo "guard installed" >> "$T/calls"' > "$T/src/guard/install.sh"
  echo 'echo 0' | fake id
  echo '[ -z "${FAKE_NOT_MOUNTED:-}" ]' | fake mountpoint
  echo 'echo "apt-get $*" >> "$T/calls"' | fake apt-get
  echo 'echo "systemctl $*" >> "$T/calls"' | fake systemctl
  # The repository exists once "init" has run. "restore" writes back the test file.
  fake restic <<'EOF'
echo "restic $*" >> "$T/calls"
case "$1" in
  cat) [ -e "$T/repo-made" ] || [ -n "${FAKE_REPO_EXISTS:-}" ] ;;
  init) : > "$T/repo-made" ;;
  restore)
    target=""; include=""; prev=""
    for a in "$@"; do [ "$prev" = "--target" ] && target="$a"; [ "$prev" = "--include" ] && include="$a"; prev="$a"; done
    mkdir -p "$target$(dirname "$include")"
    if [ -n "${FAKE_BAD_RESTORE:-}" ]; then echo broken > "$target$include"; else cp "$include" "$target$include"; fi ;;
  stats) echo "Total Size: 120 MiB" ;;
esac
EOF
}

run() { # the two typed passwords
  printf '%s\n' "$1" "${2-$1}" | env T="$T" PATH="$T/bin:$PATH" DATA_MOUNT="$T/data" PASS_FILE="$T/etc/backup.pass" \
    APP_DIR="$T/app" UNIT_DIR="$T/units" VAULT_DIR="$T/vault" bash "$T/src/backup/setup-backup.sh" > "$T/run.log" 2>&1
}
good="correct horse battery"

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_file() { [ ! -e "$1" ]; }
never() { ! grep -qE "$1" "$T/calls" 2>/dev/null; }
timer_off() { never "^systemctl enable"; }

sets_up_and_proves_a_restore() {
  run "$good"; check "exit 0" test $? -eq 0
  check "storage made" has "$T/calls" "restic init"
  check "first backup" has "$T/calls" "backup run"
  check "restore" grep -q "^restic restore latest" "$T/calls"
  check "says so" has "$T/run.log" "OK    a restored file matches the original"
  check "timer on" has "$T/calls" "systemctl enable --now backup.timer"
}
installs_a_0100_timer_that_never_catches_up() {
  run "$good"
  check "time" has "$T/units/backup.timer" "OnCalendar=*-*-* 01:00:00"
  check "no catch-up" has "$T/units/backup.timer" "Persistent=false"
  check "service runs it" has "$T/units/backup.service" "ExecStart=$T/app/backup/backup.sh"
  check "guarded" has "$T/calls" "guard installed"
}
saves_the_password_for_root_only() {
  run "$good"
  check "saved" has "$T/etc/backup.pass" "$good"
  check "private" test "$(stat -c %a "$T/etc/backup.pass" 2>/dev/null)" = 600 -o "$(uname -o 2>/dev/null)" = Msys
}
passwords_must_match() { run "$good" "something else!"; check "exit not 0" test $? -ne 0; check "nothing saved" no_file "$T/etc/backup.pass"; check "reason" has "$T/run.log" "do not match"; }
refuses_a_short_password() { run "short"; check "exit not 0" test $? -ne 0; check "nothing saved" no_file "$T/etc/backup.pass"; check "reason" has "$T/run.log" "at least 12"; }
keeps_an_existing_password() {
  echo "the old password" > "$T/etc/backup.pass"
  run "ignored ignored" ; check "exit 0" test $? -eq 0
  check "unchanged" has "$T/etc/backup.pass" "the old password"
}
does_not_recreate_existing_storage() { FAKE_REPO_EXISTS=1 run "$good"; check "no init" never "^restic init"; }
stops_when_the_disk_is_not_mounted() {
  FAKE_NOT_MOUNTED=1 run "$good"; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "not mounted"
  check "nothing installed" never "^(apt-get|restic)"
}
a_failed_first_backup_leaves_the_timer_off() { FAKE_BACKUP_EXIT=1 run "$good"; check "exit not 0" test $? -ne 0; check "timer off" timer_off; }
a_bad_restore_leaves_the_timer_off() {
  FAKE_BAD_RESTORE=1 run "$good"; check "exit not 0" test $? -ne 0
  check "reason" has "$T/run.log" "does not match"
  check "timer off" timer_off
}

for t in sets_up_and_proves_a_restore installs_a_0100_timer_that_never_catches_up saves_the_password_for_root_only \
         passwords_must_match refuses_a_short_password keeps_an_existing_password does_not_recreate_existing_storage \
         stops_when_the_disk_is_not_mounted a_failed_first_backup_leaves_the_timer_off a_bad_restore_leaves_the_timer_off; do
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
