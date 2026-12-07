#!/usr/bin/env bash
# Installs the search index job and does a dry run on sample pages. It sets no timer.
# Also installs the night job's new prompt, so new pages get a "Find this when" section.
# Run with: sudo bash search/install.sh
set -euo pipefail

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
here="$(cd "$(dirname "$0")" && pwd)"
units="${UNIT_DIR:-/etc/systemd/system}"
app="${APP_DIR:-/opt/homeserver}"
vault="${VAULT_DIR:-/srv/vault}"
claude="${CLAUDE_BIN:-/home/claude-notes/.local/bin/claude}"
node_bin="${NODE_BIN:-/usr/bin/node}"
run_dir="${RUN_DIR:-/var/lib/homeserver}"

for f in search-index.js prompt.md hub-prompt.md ../night/prompt.md; do
  [ -f "$here/$f" ] || die "Missing $here/$f (copy the search and night folders)."
done
[ -x "$claude" ] || die "Claude Code is not installed for claude-notes. Run report/install.sh first."
[ -x "$node_bin" ] || die "Node.js is missing at $node_bin."
grep -q "Search pass" "$vault/CLAUDE.md" ||
  die "The new vault rules have not synced yet. Open Obsidian on the PC, wait, and run this again."

echo "== Checking that Claude gets no tools at all"
tools="$(cd "$run_dir" && runuser -u claude-notes -- env HOME=/home/claude-notes ENABLE_CLAUDEAI_MCP_SERVERS=false \
  timeout 300 "$claude" -p "Reply with the single word OK" --output-format stream-json --verbose \
  --tools "" --strict-mcp-config |
  node -e 'const init=require("fs").readFileSync(0,"utf8").split("\n").map(l=>{try{return JSON.parse(l)}catch{return {}}})
    .find(e=>e.type==="system"&&e.subtype==="init"); console.log(init?`found ${(init.tools??[]).join(" ")}`:"unknown")')"
[ "$tools" = "found " ] || die "Claude must have no tools here, but reported: ${tools:-nothing}"
echo "OK    no tools"

umask 022
install -d -m 755 "$app" "$app/search" "$app/night"
install -m 644 "$here/search-index.js" "$here/prompt.md" "$here/hub-prompt.md" "$app/search/"
install -m 644 "$here/../night/prompt.md" "$app/night/"

cat > "$units/search-index.service" <<UNIT
[Unit]
Description=Search index
Wants=network-online.target
After=network-online.target obsidian-sync.service docker.service

[Service]
Type=oneshot
UMask=0027
# Waits if the night notes job is still writing.
ExecStart=/usr/bin/flock -w 3600 /var/lib/homeserver/night/lock $node_bin $app/search/search-index.js
TimeoutStartSec=14400
UNIT
systemctl daemon-reload

echo "== Dry run on a few sample pages. Nothing in the wiki changes. This takes a few minutes."
report="the newest '$(date +%F) Search Index (dry run)' report in Life/Reports"
if "$node_bin" "$app/search/search-index.js" --dry-run --sample; then
  echo "== Done. Read $report on your PC."
else
  die "The dry run had a problem. Read $report."
fi
echo "No timer is set. After you approve the dry run: sudo bash search/schedule.sh"
