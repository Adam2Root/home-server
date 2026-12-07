#!/usr/bin/env bash
# Tests for heartbeat.sh and connect-monitors.sh with fake system tools. No network.
# Run: bash test-monitors.sh
here="$(cd "$(dirname "$0")" && pwd)"
passed=0
failed=0
base="http://192.0.2.10:3001/api/push"

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/units"
  echo 'echo 0' | fake id
  echo 'echo "curl $*" >> "$T/calls"; exit "${FAKE_CURL_EXIT:-0}"' | fake curl
  echo 'echo "systemctl $*" >> "$T/calls"; [ "$1" != is-active ] || [ -z "${FAKE_SYNC_DOWN:-}" ]' | fake systemctl
  echo 'echo "chown $*" >> "$T/calls"' | fake chown
}
with_env() { env T="$T" PATH="$T/bin:$PATH" MONITORS_ENV="$T/monitors.env" UNIT_DIR="$T/units" \
  HEARTBEAT="$here/heartbeat.sh" "$@" > "$T/run.log" 2>&1; }
beat() { with_env bash "$here/heartbeat.sh" "$@"; }
connect() { # three pasted addresses
  printf '%s\n' "$@" | with_env bash "$here/connect-monitors.sh"
}
configure() { printf 'PUSH_MORNING_REPORT=%s/aaa\nPUSH_NIGHT_NOTES=%s/bbb\nPUSH_VAULT_SYNC=%s/ccc\n' "$base" "$base" "$base" > "$T/monitors.env"; }

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_curl() { ! grep -q '^curl' "$T/calls" 2>/dev/null; }
no_file() { [ ! -e "$1" ]; }

beat_sends_the_right_address() {
  configure; beat night-notes; check "exit 0" test $? -eq 0
  check "address" has "$T/calls" "$base/bbb?status=up&msg=OK"
}
beat_without_setup_is_quiet() { beat morning-report; check "exit 0" test $? -eq 0; check "no request" no_curl; }
beat_rejects_unknown_job() { configure; beat typo; check "exit not 0" test $? -ne 0; check "no request" no_curl; }
beat_refuses_other_addresses() {
  echo 'PUSH_NIGHT_NOTES=file:///etc/shadow' > "$T/monitors.env"
  beat night-notes; check "exit not 0" test $? -ne 0; check "no request" no_curl
}
beat_never_runs_what_the_file_says() {
  echo "PUSH_NIGHT_NOTES=\$(touch $T/pwned)" > "$T/monitors.env"
  beat night-notes; check "nothing executed" no_file "$T/pwned"
}
beat_reports_a_failed_request() { configure; FAKE_CURL_EXIT=7 beat night-notes; check "exit not 0" test $? -ne 0; }
sync_beat_only_while_sync_runs() {
  configure; FAKE_SYNC_DOWN=1 beat vault-sync; check "no request" no_curl
  beat vault-sync; check "request" has "$T/calls" "$base/ccc"
}
connect_saves_addresses_and_schedules_beats() {
  connect "$base/aaa?status=up&msg=OK&ping=" "$base/bbb" "  $base/ccc?x=1  "; check "exit 0" test $? -eq 0
  check "query removed" grep -qx "PUSH_MORNING_REPORT=$base/aaa" "$T/monitors.env"
  check "spaces removed" grep -qx "PUSH_VAULT_SYNC=$base/ccc" "$T/monitors.env"
  check "readable by report user" has "$T/calls" "chown root:homealerts"
  check "after report" has "$T/units/morning-report.service.d/heartbeat.conf" "ExecStartPost=-"
  check "after night job" has "$T/units/night-notes.service.d/heartbeat.conf" "heartbeat.sh night-notes"
  check "5 minute timer" has "$T/units/homeserver-heartbeat.timer" "OnCalendar=*:0/5"
  check "timer on" has "$T/calls" "systemctl enable --now homeserver-heartbeat.timer"
  check "test beats sent" test "$(grep -c '^curl' "$T/calls")" -eq 3
}
connect_rejects_a_wrong_address() {
  connect "$base/aaa" "https://example.com/x" "$base/ccc"; check "exit not 0" test $? -ne 0
  check "nothing saved" no_file "$T/monitors.env"
}
connect_reports_a_dead_monitor() {
  FAKE_CURL_EXIT=22 connect "$base/aaa" "$base/bbb" "$base/ccc"; check "exit not 0" test $? -ne 0
  check "says which" has "$T/run.log" "FAIL  morning-report"
}

for t in beat_sends_the_right_address beat_without_setup_is_quiet beat_rejects_unknown_job \
         beat_refuses_other_addresses beat_never_runs_what_the_file_says beat_reports_a_failed_request \
         sync_beat_only_while_sync_runs connect_saves_addresses_and_schedules_beats \
         connect_rejects_a_wrong_address connect_reports_a_dead_monitor; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  [ -f "$here/heartbeat.sh" ] && [ -f "$here/connect-monitors.sh" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" 2>/dev/null | head -n 5; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
