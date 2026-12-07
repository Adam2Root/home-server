#!/usr/bin/env bash
# Installs the night notes job and does a dry run on the oldest waiting note.
# It does NOT turn on the 02:00 timer. Safe to run again.
# Run with: sudo bash night/install.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
for f in night-notes.sh validate.js prompt.md; do
  [ -f "$here/$f" ] || { echo "Missing $here/$f" >&2; exit 1; }
done
[ -f "$here/../guard/install.sh" ] || { echo "Copy the guard folder too." >&2; exit 1; }
home=/home/claude-notes
claude="$home/.local/bin/claude"
id claude-notes >/dev/null 2>&1 && [ -x "$claude" ] || { echo "Run report/install.sh first." >&2; exit 1; }
grep -q "Night job on the home server" /srv/vault/CLAUDE.md ||
  { echo "The new vault rules have not synced yet. Open Obsidian on the PC, wait, and run this again." >&2; exit 1; }

umask 027
install -d -m 755 /opt/homeserver /opt/homeserver/night /var/lib/homeserver
install -d -m 711 /var/lib/homeserver/night
install -d -m 700 /var/backups/vault-snapshots
install -m 755 "$here/night-notes.sh" /opt/homeserver/night/
install -m 644 "$here/validate.js" "$here/prompt.md" /opt/homeserver/night/
if [ -f "$here/../report/morning-report.sh" ]; then
  echo "== Updating the morning report so it includes the night job"
  install -m 755 "$here/../report/morning-report.sh" /opt/homeserver/
  install -m 644 "$here/../report/prompt.md" /opt/homeserver/
fi

echo "== Checking that Claude gets file tools only"
tools="$(cd /var/lib/homeserver && runuser -u claude-notes -- env HOME="$home" ENABLE_CLAUDEAI_MCP_SERVERS=false \
  timeout 300 "$claude" -p "Reply with the single word OK" --output-format stream-json --verbose \
  --tools "Read,Glob,Grep,Edit,Write" --strict-mcp-config |
  node -e 'const init=require("fs").readFileSync(0,"utf8").split("\n").map(l=>{try{return JSON.parse(l)}catch{return {}}})
    .find(e=>e.type==="system"&&e.subtype==="init"); console.log((init?.tools??[]).join(" "))')"
echo "Tools: ${tools:-none reported}"
for need in Read Edit Write; do
  grep -qw "$need" <<< "$tools" || { echo "The $need tool is missing. Stopping." >&2; exit 1; }
done
if grep -qE '(^| )(Bash|WebFetch|WebSearch|mcp__)' <<< "$tools"; then
  echo "Claude has a shell, web or connector tool, which this job must not have. Stopping." >&2
  exit 1
fi

cat > /etc/systemd/system/night-notes.service <<'UNIT'
[Unit]
Description=Night notes
Wants=network-online.target
After=network-online.target obsidian-sync.service docker.service

[Service]
Type=oneshot
UMask=0027
ExecStart=/opt/homeserver/night/night-notes.sh
TimeoutStartSec=7200
UNIT
cat > /etc/systemd/system/night-notes.timer <<'UNIT'
[Unit]
Description=Night notes every day at 02:00

[Timer]
OnCalendar=*-*-* 02:00:00
Persistent=false

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
echo "== Only at its set time"
bash "$here/../guard/install.sh"

echo "== Dry run on the oldest waiting note. Nothing in the vault changes. This can take a while."
if MAX_NOTES=1 /opt/homeserver/night/night-notes.sh --dry-run; then
  echo "== Done. Read Life/Reports/$(date +%F) Night Notes (dry run).md on your PC."
else
  echo "== The dry run found a problem. Read Life/Reports/$(date +%F) Night Notes (dry run).md" >&2
  exit 1
fi
echo "The 02:00 timer is OFF. After you approve the dry run: sudo systemctl enable --now night-notes.timer"
