#!/usr/bin/env bash
# Morning report: fetch public security feeds, let Claude read mail, calendar and tasks with
# read-only tools, save the report in the vault and ping the phone.
# Claude gets no file, shell or web tools, so it can only write the report text.
# Usage: morning-report.sh [--force]
set -uo pipefail

app_dir="${APP_DIR:-$(cd "$(dirname "$0")" && pwd)}"
vault="${VAULT_DIR:-/srv/vault}"
report_dir="${REPORT_DIR:-$vault/Life/Reports}"
allow_file="${ALLOW_FILE:-$HOME/jobs/allowed-tools.txt}"
alerts_env="${ALERTS_ENV:-/etc/homeserver/alerts.env}"
claude_bin="${CLAUDE_BIN:-$HOME/.local/bin/claude}"
curl_bin="${CURL_BIN:-curl}"
today="${TODAY:-$(date +%F)}"
report="$report_dir/$today Morning Report.md"

NTFY_URL=""
# shellcheck disable=SC1090
[ -r "$alerts_env" ] && . "$alerts_env"

alert() { # title, message (--data-raw: a message starting with @ is never read as a file)
  [ -n "$NTFY_URL" ] || { echo "No alert address in $alerts_env" >&2; return 1; }
  "$curl_bin" -fsS --max-time 30 -H "Title: $1" --data-raw "$2" "$NTFY_URL" >/dev/null
}
fail() {
  echo "FAILED: $1" >&2
  alert "Morning report FAILED" "$1"
  exit 1
}

if [ -e "$report" ] && [ "${1:-}" != "--force" ]; then
  echo "Today's report already exists."
  exit 0
fi
[ -s "$allow_file" ] || fail "Setup incomplete: no list of allowed tools."
[ -d "$report_dir" ] || fail "Report folder is missing: $report_dir"

tmp="$(mktemp -d)" || fail "Cannot create a temporary folder."
trap 'rm -rf "$tmp"' EXIT

fetch() { "$curl_bin" -fsSL --max-time 60 -o "$tmp/$1" "$2" || rm -f "$tmp/$1"; }
fetch kev.json https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json
fetch bc.xml https://www.bleepingcomputer.com/feed/
fetch thn.xml https://feeds.feedburner.com/TheHackersNews

{
  echo "Today: $today ($(LC_ALL=C date -d "$today" +%A))"
  echo
  echo "## My standing notes"
  cat "$vault/00 Start Here/AI README.md" 2>/dev/null || echo "not available"
  echo
  echo "## Last night's jobs"
  head -c 4000 "$report_dir/$today Night Notes.md" 2>/dev/null || echo "No night job ran."
  echo
  echo "## Last backup"
  head -c 500 "${BACKUP_STATUS:-/var/lib/homeserver/backup/last.txt}" 2>/dev/null || echo "No backup has run."
  echo
  node "$app_dir/digest.js" "$today" "$tmp/kev.json" "$tmp/bc.xml" "$tmp/thn.xml"
} > "$tmp/context.md" || fail "Could not prepare the input for Claude."

# Run from the empty temporary folder so no project instructions or files are picked up.
cd "$tmp" || fail "Cannot enter the temporary folder."
if ! timeout 900 "$claude_bin" -p "$(cat "$app_dir/prompt.md")" \
      --tools "" --permission-mode dontAsk --allowedTools "$(cat "$allow_file")" \
      < context.md > out.md 2> err.txt; then
  fail "Claude stopped: $(cat out.md err.txt | tail -c 300)"
fi

sed -n '/^# Morning Report/,$p' out.md > body.md
[ -s body.md ] || fail "Claude returned no report: $(head -c 300 out.md)"

# Hidden draft name: Obsidian Sync ignores it until it is renamed.
draft="$(mktemp "$report_dir/.report.XXXXXX")" || fail "Cannot write in $report_dir"
{
  printf -- '---\ntitle: "%s Morning Report"\ncreated: %s\ntags: [report]\ntype: log\n---\n\n' "$today" "$today"
  cat body.md
} > "$draft" || fail "Cannot write the report."
chmod 660 "$draft"   # lets the sync user read it
mv -f "$draft" "$report" || fail "Cannot save the report."

summary="$(sed -n 's/^> Summary: *//p' "$report" | head -n 1)"
alert "Morning report ready" "${summary:-Open the report in your vault}" \
  || { echo "Report saved, but the phone alert failed." >&2; exit 1; }
echo "Report saved: $report"
