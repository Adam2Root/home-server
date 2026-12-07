#!/usr/bin/env bash
# Tests for install.sh and schedule.sh with fake system tools. No network, no Claude.
# Run: bash test-setup-search.sh
here="$(cd "$(dirname "$0")" && pwd)"
passed=0
failed=0

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/units" "$T/app" "$T/vault/Life/Reports" "$T/guard"
  echo "## Night job on the home server ... Search pass" > "$T/vault/CLAUDE.md"
  echo '#!/usr/bin/env bash' > "$T/claude"; chmod +x "$T/claude"   # Git Bash needs the #! line
  echo '[ "$1" = -u ] && echo 0; exit 0' | fake id
  fake runuser <<'EOF'
echo "runuser $*" >> "$T/calls"
[ -n "${FAKE_NO_INIT:-}" ] && exit 0
printf '{"type":"system","subtype":"init","tools":[%s]}\n' "${FAKE_TOOLS:-}"
EOF
  echo 'echo "systemctl $*" >> "$T/calls"' | fake systemctl
  echo 'echo "search $*" >> "$T/calls"; exit "${FAKE_RUN_EXIT:-0}"' | fake searchnode
  echo 'echo "guard ran" >> "$T/calls"' > "$T/guard/install.sh"
}

with_env() { env T="$T" PATH="$T/bin:$PATH" UNIT_DIR="$T/units" APP_DIR="$T/app" VAULT_DIR="$T/vault" \
  CLAUDE_BIN="$T/claude" NODE_BIN="$T/bin/searchnode" RUN_DIR="$T" GUARD_SCRIPT="$T/guard/install.sh" "$@" > "$T/run.log" 2>&1; }
install_search() { with_env bash "$here/install.sh"; }
schedule() { with_env env TODAY="${DAY:-2026-12-01}" NOW="${AT:-11:00}" bash "$here/schedule.sh" "$@"; }
reviewed() { : > "$T/vault/Life/Reports/2026-12-01 Search Index (dry run).md"; : > "$T/units/search-index.service"; }

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_file() { [ ! -e "$1" ]; }
never() { check "never: $1" bash -c '! grep -q -- "$2" "$1" 2>/dev/null' _ "$T/calls" "$1"; }

installs_and_does_a_sample_dry_run() {
  install_search; check "exit 0" test $? -eq 0
  for f in search/search-index.js search/prompt.md search/hub-prompt.md night/prompt.md; do check "$f" test -f "$T/app/$f"; done
  check "waits for the night job" has "$T/units/search-index.service" "flock -w 3600"
  check "sample dry run" has "$T/calls" "--dry-run --sample"
}
turns_no_timer_on_at_install() { install_search; check "no timer" no_file "$T/units/search-index.timer"; never "systemctl enable"; }
stops_when_claude_has_any_tool() {
  FAKE_TOOLS='"Bash"' install_search; check "exit not 0" test $? -ne 0
  check "says so" has "$T/run.log" "must have no tools"; never "--dry-run"
}
stops_when_the_tool_list_cannot_be_read() { FAKE_NO_INIT=1 install_search; check "exit not 0" test $? -ne 0; never "--dry-run"; }
stops_until_the_vault_rules_arrive() {
  echo "old rules" > "$T/vault/CLAUDE.md"
  install_search; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "have not synced"; never "--dry-run"
}
reports_a_dry_run_problem() {
  FAKE_RUN_EXIT=1 install_search; check "exit not 0" test $? -ne 0; check "says where" has "$T/run.log" "Search Index (dry run)"
  check "points to the newest, since later runs get a number" has "$T/run.log" "newest"
}
schedules_the_coming_night_once() {
  reviewed; schedule; check "exit 0" test $? -eq 0
  check "date" has "$T/units/search-index.timer" "OnCalendar=2026-12-02 03:00:00"
  check "no catch-up" has "$T/units/search-index.timer" "Persistent=false"
  check "guarded" has "$T/calls" "guard ran"
  check "on" has "$T/calls" "systemctl enable search-index.timer"
}
schedules_today_when_run_before_three() {
  reviewed; DAY=2026-12-02 AT=00:30 schedule
  check "date" has "$T/units/search-index.timer" "OnCalendar=2026-12-02 03:00:00"
}
will_not_schedule_without_a_dry_run() {
  : > "$T/units/search-index.service"
  schedule; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "dry run"; check "no timer" no_file "$T/units/search-index.timer"
}
can_be_cancelled() {
  reviewed; schedule; schedule --off; check "exit 0" test $? -eq 0
  check "off" has "$T/calls" "systemctl disable --now search-index.timer"
}

for t in installs_and_does_a_sample_dry_run turns_no_timer_on_at_install stops_when_claude_has_any_tool \
         stops_when_the_tool_list_cannot_be_read stops_until_the_vault_rules_arrive reports_a_dry_run_problem \
         schedules_the_coming_night_once schedules_today_when_run_before_three \
         will_not_schedule_without_a_dry_run can_be_cancelled; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  # Missing scripts must not count as correct refusals.
  [ -f "$here/install.sh" ] && [ -f "$here/schedule.sh" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" 2>/dev/null | head -n 6; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
