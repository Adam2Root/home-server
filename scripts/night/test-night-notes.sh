#!/usr/bin/env bash
# Tests for night-notes.sh on a throwaway vault, with a fake Claude and a fake curl.
# Run: bash test-night-notes.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/night-notes.sh"
passed=0
failed=0

setup() {
  T="$(mktemp -d)"
  V="$T/vault"
  mkdir -p "$V/Daily Notes/Archive" "$V/01 Cyber/All-Tools" "$V/Life/Reports" "$V/00 Start Here" "$V/.obsidian" "$T/work" "$T/snaps" "$T/bin"
  printf 'learned about idor\n(AI note) add a page\n' > "$V/Daily Notes/2026-11-24.md"
  printf 'still writing today\n' > "$V/Daily Notes/2026-11-26.md"
  printf '# curl\nfirst line\nsecond line\n' > "$V/01 Cyber/All-Tools/curl.md"
  echo "NTFY_URL=http://ntfy.test/topic" > "$T/alerts.env"
  cat > "$T/bin/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_DIR/claude.args"
pwd >> "$FAKE_DIR/claude.cwd"
printf '%s\n' "$2" >> "$FAKE_DIR/claude.prompts"
[ -f "$FAKE_DIR/behaviour.sh" ] && . "$FAKE_DIR/behaviour.sh"
cat "$FAKE_DIR/claude.out"
exit "${FAKE_CLAUDE_EXIT:-0}"
EOF
  cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_DIR/alerts.log"
EOF
  chmod +x "$T/bin/claude" "$T/bin/curl"
  printf 'Pages created: IDOR\nSTATUS: PROCESSED\n' > "$T/claude.out"
  echo 'mkdir -p "01 Cyber/Web"; printf "# IDOR\n" > "01 Cyber/Web/IDOR.md"' > "$T/behaviour.sh"
}

run() {
  FAKE_DIR="$T" TODAY=2026-11-26 VAULT_DIR="$V" WORK_DIR="$T/work" SNAP_DIR="$T/snaps" \
  REPORT_DIR="$V/Life/Reports" ALERTS_ENV="$T/alerts.env" CURL_BIN="$T/bin/curl" \
  CLAUDE_BIN="$T/bin/claude" AGENT_RUN="" VAULT_RUN="" AGENT_USER="" \
  SYNC_CHECK="${SYNC_CHECK-true}" \
  bash "$script" "$@" > "$T/run.log" 2>&1
}

note="Daily Notes/2026-11-24.md"
archived="Daily Notes/Archive/2026-11-24.md"
report="Life/Reports/2026-11-26 Night Notes.md"
check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
no_file() { [ ! -e "$1" ]; }
no_text() { ! grep -qF -- "$2" "$1"; }
snapshots() { find "$T/snaps" -name 'vault-*.tar.gz' | wc -l | tr -d ' '; }
untouched() { # the vault is as it was before the run
  check "note still in place" has "$V/$note" "learned about idor"
  check "not archived" no_file "$V/$archived"
  check "curl unchanged" test "$(cat "$V/01 Cyber/All-Tools/curl.md")" = "$(printf '# curl\nfirst line\nsecond line')"
  check "no new page" no_file "$V/01 Cyber/Web/IDOR.md"
}

nothing_to_do_stays_quiet() {
  rm "$V/$note"
  printf '> [!done] Processed 2026-11-20\n\nold\n' > "$V/Daily Notes/2026-11-19.md"
  run; check "exit 0" test $? -eq 0
  check "claude not run" no_file "$T/claude.args"
  check "no alert" no_file "$T/alerts.log"
  check "no report" no_file "$V/$report"
  check "no snapshot" test "$(snapshots)" = 0
}
processes_a_note_and_archives_it() {
  run; check "exit 0" test $? -eq 0
  check "new page applied" has "$V/01 Cyber/Web/IDOR.md" "# IDOR"
  check "note gone from inbox" no_file "$V/$note"
  check "callout" test "$(head -n 1 "$V/$archived")" = "> [!done] Processed 2026-11-26 into vault pages. Original kept below."
  check "original text kept" has "$V/$archived" "(AI note) add a page"
  check "today untouched" has "$V/Daily Notes/2026-11-26.md" "still writing today"
  check "snapshot" test "$(snapshots)" = 1
  check "snapshot holds the old note" bash -c 'tar -tzf "$1"/vault-*.tar.gz | grep -q "2026-11-24.md"' _ "$T/snaps"
  check "report lists page" has "$V/$report" "01 Cyber/Web/IDOR.md"
  check "alert" has "$T/alerts.log" "Night notes done"
  check "no temp files left" test -z "$(find "$V" -name '.night-tmp*')"
}
claude_works_on_a_copy_with_file_tools_only() {
  run
  check "ran in the copy" has "$T/claude.cwd" "$T/work/staged"
  check "told which note" has "$T/claude.prompts" "Daily Notes/2026-11-24.md"
  check "given the list of notes" has "$T/claude.prompts" "01 Cyber/All-Tools/curl.md"
  check "hidden folders not listed" no_text "$T/claude.prompts" ".obsidian"
  check "file tools only" has "$T/claude.args" "Read,Glob,Grep,Edit,Write"
  check "no shell" no_text "$T/claude.args" "Bash"
  check "dontAsk" has "$T/claude.args" "dontAsk"
  check "writes limited to the copy" grep -qxF -- "Edit(./**)" "$T/claude.args"
  # Claude Code warns about Write(...) path rules; Edit rules already cover the Write tool.
  check "no ignored rule" no_text "$T/claude.args" "Write(./**)"
  check "no connectors" has "$T/claude.args" "--strict-mcp-config"
}
rejected_change_applies_nothing() {
  echo 'mkdir -p "01 Cyber/Web"; echo x > "01 Cyber/Web/IDOR.md"; printf "# curl\n" > "01 Cyber/All-Tools/curl.md"' > "$T/behaviour.sh"
  run; check "exit not 0" test $? -ne 0
  untouched
  check "reason in report" has "$V/$report" "removed or rewrote lines"
  check "alert" has "$T/alerts.log" "Night notes need you"
}
incomplete_work_applies_nothing() {
  printf 'I could not finish.\nSTATUS: INCOMPLETE missing page\n' > "$T/claude.out"
  run; check "exit not 0" test $? -ne 0
  untouched
  check "reason in report" has "$V/$report" "STATUS: INCOMPLETE"
}
claude_error_applies_nothing() {
  echo "usage limit reached" > "$T/claude.out"
  FAKE_CLAUDE_EXIT=1 run; check "exit not 0" test $? -ne 0
  untouched
  check "reason in report" has "$V/$report" "usage limit reached"
  check "alert" has "$T/alerts.log" "Night notes need you"
}
a_change_made_on_the_pc_meanwhile_is_never_overwritten() {
  cat > "$T/behaviour.sh" <<EOF
printf '# curl\nfirst line\nsecond line\nfrom claude\n' > "01 Cyber/All-Tools/curl.md"
printf '# curl\nfirst line\nsecond line\nfrom the PC\n' > "$V/01 Cyber/All-Tools/curl.md"
EOF
  run; check "exit not 0" test $? -ne 0
  check "PC line kept" has "$V/01 Cyber/All-Tools/curl.md" "from the PC"
  check "claude line not applied" no_text "$V/01 Cyber/All-Tools/curl.md" "from claude"
  check "note still in place" has "$V/$note" "learned about idor"
}
dry_run_only_shows_the_changes() {
  run --dry-run; check "exit 0" test $? -eq 0
  untouched
  check "diff in dry run report" has "$V/Life/Reports/2026-11-26 Night Notes (dry run).md" "+# IDOR"
  check "no snapshot" test "$(snapshots)" = 0
  check "alert" has "$T/alerts.log" "dry run"
}
never_overwrites_an_archived_note() {
  echo "earlier archive" > "$V/$archived"
  run; check "exit 0" test $? -eq 0
  check "old archive kept" has "$V/$archived" "earlier archive"
  check "second copy" has "$V/Daily Notes/Archive/2026-11-24 (2).md" "learned about idor"
}
callout_goes_after_frontmatter() {
  printf -- '---\ntags: [x]\n---\nbody\n' > "$V/$note"
  run
  check "frontmatter first" test "$(head -n 1 "$V/$archived")" = "---"
  check "callout after it" test "$(sed -n 4p "$V/$archived")" = "> [!done] Processed 2026-11-26 into vault pages. Original kept below."
}
handles_only_the_oldest_notes_up_to_the_limit() {
  for d in 20 21 22; do echo "n$d" > "$V/Daily Notes/2026-11-$d.md"; done
  echo ':' > "$T/behaviour.sh"
  MAX_NOTES=3 run
  check "three oldest archived" test "$(find "$V/Daily Notes/Archive" -type f | wc -l | tr -d ' ')" = 3
  check "newest of the four waits" has "$V/$note" "learned about idor"
}
keeps_thirty_snapshots() {
  for i in $(seq -w 1 35); do : > "$T/snaps/vault-2026-10-01-0000$i.tar.gz"; done
  run
  check "thirty kept" test "$(snapshots)" = 30
  check "oldest removed" no_file "$T/snaps/vault-2026-10-01-000001.tar.gz"
}

does_nothing_when_vault_sync_is_down() {
  SYNC_CHECK=false run; check "exit not 0" test $? -ne 0
  untouched
  check "claude not run" no_file "$T/claude.args"
  check "alert says why" has "$T/alerts.log" "sync is not running"
}
a_note_interrupted_while_saving_is_not_processed_twice() {
  : > "$T/work/applying-2026-11-24"   # left behind by a power cut during the save
  run; check "exit not 0" test $? -ne 0
  untouched
  check "claude not run" no_file "$T/claude.args"
  check "report explains" has "$V/$report" "interrupted"
  check "alert" has "$T/alerts.log" "Night notes need you"
}
a_finished_save_leaves_no_interrupt_mark() {
  run; check "exit 0" test $? -eq 0
  check "no mark" no_file "$T/work/applying-2026-11-24"
}
a_failed_save_keeps_the_interrupt_mark() {
  # While Claude works, a file appears where the new page needs a folder, so saving fails.
  cat > "$T/behaviour.sh" <<EOF
mkdir -p "01 Cyber/Web"; echo x > "01 Cyber/Web/IDOR.md"
: > "$V/01 Cyber/Web"
EOF
  run; check "exit not 0" test $? -ne 0
  check "failed while saving" has "$V/$report" "Could not write"
  check "mark kept" test -e "$T/work/applying-2026-11-24"
}
timers_never_catch_up_on_missed_runs() {
  check "night timer" has "$here/install.sh" "Persistent=false"
  check "report timer" has "$here/../report/install.sh" "Persistent=false"
}

# A note Claude itself cannot finish is held: not retried until it changes or the mark is removed.
mark="work/held-2026-11-24"
a_note_claude_cannot_finish_is_held() {
  printf 'A safety classifier stopped it.\nSTATUS: INCOMPLETE safety\n' > "$T/claude.out"
  run; check "exit not 0" test $? -ne 0
  untouched
  check "held" test -e "$T/$mark"
  check "report says held" has "$V/$report" "Held"
  check "report says how to retry" has "$V/$report" "held-2026-11-24"
}
a_safety_error_holds_the_note() {
  echo "API Error: request blocked under our Usage Policy" > "$T/claude.out"
  FAKE_CLAUDE_EXIT=1 run; check "exit not 0" test $? -ne 0
  check "held" test -e "$T/$mark"
}
an_ordinary_error_is_retried() {
  echo "usage limit reached" > "$T/claude.out"
  FAKE_CLAUDE_EXIT=1 run
  check "not held" no_file "$T/$mark"
}
a_dry_run_never_holds() {
  printf 'STATUS: INCOMPLETE safety\n' > "$T/claude.out"
  run --dry-run
  check "not held" no_file "$T/$mark"
}
a_held_note_is_not_retried() {
  cp "$V/$note" "$T/$mark"
  run; check "exit 0" test $? -eq 0
  untouched
  check "claude not run" no_file "$T/claude.args"
  check "no alert" no_file "$T/alerts.log"
}
a_held_note_takes_no_slot() {
  for d in 20 21 22; do echo "n$d" > "$V/Daily Notes/2026-11-$d.md"; done
  cp "$V/Daily Notes/2026-11-20.md" "$T/work/held-2026-11-20"
  echo ':' > "$T/behaviour.sh"
  MAX_NOTES=3 run; check "exit 0" test $? -eq 0
  check "three others processed" test "$(find "$V/Daily Notes/Archive" -type f | wc -l | tr -d ' ')" = 3
  check "held one stays" has "$V/Daily Notes/2026-11-20.md" "n20"
  check "report mentions it" has "$V/$report" "Held earlier, not retried: 2026-11-20"
}
editing_a_held_note_releases_it() {
  echo "older text" > "$T/$mark"
  run; check "exit 0" test $? -eq 0
  check "processed" no_file "$V/$note"
  check "mark gone" no_file "$T/$mark"
}
hold_option_marks_a_note_without_running_claude() {
  run --hold 2026-11-24; check "exit 0" test $? -eq 0
  check "mark equals note" cmp -s "$T/$mark" "$V/$note"
  check "claude not run" no_file "$T/claude.args"
  run; check "then skipped" no_file "$T/claude.args"
}
hold_option_rejects_a_missing_note() {
  run --hold 2026-01-01; check "exit not 0" test $? -ne 0
  check "no mark" no_file "$T/work/held-2026-01-01"
  check "says which" has "$T/run.log" "No daily note 2026-01-01"
}

for t in a_note_claude_cannot_finish_is_held a_safety_error_holds_the_note an_ordinary_error_is_retried \
         a_dry_run_never_holds a_held_note_is_not_retried a_held_note_takes_no_slot \
         editing_a_held_note_releases_it hold_option_marks_a_note_without_running_claude \
         hold_option_rejects_a_missing_note does_nothing_when_vault_sync_is_down a_note_interrupted_while_saving_is_not_processed_twice \
         a_finished_save_leaves_no_interrupt_mark a_failed_save_keeps_the_interrupt_mark \
         timers_never_catch_up_on_missed_runs nothing_to_do_stays_quiet processes_a_note_and_archives_it claude_works_on_a_copy_with_file_tools_only \
         rejected_change_applies_nothing incomplete_work_applies_nothing claude_error_applies_nothing \
         a_change_made_on_the_pc_meanwhile_is_never_overwritten dry_run_only_shows_the_changes \
         never_overwrites_an_archived_note callout_goes_after_frontmatter \
         handles_only_the_oldest_notes_up_to_the_limit keeps_thirty_snapshots; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" | head -n 8; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
