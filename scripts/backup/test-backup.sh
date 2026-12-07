#!/usr/bin/env bash
# Tests for backup.sh with fake tools. Nothing real is backed up, stopped or sent.
# Run: bash test-backup.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/backup.sh"
passed=0
failed=0

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/data" "$T/vault" "$T/books" "$T/settings" "$T/volume" "$T/state"
  echo "a long backup password" > "$T/pass"
  echo "NTFY_URL=http://ntfy.test/topic" > "$T/alerts.env"
  echo '[ -z "${FAKE_NOT_MOUNTED:-}" ]' | fake mountpoint
  echo 'printf "%s\n" "$*" >> "$T/alerts.log"' | fake curl
  fake restic <<'EOF'
echo "restic $*" >> "$T/calls"
case "$1" in
  cat) exit "${FAKE_REPO_EXIT:-0}" ;;
  backup) echo "snapshot abc123 saved"; exit "${FAKE_BACKUP_EXIT:-0}" ;;
  forget) exit "${FAKE_FORGET_EXIT:-0}" ;;
  check) exit "${FAKE_CHECK_EXIT:-0}" ;;
esac
EOF
  # uptime-kuma and kavita run, jellyfin is stopped.
  fake docker <<'EOF'
echo "docker $*" >> "$T/calls"
case "$1 $2" in
  "inspect -f") case "$4" in uptime-kuma|kavita) echo true ;; jellyfin) echo false ;; *) exit 1 ;; esac ;;
  "volume inspect") [ "$5" = homeserver-apps_uptime-kuma-data ] && echo "$T/volume" ;;
  "start "*) [ "$2" != "${FAKE_NO_START:-}" ] ;;
esac
EOF
}

run() {
  env T="$T" PATH="$T/bin:$PATH" DATA_MOUNT="$T/data" PASS_FILE="$T/pass" STATE_DIR="$T/state" \
    ALERTS_ENV="$T/alerts.env" BACKUP_PATHS="$T/vault $T/books $T/settings" REQUIRED_PATH="$T/vault" \
    TODAY="${DAY:-2026-12-02}" bash "$script" "$@" > "$T/run.log" 2>&1
}

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_file() { [ ! -e "$1" ]; }
never() { ! grep -qE "$1" "$T/calls" 2>/dev/null; }
line_of() { grep -nE -m 1 "$1" "$T/calls" | cut -d: -f1; }
before() { local a b; a="$(line_of "$1")"; b="$(line_of "$2")"; [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; }
failed_with() { # exit code, reason
  check "exit not 0" test "$1" -ne 0
  check "status" has "$T/state/last.txt" "FAILED"
  check "alert" has "$T/alerts.log" "Backup FAILED"
  check "reason: $2" has "$T/alerts.log" "$2"
}

backs_up_the_vault_books_settings_and_monitor_data() {
  run; check "exit 0" test $? -eq 0
  check "vault" grep -qF "$T/vault" "$T/calls"
  check "books" grep -qF "$T/books" "$T/calls"
  check "settings" grep -qF "$T/settings" "$T/calls"
  check "monitor data" grep -qF "$T/volume" "$T/calls"
  check "tag" grep -q "^restic backup .*--tag nightly" "$T/calls"
}
leaves_out_the_password_and_caches() {
  run
  check "password" grep -qF -- "--exclude $T/pass" "$T/calls"
  check "jellyfin cache" grep -qF -- "--exclude /var/lib/homeserver/jellyfin/cache" "$T/calls"
  check "night copies" grep -qF -- "--exclude /var/lib/homeserver/night" "$T/calls"
}
skips_a_folder_that_does_not_exist() {
  rm -r "$T/books"; run; check "exit 0" test $? -eq 0
  check "not passed on" bash -c '! grep "^restic backup" "$1" | grep -qF "$2"' _ "$T/calls" "$T/books"
}
stops_without_the_vault() { rm -r "$T/vault"; run; failed_with $? "missing"; check "no backup" never "^restic backup"; }
never_writes_when_the_disk_is_not_mounted() { FAKE_NOT_MOUNTED=1 run; failed_with $? "not mounted"; check "no restic" never "^restic"; check "apps untouched" never "^docker stop"; }
stops_without_a_password() { rm "$T/pass"; run; failed_with $? "password"; check "no backup" never "^restic backup"; }
stops_when_the_storage_cannot_be_opened() { FAKE_REPO_EXIT=1 run; failed_with $? "cannot be opened"; check "apps untouched" never "^docker stop"; }
pauses_running_apps_around_the_copy() {
  run
  check "stopped first" before "^docker stop uptime-kuma" "^restic backup"
  check "started after" before "^restic backup" "^docker start uptime-kuma"
  check "kavita too" has "$T/calls" "docker start kavita"
}
leaves_a_stopped_app_stopped() { run; check "not stopped" never "^docker stop jellyfin"; check "not started" never "^docker start jellyfin"; }
restarts_apps_even_when_the_copy_fails() {
  FAKE_BACKUP_EXIT=1 run; failed_with $? "could not be saved"
  check "kuma back" has "$T/calls" "docker start uptime-kuma"
  check "kavita back" has "$T/calls" "docker start kavita"
}
an_incomplete_copy_counts_as_failure() { FAKE_BACKUP_EXIT=3 run; failed_with $? "could not be saved"; }
says_when_an_app_does_not_restart() { FAKE_NO_START=kavita run; failed_with $? "did not restart: kavita"; }
keeps_the_agreed_versions() {
  run
  check "forget" has "$T/calls" "restic forget --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune"
}
removes_nothing_after_a_failed_copy() { FAKE_BACKUP_EXIT=1 run; check "no forget" never "^restic forget"; }
reports_a_failed_cleanup() { FAKE_FORGET_EXIT=1 run; failed_with $? "Old versions"; }
checks_the_storage_on_the_first_of_the_month() { DAY=2026-12-01 run; check "check" has "$T/calls" "restic check"; }
skips_the_check_on_other_days() { run; check "no check" never "^restic check"; }
reports_a_failed_check() { DAY=2026-12-01 FAKE_CHECK_EXIT=1 run; failed_with $? "integrity"; }
success_is_recorded_and_quiet() {
  run; check "exit 0" test $? -eq 0
  check "status" has "$T/state/last.txt" "OK 2026-12-02"
  check "snapshot" has "$T/state/last.txt" "abc123"
  check "no alert" no_file "$T/alerts.log"
}

for t in backs_up_the_vault_books_settings_and_monitor_data leaves_out_the_password_and_caches \
         skips_a_folder_that_does_not_exist stops_without_the_vault never_writes_when_the_disk_is_not_mounted \
         stops_without_a_password stops_when_the_storage_cannot_be_opened pauses_running_apps_around_the_copy \
         leaves_a_stopped_app_stopped restarts_apps_even_when_the_copy_fails an_incomplete_copy_counts_as_failure \
         says_when_an_app_does_not_restart keeps_the_agreed_versions removes_nothing_after_a_failed_copy \
         reports_a_failed_cleanup checks_the_storage_on_the_first_of_the_month skips_the_check_on_other_days \
         reports_a_failed_check success_is_recorded_and_quiet; do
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
