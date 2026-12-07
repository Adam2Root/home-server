#!/usr/bin/env bash
# Tests for morning-report.sh with a fake Claude and a fake curl. No network, no real alerts.
# Run: bash test-morning-report.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/morning-report.sh"
passed=0
failed=0

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/reports" "$T/vault/00 Start Here" "$T/bin" "$T/app"
  echo "PRIORITY: finish the lab" > "$T/vault/00 Start Here/AI README.md"
  echo "mcp__x_gmail__search_threads,mcp__x_calendar__list_events" > "$T/allow.txt"
  echo "NTFY_URL=http://ntfy.test/topic123" > "$T/alerts.env"

  cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_DIR/claude.args"
cat > "$FAKE_DIR/claude.stdin"
[ -f "$FAKE_DIR/claude.out" ] && cat "$FAKE_DIR/claude.out"
exit "${FAKE_CLAUDE_EXIT:-0}"
EOF
  cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
url="${@: -1}"
out=""
prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
case "$url" in
  http://ntfy.test/*) printf '%s\n' "$*" >> "$FAKE_DIR/alerts.log"; exit "${FAKE_ALERT_EXIT:-0}" ;;
esac
[ "${FAKE_FEEDS_EXIT:-0}" = 0 ] || exit "$FAKE_FEEDS_EXIT"
case "$url" in
  *known_exploited*) cp "$FAKE_DIR/kev.json" "$out" ;;
  *bleepingcomputer*) cp "$FAKE_DIR/bc.xml" "$out" ;;
  *TheHackersNews*) cp "$FAKE_DIR/thn.xml" "$out" ;;
  *) exit 22 ;;
esac
EOF
  chmod +x "$T/bin/claude" "$T/bin/curl"

  cat > "$T/kev.json" <<'EOF'
{"vulnerabilities":[
 {"cveID":"CVE-2026-1111","vendorProject":"Acme","product":"Router","vulnerabilityName":"Fresh Bug","dateAdded":"2026-11-25"},
 {"cveID":"CVE-2026-0001","vendorProject":"Old","product":"Thing","vulnerabilityName":"Stale Bug","dateAdded":"2026-10-01"}
]}
EOF
  cat > "$T/bc.xml" <<'EOF'
<rss><channel>
<item><title><![CDATA[Fresh BC story]]></title><link>https://example.test/bc-new</link><pubDate>Wed, 25 Nov 2026 20:00:00 GMT</pubDate></item>
<item><title>Ancient BC story</title><link>https://example.test/bc-old</link><pubDate>Sun, 01 Nov 2026 10:00:00 GMT</pubDate></item>
</channel></rss>
EOF
  cat > "$T/thn.xml" <<'EOF'
<rss><channel>
<item><title>Fresh THN &amp; story</title><link>https://example.test/thn-new</link><pubDate>Thu, 26 Nov 2026 01:00:00 +0530</pubDate></item>
</channel></rss>
EOF
  printf '# Morning Report 2026-11-26\n> Summary: 2 tasks, 1 event\n\nBody text here.\n' > "$T/claude.out"
}

run() {
  FAKE_DIR="$T" TODAY=2026-11-26 VAULT_DIR="$T/vault" REPORT_DIR="$T/reports" \
  ALLOW_FILE="$T/allow.txt" ALERTS_ENV="$T/alerts.env" \
  CLAUDE_BIN="$T/bin/claude" CURL_BIN="$T/bin/curl" \
  bash "$script" "$@" > "$T/run.log" 2>&1
}

report="reports/2026-11-26 Morning Report.md"
alerts() { cat "$T/alerts.log" 2>/dev/null; }
check() { # description, then a command that must succeed
  local what="$1"; shift
  "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }
}
has() { grep -qF -- "$2" "$1"; }
alert_has() { alerts | grep -qF -- "$1"; }
no_file() { [ ! -e "$1" ]; }
no_text() { ! grep -qF -- "$2" "$1"; }
empty_dir() { [ -z "$(ls -A "$1")" ]; }

writes_report_and_sends_alert() {
  run; check "exit 0" test $? -eq 0
  check "report body" has "$T/$report" "Body text here."
  check "frontmatter" has "$T/$report" 'title: "2026-11-26 Morning Report"'
  check "alert title" alert_has "Morning report ready"
  check "alert summary" alert_has "2 tasks, 1 event"
}
strips_chatter_before_the_heading() {
  printf 'Sure, here it is:\n\n# Morning Report 2026-11-26\n> Summary: ok\n' > "$T/claude.out"
  run; check "exit 0" test $? -eq 0
  check "chatter removed" no_text "$T/$report" "Sure, here it is"
}
does_nothing_when_report_exists() {
  echo "already here" > "$T/$report"
  run; check "exit 0" test $? -eq 0
  check "untouched" has "$T/$report" "already here"
  check "no alert" no_file "$T/alerts.log"
  check "claude not run" no_file "$T/claude.args"
}
force_rewrites_report() {
  echo "already here" > "$T/$report"
  run --force; check "exit 0" test $? -eq 0
  check "rewritten" has "$T/$report" "Body text here."
}
claude_failure_alerts_and_writes_nothing() {
  echo "Invalid login: please run /login" > "$T/claude.out"
  FAKE_CLAUDE_EXIT=1 run; check "exit not 0" test $? -ne 0
  check "no report or leftovers" empty_dir "$T/reports"
  check "failure alert" alert_has "Morning report FAILED"
  check "reason in alert" alert_has "please run /login"
}
bad_output_alerts_and_writes_nothing() {
  echo "I could not do that." > "$T/claude.out"
  run; check "exit not 0" test $? -ne 0
  check "no report" empty_dir "$T/reports"
  check "failure alert" alert_has "Morning report FAILED"
}
missing_allow_list_stops_before_claude() {
  rm "$T/allow.txt"
  run; check "exit not 0" test $? -ne 0
  check "claude not run" no_file "$T/claude.args"
  check "failure alert" alert_has "Morning report FAILED"
}
claude_gets_no_builtin_tools_only_the_allow_list() {
  run
  check "tools flag followed by empty value" bash -c 'grep -A1 -x -- "--tools" "$1" | tail -n 1 | grep -qx ""' _ "$T/claude.args"
  check "dontAsk" has "$T/claude.args" "dontAsk"
  check "allow list" has "$T/claude.args" "mcp__x_gmail__search_threads,mcp__x_calendar__list_events"
  check "no skip-permissions" no_text "$T/claude.args" "dangerously"
}
context_holds_priorities_and_only_recent_news() {
  run
  check "date" has "$T/claude.stdin" "2026-11-26"
  check "weekday" has "$T/claude.stdin" "Thursday"
  check "priorities" has "$T/claude.stdin" "PRIORITY: finish the lab"
  check "recent KEV" has "$T/claude.stdin" "CVE-2026-1111"
  check "recent news" has "$T/claude.stdin" "https://example.test/bc-new"
  check "CDATA removed" has "$T/claude.stdin" "- Fresh BC story"
  check "entities decoded" has "$T/claude.stdin" "Fresh THN & story"
  check "old KEV left out" no_text "$T/claude.stdin" "CVE-2026-0001"
  check "old news left out" no_text "$T/claude.stdin" "bc-old"
}
feed_failure_still_produces_report() {
  FAKE_FEEDS_EXIT=22 run; check "exit 0" test $? -eq 0
  check "report" has "$T/$report" "Body text here."
  check "marked unavailable" has "$T/claude.stdin" "not available"
}
alert_failure_is_reported() {
  FAKE_ALERT_EXIT=7 run; check "exit not 0" test $? -ne 0
  check "report still written" has "$T/$report" "Body text here."
}

alert_text_is_never_read_as_a_file() {
  printf '# Morning Report 2026-11-26\n> Summary: @/etc/passwd\n' > "$T/claude.out"
  run; check "exit 0" test $? -eq 0
  check "sent literally" alert_has "--data-raw @/etc/passwd"
}

context_includes_last_nights_job_report() {
  echo "2 notes processed, IDOR page created" > "$T/reports/2026-11-26 Night Notes.md"
  run
  check "night report" has "$T/claude.stdin" "2 notes processed, IDOR page created"
}

context_includes_the_last_backup() {
  echo "OK 2026-11-26 01:03 snapshot abc123" > "$T/last.txt"
  BACKUP_STATUS="$T/last.txt" run
  check "backup result" has "$T/claude.stdin" "OK 2026-11-26 01:03 snapshot abc123"
}
context_says_when_no_backup_has_run() {
  BACKUP_STATUS="$T/none" run
  check "says so" has "$T/claude.stdin" "No backup has run"
}

for t in context_includes_the_last_backup context_says_when_no_backup_has_run \
         context_includes_last_nights_job_report alert_text_is_never_read_as_a_file writes_report_and_sends_alert strips_chatter_before_the_heading \
         does_nothing_when_report_exists force_rewrites_report \
         claude_failure_alerts_and_writes_nothing bad_output_alerts_and_writes_nothing \
         missing_allow_list_stops_before_claude claude_gets_no_builtin_tools_only_the_allow_list \
         context_holds_priorities_and_only_recent_news feed_failure_still_produces_report \
         alert_failure_is_reported; do
  setup
  ok=0
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" | head -n 8; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
