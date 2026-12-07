#!/usr/bin/env bash
# Step 2: sync the notes vault to /srv/vault.
# Safe to run again. Run with: sudo bash 20-vault-sync.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
command -v ob >/dev/null || { echo "ob is not installed. Run 10-base.sh first." >&2; exit 1; }
id vault >/dev/null
id claude-web >/dev/null

umask 027   # new files must not be readable by other users
cd /home/vault
as_vault() { runuser -u vault -- env HOME=/home/vault "$@"; }

if as_vault ob sync-list-local 2>/dev/null | grep '/srv/vault' >/dev/null; then
  echo "== Sync is already set up for /srv/vault"
else
  echo "== Sign in to Obsidian (type it here, never in chat)"
  as_vault ob login
  echo "== Your online vaults"
  as_vault ob sync-list-remote
  read -r -p "Type the vault name exactly as listed: " vault_name
  as_vault ob sync-setup --vault "$vault_name" --path /srv/vault --device-name homeserver
fi

echo "== Settings: every file type, no app settings"
as_vault ob sync-config --path /srv/vault --file-types image,audio,video,pdf,unsupported --configs ""

systemctl stop obsidian-sync 2>/dev/null || true
echo "== First download"
as_vault ob sync --path /srv/vault

echo "== Permissions: claude-web gets Store and Blog only"
for d in Store Blog Life; do
  [ -d "/srv/vault/$d" ] || { echo "Missing /srv/vault/$d. Is the PC fully synced? Stopping." >&2; exit 1; }
done
chmod -R o-rwx /srv/vault
setfacl -m u:claude-web:--x /srv/vault
for d in Store Blog; do
  setfacl -R -m u:claude-web:rwX,u:vault:rwX "/srv/vault/$d"
  find "/srv/vault/$d" -type d -exec setfacl -d -m u:claude-web:rwX,u:vault:rwX,o::--- {} +
done

echo "== Keep syncing in the background"
cat > /etc/systemd/system/obsidian-sync.service <<'UNIT'
[Unit]
Description=Obsidian vault sync
Wants=network-online.target
After=network-online.target

[Service]
User=vault
Group=vault
UMask=0027
WorkingDirectory=/srv/vault
ExecStart=/usr/local/bin/ob sync --path /srv/vault --continuous
Restart=always
RestartSec=30

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now obsidian-sync

echo "== Checks"
cd /
failed=0
# Real read attempts only. Ubuntu's Rust "test -r" ignores ACLs and gives wrong answers.
if runuser -u claude-web -- head -c 1 /srv/vault/Blog/CLAUDE.md >/dev/null 2>&1; then
  echo "OK    claude-web reads the blog folder"
else
  echo "FAIL  claude-web cannot read the blog folder"; failed=1
fi
if runuser -u claude-web -- ls /srv/vault/Life >/dev/null 2>&1; then
  echo "FAIL  claude-web can list Life"; failed=1
else
  echo "OK    claude-web cannot list Life"
fi
for private in "/srv/vault/00 Start Here/Profile.md" /srv/vault/CLAUDE.md; do
  if runuser -u claude-web -- head -c 1 "$private" >/dev/null 2>&1; then
    echo "FAIL  claude-web can read $private"; failed=1
  else
    echo "OK    claude-web cannot read $private"
  fi
done
echo "Files on the server, not counting hidden ones: $(find /srv/vault -type f -not -path '*/.*' | wc -l)"

runuser -u claude-web -- bash -c 'echo "sync test from the server" > /srv/vault/Blog/sync-test.md'
sleep 20
echo "Sync service: $(systemctl is-active obsidian-sync)"
journalctl -u obsidian-sync -n 15 --no-pager

[ "$failed" -eq 0 ] || { echo "== A check FAILED"; exit 1; }
echo "== Done"
