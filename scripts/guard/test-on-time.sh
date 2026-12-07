#!/usr/bin/env bash
# Tests for on-time.sh and its installer, with fake system tools. No network, no real alerts.
# Run: bash test-on-time.sh
here="$(cd "$(dirname "$0")" && pwd)"
guard="$here/on-time.sh"
passed=0
failed=0

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/units" "$T/app" "$T/reports"
  echo "NTFY_URL=http://ntfy.test/topic" > "$T/alerts.env"
  echo 'echo "${FAKE_SYNCED:-yes}"' | fake timedatectl
  echo 'printf "%s\n" "$*" >> "$T/alerts.log"; exit "${FAKE_CURL_EXIT:-0}"' | fake curl
  echo 'echo 0' | fake id
  # "show" answers with what the drop-in file says, unless the test hides it.
  fake systemctl <<'EOF'
echo "systemctl $*" >> "$T/calls"
if [ "$1" = show ] && [ -z "${FAKE_NOT_LOADED:-}" ]; then cat "$T/units/$2.d/on-time.conf" 2>/dev/null; fi
exit 0
EOF
  echo '[ -n "${FAKE_NO_SKIP:-}" ] || echo "SKIPPED: Morning report: it is 12:00, not 07:30"' | fake journalctl
}

with_env() { env T="$T" PATH="$T/bin:$PATH" ALERTS_ENV="$T/alerts.env" UNIT_DIR="$T/units" APP_DIR="$T/app" \
  REPORT_DIR="$T/reports" TODAY=2026-12-01 "$@" > "$T/run.log" 2>&1; }
at() { local now="$1"; shift; with_env env NOW="$now" bash "$guard" "$@"; }
install_guard() { with_env env NOW="${NOW_FOR_TEST:-12:00}" bash "$here/install.sh"; }
units() { for u in "$@"; do : > "$T/units/$u.service"; done; }

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_file() { [ ! -e "$1" ]; }
starts() { at "$1" "Night notes" 02:00; check "starts at $1" test $? -eq 0; check "no alert" no_file "$T/alerts.log"; }
skips() { at "$1" "Night notes" 02:00; check "skips at $1" test $? -eq 1; check "says so" has "$T/run.log" "SKIPPED"; }

starts_at_the_set_time() { starts 02:00; }
starts_shortly_after_the_set_time() { starts 02:14; }
skips_once_the_window_is_over() { skips 02:15; }
skips_before_the_set_time() { skips 01:59; }
skips_the_clock_jump_case() {
  skips 16:28
  check "alert title" has "$T/alerts.log" "Night notes skipped"
  check "reason" has "$T/alerts.log" "it is 16:28, not 02:00"
}
skips_when_the_clock_is_not_synchronized() {
  FAKE_SYNCED=no at 02:00 "Night notes" 02:00; check "skips" test $? -eq 1
  check "reason" has "$T/alerts.log" "not synchronized"
}
reads_times_with_leading_zeros() { at 08:09 "Report" 08:08; check "starts" test $? -eq 0; }
handles_a_window_across_midnight() { at 00:05 "Late job" 23:55; check "starts" test $? -eq 0; }
still_skips_when_the_alert_cannot_be_sent() { FAKE_CURL_EXIT=7 at 16:28 "Night notes" 02:00; check "skips" test $? -eq 1; }
quiet_mode_sends_no_alert() { QUIET=1 at 16:28 "Night notes" 02:00; check "skips" test $? -eq 1; check "no alert" no_file "$T/alerts.log"; }
a_wrong_setting_fails_loudly() {
  at 02:00 "Night notes" 2am; check "unit failure code" test $? -eq 255
  at 02:00 "" 02:00; check "unit failure code" test $? -eq 255
}

installs_a_condition_for_each_job() {
  units night-notes morning-report
  install_guard; check "exit 0" test $? -eq 0
  check "guard copied" test -x "$T/app/on-time.sh"
  check "night time" has "$T/units/night-notes.service.d/on-time.conf" "ExecCondition=$T/app/on-time.sh \"Night notes\" 02:00"
  check "report time" has "$T/units/morning-report.service.d/on-time.conf" "ExecCondition=$T/app/on-time.sh \"Morning report\" 07:30"
  check "reloaded" has "$T/calls" "systemctl daemon-reload"
}
guards_the_backup_at_its_time() {
  units backup
  install_guard; check "exit 0" test $? -eq 0
  check "backup time" has "$T/units/backup.service.d/on-time.conf" "ExecCondition=$T/app/on-time.sh \"Backup\" 01:00"
}
guards_the_search_pass_at_its_time() {
  units search-index
  install_guard; check "exit 0" test $? -eq 0
  check "search time" has "$T/units/search-index.service.d/on-time.conf" "ExecCondition=$T/app/on-time.sh \"Search index\" 03:00"
}
installs_only_for_jobs_that_exist() {
  units morning-report
  install_guard; check "exit 0" test $? -eq 0
  check "nothing for night" no_file "$T/units/night-notes.service.d"
}
fails_when_there_is_no_job_to_guard() { install_guard; check "exit not 0" test $? -ne 0; }
fails_when_systemd_does_not_see_the_condition() {
  units night-notes
  FAKE_NOT_LOADED=1 install_guard; check "exit not 0" test $? -ne 0
  check "says which" has "$T/run.log" "FAIL  night-notes"
}
proves_the_skip_with_a_harmless_start() {
  units morning-report; : > "$T/reports/2026-12-01 Morning Report.md"
  install_guard; check "exit 0" test $? -eq 0
  check "started" has "$T/calls" "systemctl start morning-report.service"
  check "confirmed" has "$T/run.log" "OK    a start outside the set time was skipped"
}
fails_when_the_start_was_not_skipped() {
  units morning-report; : > "$T/reports/2026-12-01 Morning Report.md"
  FAKE_NO_SKIP=1 install_guard; check "exit not 0" test $? -ne 0
}
never_starts_a_job_that_could_do_work() {
  units morning-report night-notes   # no report today
  install_guard; check "exit 0" test $? -eq 0
  check "nothing started" bash -c '! grep -q "systemctl start" "$1"' _ "$T/calls"
}
no_test_start_during_the_report_window() {
  units morning-report; : > "$T/reports/2026-12-01 Morning Report.md"
  NOW_FOR_TEST=07:35 install_guard; check "exit 0" test $? -eq 0
  check "nothing started" bash -c '! grep -q "systemctl start" "$1"' _ "$T/calls"
}

installers_set_up_the_guard() {
  check "report installer" has "$here/../report/install.sh" "guard/install.sh"
  check "night installer" has "$here/../night/install.sh" "guard/install.sh"
  check "first report runs directly, not through the guarded unit" \
    bash -c '! grep -q "systemctl start morning-report.service" "$1"' _ "$here/../report/install.sh"
}

for t in starts_at_the_set_time starts_shortly_after_the_set_time skips_once_the_window_is_over \
         skips_before_the_set_time skips_the_clock_jump_case skips_when_the_clock_is_not_synchronized \
         reads_times_with_leading_zeros handles_a_window_across_midnight still_skips_when_the_alert_cannot_be_sent \
         quiet_mode_sends_no_alert a_wrong_setting_fails_loudly installs_a_condition_for_each_job \
         guards_the_backup_at_its_time installs_only_for_jobs_that_exist fails_when_there_is_no_job_to_guard \
         fails_when_systemd_does_not_see_the_condition proves_the_skip_with_a_harmless_start \
         fails_when_the_start_was_not_skipped never_starts_a_job_that_could_do_work \
         no_test_start_during_the_report_window installers_set_up_the_guard guards_the_search_pass_at_its_time; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  # Missing scripts must not count as correct refusals.
  [ -f "$guard" ] && [ -f "$here/install.sh" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" 2>/dev/null | head -n 6; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
