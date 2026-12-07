#!/usr/bin/env bash
# Night job: turn earlier daily notes into wiki pages.
# Claude works on a copy of the vault with file tools only. validate.js decides what may be
# applied. This script, not Claude, snapshots the vault, applies changes and archives notes.
# Usage: night-notes.sh [--dry-run] | night-notes.sh --hold YYYY-MM-DD ...
# A note Claude cannot finish is held: it is not tried again until the note changes.
set -uo pipefail

app_dir="${APP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
vault="${VAULT_DIR:-/srv/vault}"
work="${WORK_DIR:-/var/lib/homeserver/night}"
snaps="${SNAP_DIR:-/var/backups/vault-snapshots}"
report_dir="${REPORT_DIR:-$vault/Life/Reports}"
alerts_env="${ALERTS_ENV:-/etc/homeserver/alerts.env}"
curl_bin="${CURL_BIN:-curl}"
claude_bin="${CLAUDE_BIN:-/home/claude-notes/.local/bin/claude}"
today="${TODAY:-$(date +%F)}"
max_notes="${MAX_NOTES:-3}"
keep_snapshots=30
agent_user="${AGENT_USER-claude-notes}"
read -r -a as_agent <<< "${AGENT_RUN-runuser -u claude-notes -- env HOME=/home/claude-notes ENABLE_CLAUDEAI_MCP_SERVERS=false}"
read -r -a as_vault <<< "${VAULT_RUN-runuser -u vault --}"
read -r -a sync_check <<< "${SYNC_CHECK-systemctl is-active --quiet obsidian-sync}"

dry=0
[ "${1:-}" = "--dry-run" ] && dry=1

NTFY_URL=""
# shellcheck disable=SC1090
[ -r "$alerts_env" ] && . "$alerts_env"
alert() { # title, message
  [ -n "$NTFY_URL" ] || { echo "No alert address in $alerts_env" >&2; return 1; }
  "$curl_bin" -fsS --max-time 30 -H "Title: $1" --data-raw "$2" "$NTFY_URL" >/dev/null
}
fail() { echo "FAILED: $1" >&2; alert "Night notes need you" "$1"; exit 1; }

# A mark holds a copy of the note as it was. While they are equal, the note is left alone.
if [ "${1:-}" = "--hold" ]; then
  shift
  [ "$#" -gt 0 ] || { echo "Usage: night-notes.sh --hold YYYY-MM-DD ..." >&2; exit 2; }
  mkdir -p "$work" || fail "Cannot create the work folder."
  for day in "$@"; do
    file="$vault/Daily Notes/$day.md"
    [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && -f $file ]] || { echo "No daily note $day" >&2; exit 1; }
    cp "$file" "$work/held-$day" || { echo "Cannot write in $work." >&2; exit 1; }
    echo "$day: held until the note changes or $work/held-$day is deleted."
  done
  exit 0
fi

# Daily notes from before today that are not marked as processed, oldest first.
shopt -s nullglob
notes=()
held_days=()
for file in "$vault/Daily Notes/"????-??-??.md; do
  day="$(basename "$file" .md)"
  [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && $day < $today ]] || continue
  grep -qF '[!done] Processed' "$file" && continue
  if [ -e "$work/held-$day" ]; then
    if cmp -s "$file" "$work/held-$day"; then held_days+=("$day"); continue; fi
    [ "$dry" -eq 0 ] && rm -f "$work/held-$day"   # the note changed, so try it again
  fi
  notes+=("$day")
done
if [ "${#notes[@]}" -eq 0 ]; then
  echo "No daily notes to process."
  [ "${#held_days[@]}" -eq 0 ] || echo "Held, not retried: ${held_days[*]}"
  exit 0
fi
waiting=$(( ${#notes[@]} > max_notes ? ${#notes[@]} - max_notes : 0 ))
notes=("${notes[@]:0:max_notes}")

mkdir -p "$work" || fail "Cannot create the work folder."
if command -v flock >/dev/null; then
  exec 9> "$work/lock"
  flock -n 9 || { echo "The night job is already running."; exit 0; }
fi
trap 'rm -rf "$work/orig" "$work/staged"' EXIT
# Without sync the server may hold old copies of the notes, so do nothing.
"${sync_check[@]}" || fail "Vault sync is not running. Nothing was changed."

if [ "$dry" -eq 0 ]; then
  mkdir -p "$snaps" || fail "Cannot create the snapshot folder."
  tar -czf "$snaps/vault-$(date +%F-%H%M%S).tar.gz" -C "$vault" .
  [ $? -le 1 ] || fail "Snapshot failed. Nothing was changed."
  old=("$snaps"/vault-*.tar.gz)   # names sort by date
  extra=$(( ${#old[@]} - keep_snapshots ))
  [ "$extra" -gt 0 ] && rm -f -- "${old[@]:0:extra}"
fi

# Writes a file into the vault as the sync user. The hidden temporary name is never synced.
put() { # source, destination
  local dir
  dir="$(dirname "$2")"
  "${as_vault[@]}" mkdir -p "$dir" &&
    "${as_vault[@]}" sh -c 'cat > "$1" && mv -f "$1" "$2"' _ "$dir/.night-tmp" "$2" < "$1"
}

# Fresh copy of the vault without hidden files and without the sync user's permissions.
copy_vault() {
  rm -rf "$work/orig" "$work/staged"
  mkdir -p "$work/orig" "$work/staged" || return 1
  # tar, not cp: the copy must not carry over ownership or access lists.
  # Exit 1 from the first tar only means a file changed while it was read.
  tar -C "$vault" -cf "$work/copy.tar" . ; [ $? -le 1 ] || return 1
  tar -C "$work/orig" --no-same-owner --no-same-permissions -xf "$work/copy.tar" &&
    rm -f "$work/copy.tar" &&
    find "$work/orig" -mindepth 1 -name '.*' -prune -exec rm -rf {} + &&
    tar -C "$work/orig" -cf - . | tar -C "$work/staged" --no-same-owner --no-same-permissions -xf - || return 1
  if [ -n "$agent_user" ]; then
    chmod 711 "$work" && chmod 700 "$work/orig" && chown -R "$agent_user:" "$work/staged" &&
      chmod -R u+rwX "$work/staged" || return 1
  fi
}

apply_changes() { # note path. Sets "reason" and returns 1 if anything moved under our feet.
  local note="$1" kind rel
  cmp -s "$vault/$note" "$work/orig/$note" || { reason="The note was edited while Claude worked."; return 1; }
  while IFS=$'\t' read -r kind rel; do
    if [ "$kind" = edit ]; then
      cmp -s "$vault/$rel" "$work/orig/$rel" || { reason="$rel changed while Claude worked."; return 1; }
    elif [ -e "$vault/$rel" ]; then
      reason="$rel appeared while Claude worked."; return 1
    fi
  done < "$work/changes.tsv"
  # This mark stays if the save is cut short, so the note is not processed a second time.
  : > "$work/applying-$2" || { reason="Cannot write in $work."; return 1; }
  while IFS=$'\t' read -r kind rel; do
    put "$work/staged/$rel" "$vault/$rel" || { reason="Could not write $rel."; return 1; }
  done < "$work/changes.tsv"
}

archive_note() { # day
  local source="$vault/Daily Notes/$1.md" dest="$vault/Daily Notes/Archive/$1.md" n=2
  local callout="> [!done] Processed $today into vault pages. Original kept below."
  while [ -e "$dest" ]; do
    dest="$vault/Daily Notes/Archive/$1 ($n).md"
    n=$((n + 1))
  done
  if head -n 1 "$source" | grep -qE '^---[[:space:]]*$'; then
    awk -v callout="$callout" '
      NR == 1 { print; front = 1; next }
      front && /^---[ \t\r]*$/ { print; print callout; print ""; front = 0; next }
      { print }' "$source" > "$work/archived.md" || return 1
    grep -qF "$callout" "$work/archived.md" || { printf '%s\n\n' "$callout"; cat "$source"; } > "$work/archived.md"
  else
    { printf '%s\n\n' "$callout"; cat "$source"; } > "$work/archived.md" || return 1
  fi
  put "$work/archived.md" "$dest" && [ -s "$dest" ] && "${as_vault[@]}" rm -f -- "$source"
}

body="$work/report.md"
: > "$body"
processed=0
left=0

for day in "${notes[@]}"; do
  note="Daily Notes/$day.md"
  reason=""
  hold=0
  : > "$work/claude.out"
  : > "$work/verdict.json"
  if [ -e "$work/applying-$day" ]; then
    reason="An earlier save was interrupted. Check this note's pages, then delete $work/applying-$day on the server."
  elif ! copy_vault; then
    reason="Could not copy the vault."
  else
    prompt="$(cat "$app_dir/prompt.md")

Daily note to process: $note
Today's date: $today

Notes in the vault:
$(cd "$work/staged" && find . -name '*.md' | sed 's#^\./##' | sort)"
    ( cd "$work/staged" && "${as_agent[@]}" timeout 1800 "$claude_bin" -p "$prompt" \
        --tools "Read,Glob,Grep,Edit,Write" --permission-mode dontAsk \
        --allowedTools "Edit(./**)" --strict-mcp-config ) > "$work/claude.out" 2>&1
    code=$?
    if [ "$code" -ne 0 ]; then
      reason="Claude stopped (exit $code): $(tail -c 300 "$work/claude.out")"
      # A safety stop would only repeat. Limits or a lost sign-in can pass by tomorrow.
      grep -qiE 'safety (classifier|filter|system)|usage polic' "$work/claude.out" && hold=1
    elif ! grep -qE '^\**STATUS: PROCESSED\**[[:space:]]*$' "$work/claude.out"; then
      reason="Claude did not finish: $(grep 'STATUS:' "$work/claude.out" | tail -n 1)"
      hold=1
    elif ! node "$app_dir/validate.js" "$work/orig" "$work/staged" "$note" "$work/changes.tsv" > "$work/verdict.json" 2>&1; then
      reason="The changes were rejected: $(node -e 'const v=JSON.parse(require("fs").readFileSync(0));console.log(v.violations.join("; "))' < "$work/verdict.json" 2>/dev/null || tail -c 300 "$work/verdict.json")"
    elif [ "$dry" -eq 0 ]; then
      if apply_changes "$note" "$day"; then
        if archive_note "$day"; then
          rm -f "$work/applying-$day"
        else
          reason="Changes applied, but the note could not be archived."
        fi
      fi
    fi
  fi
  if [ "$hold" -eq 1 ] && [ "$dry" -eq 0 ] && cp "$work/orig/$note" "$work/held-$day"; then
    reason="$reason Held: not tried again until the note changes. To retry it as it is, delete $work/held-$day on the server."
  fi

  {
    printf '\n## %s\n\n' "$day"
    if [ -n "$reason" ]; then
      printf '**Left in place.** %s\n' "$reason"
    elif [ "$dry" -eq 1 ]; then
      printf '**Dry run.** Nothing was changed. This is what would happen.\n'
    else
      printf '**Processed** and moved to `Daily Notes/Archive`.\n'
    fi
    if [ -z "$reason" ]; then
      printf '\n### Files\n'
      node -e 'const v=JSON.parse(require("fs").readFileSync(0));
        if(!v.changes.length)console.log("- none");
        for(const c of v.changes){console.log(`- ${c.kind==="new"?"new":"changed"}: \`${c.path}\``);
        for(const l of c.removed??[])console.log(`  - removed: ${l}`)}' < "$work/verdict.json"
    fi
    printf '\n### What Claude said\n\n'
    grep -vE '^\**STATUS: PROCESSED' "$work/claude.out" | head -c 6000
    printf '\n'
    if [ "$dry" -eq 1 ] && [ -z "$reason" ]; then
      printf '\n### Proposed changes\n\n````diff\n'
      (cd "$work" && diff -ruN -x '.*' orig staged) | head -n 1500
      printf '````\n'
    fi
  } >> "$body"

  if [ -n "$reason" ]; then
    left=$((left + 1))
    echo "$day: left in place. $reason"
  else
    processed=$((processed + 1))
    echo "$day: ok"
  fi
done

[ "${#held_days[@]}" -eq 0 ] || printf '\nHeld earlier, not retried: %s\n' "${held_days[*]}" >> "$body"

suffix=""
[ "$dry" -eq 1 ] && suffix=" (dry run)"
report="$report_dir/$today Night Notes$suffix.md"
if [ -e "$report" ]; then
  cat "$report" "$body" > "$work/final.md"
else
  { printf -- '---\ntitle: "%s Night Notes%s"\ncreated: %s\ntags: [report]\ntype: log\n---\n\n# Night Notes %s%s\n' \
      "$today" "$suffix" "$today" "$today" "$suffix"; cat "$body"; } > "$work/final.md"
fi
put "$work/final.md" "$report" || fail "Could not save the night report."

summary="$processed note(s) processed, $left left in place, $waiting still waiting."
if [ "$left" -gt 0 ]; then
  alert "Night notes need you" "$summary Open the night report."
  exit 1
fi
if [ "$dry" -eq 1 ]; then
  alert "Night notes dry run ready" "$processed note(s) checked. Nothing changed. Open the dry run report."
else
  alert "Night notes done" "$summary"
fi
