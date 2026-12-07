#!/usr/bin/env bash
# Phone alerts (ntfy) and the 07:30 morning report. Safe to run again.
# Run with: sudo bash report/install.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
for f in morning-report.sh digest.js prompt.md pick-tools.js; do
  [ -f "$here/$f" ] || { echo "Missing $here/$f" >&2; exit 1; }
done
[ -f "$here/../guard/install.sh" ] || { echo "Copy the guard folder too." >&2; exit 1; }
vault=/srv/vault
[ -d "$vault/Life" ] && [ -d "$vault/00 Start Here" ] || { echo "The vault is not synced to $vault" >&2; exit 1; }

echo "== Phone alerts (ntfy, reachable only over Tailscale)"
ts_ip="$(tailscale ip -4 | head -n 1)"
[ -n "$ts_ip" ] || { echo "Tailscale has no address. Is it running?" >&2; exit 1; }
# Lets the alert server start even if Tailscale comes up after Docker at boot.
echo 'net.ipv4.ip_nonlocal_bind = 1' > /etc/sysctl.d/90-homeserver.conf
sysctl -q -p /etc/sysctl.d/90-homeserver.conf
if ! docker container inspect ntfy >/dev/null 2>&1; then
  docker run -d --name ntfy --restart unless-stopped -p "$ts_ip:8090:80" \
    -v ntfy-cache:/var/cache/ntfy binwiederhier/ntfy serve --cache-file /var/cache/ntfy/cache.db
fi
docker start ntfy >/dev/null

getent group homealerts >/dev/null || groupadd --system homealerts
install -d -m 755 /etc/homeserver
if [ ! -s /etc/homeserver/alerts.env ]; then
  topic="home-$(od -An -N12 -tx1 /dev/urandom | tr -d ' \n')"
  printf 'NTFY_URL=http://%s:8090/%s\n' "$ts_ip" "$topic" > /etc/homeserver/alerts.env
fi
chown root:homealerts /etc/homeserver/alerts.env
chmod 640 /etc/homeserver/alerts.env

echo "== Limited user for notes and reports"
home=/home/claude-notes
id claude-notes >/dev/null 2>&1 || useradd --create-home --shell /bin/bash claude-notes
if id -nG claude-notes | tr ' ' '\n' | grep -qxE 'sudo|docker'; then
  echo "claude-notes is in the sudo or docker group, which it must not be." >&2; exit 1
fi
chmod 750 "$home"
usermod -aG homealerts claude-notes
install -d -o claude-notes -g claude-notes -m 700 "$home/jobs"
if [ ! -x "$home/.local/bin/claude" ]; then
  runuser -l claude-notes -c 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
fi

echo "== Vault access: reads '00 Start Here', writes Life/Reports, nothing else"
[ -d "$vault/Life/Reports" ] || install -d -o vault -g vault -m 750 "$vault/Life/Reports"
setfacl -m u:claude-notes:--x "$vault" "$vault/Life"
setfacl -R -m u:claude-notes:rX "$vault/00 Start Here"
find "$vault/00 Start Here" -type d -exec setfacl -d -m u:claude-notes:rX,u:vault:rwX,o::--- {} +
setfacl -R -m u:claude-notes:rwX,u:vault:rwX "$vault/Life/Reports"
setfacl -d -m u:claude-notes:rwX,u:vault:rwX,o::--- "$vault/Life/Reports"

install -d -m 755 /opt/homeserver
install -m 755 "$here/morning-report.sh" /opt/homeserver/
install -m 644 "$here/digest.js" "$here/prompt.md" "$here/pick-tools.js" /opt/homeserver/

cd "$home"
claude="$home/.local/bin/claude"
as_notes() { runuser -u claude-notes -- env HOME="$home" MCP_CONNECTION_NONBLOCKING=false "$@"; }

if ! as_notes "$claude" auth status >/dev/null 2>&1; then
  echo "== Sign in with your Claude plan: open the link on your PC, approve, paste the code here"
  as_notes "$claude" auth login
fi

echo "== Finding your Gmail, Calendar and Todoist tools"
stream="$(as_notes timeout 300 "$claude" -p "Reply with the single word OK" --output-format stream-json --verbose --tools "")"
allow="$(printf '%s\n' "$stream" | as_notes node /opt/homeserver/pick-tools.js)"
printf '%s\n' "$allow" | as_notes tee "$home/jobs/allowed-tools.txt" >/dev/null
echo "Claude may use only: ${allow//,/ }"

echo "== Daily timer, 07:30"
cat > /etc/systemd/system/morning-report.service <<'UNIT'
[Unit]
Description=Morning report
Wants=network-online.target
After=network-online.target obsidian-sync.service docker.service

[Service]
Type=oneshot
User=claude-notes
Environment=HOME=/home/claude-notes MCP_CONNECTION_NONBLOCKING=false
ExecStart=/opt/homeserver/morning-report.sh
TimeoutStartSec=1200
UNIT
cat > /etc/systemd/system/morning-report.timer <<'UNIT'
[Unit]
Description=Morning report every day at 07:30

[Timer]
OnCalendar=*-*-* 07:30:00
Persistent=false

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now morning-report.timer
echo "== Only at its set time"
bash "$here/../guard/install.sh"

echo "== Check what claude-notes can reach (real reads)"
cd /
failed=0
runuser -u claude-notes -- head -c 1 "$vault/00 Start Here/AI README.md" >/dev/null 2>&1 \
  || { echo "FAIL  cannot read the AI README"; failed=1; }
for private in "$vault/Life" "$vault/Store" "$vault/Daily Notes"; do
  if runuser -u claude-notes -- ls "$private" >/dev/null 2>&1; then echo "FAIL  can list $private"; failed=1; fi
done
[ "$failed" -eq 0 ] && echo "OK    reads only what it should"

echo
echo "== Your phone"
echo "1. Turn Tailscale on. 2. Open the ntfy app, add a subscription."
echo "   Turn on 'Use another server' and enter:  http://$ts_ip:8090"
echo "   Topic:  $(sed -n 's#^NTFY_URL=.*/##p' /etc/homeserver/alerts.env)"
read -r -p "Press Enter when the phone is subscribed... " _
runuser -u claude-notes -- bash -c '. /etc/homeserver/alerts.env; curl -fsS --max-time 30 -H "Title: Test" -d "Alerts from your server work" "$NTFY_URL" >/dev/null'
echo "Test alert sent. It should be on your phone now."

echo "== First report now (a few minutes)"
# Run directly: the service itself starts only at its set time.
runuser -u claude-notes -- env HOME="$home" MCP_CONNECTION_NONBLOCKING=false /opt/homeserver/morning-report.sh || failed=1
runuser -u vault -- bash -c 'f="/srv/vault/Life/Reports/$(date +%F) Morning Report.md"; head -c 1 "$f" >/dev/null && grep -m1 "^> Summary" "$f"' || failed=1
systemctl list-timers morning-report.timer --no-pager

[ "$failed" -eq 0 ] || { echo "== A check FAILED"; exit 1; }
echo "== Done"
