#!/usr/bin/env bash
# Step 1: limited users and software.
# Safe to run twice. Run with: sudo bash 10-base.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }

echo "== Ubuntu packages"
apt-get update
apt-get install -y nodejs npm tigervnc-standalone-server tigervnc-tools novnc websockify openbox acl curl

node_major="$(node -p 'process.versions.node.split(".")[0]')"
[ "$node_major" -ge 22 ] || { echo "Node $node_major is too old (need 22 or newer). Stopping." >&2; exit 1; }

echo "== Limited users"
for u in vault claude-web; do
  id "$u" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$u"
  if id -nG "$u" | tr ' ' '\n' | grep -qxE 'sudo|docker'; then
    echo "$u is in the sudo or docker group, which it must not be. Stopping." >&2
    exit 1
  fi
  chmod 750 "/home/$u"
done
[ -d /srv/vault ] || install -d -o vault -g vault -m 750 /srv/vault

echo "== Google Chrome"
if ! command -v google-chrome >/dev/null; then
  tmp="$(mktemp -d)"
  chmod 755 "$tmp"   # lets apt read the downloaded file
  curl -fL --proto '=https' -o "$tmp/google-chrome.deb" \
    https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
  apt-get install -y "$tmp/google-chrome.deb"
  rm -rf "$tmp"
fi

echo "== Obsidian Headless and Playwright MCP"
npm install -g obsidian-headless @playwright/mcp

echo "== Claude Code for claude-web"
if [ ! -x /home/claude-web/.local/bin/claude ]; then
  runuser -l claude-web -c 'set -o pipefail; curl -fsSL https://claude.ai/install.sh | bash'
fi

echo "== Result"
node -v
google-chrome --version
runuser -l claude-web -c '"$HOME/.local/bin/claude" --version'
npm ls -g --depth=0
echo "Commands installed by npm:"
ls "$(npm prefix -g)/bin"
id vault
id claude-web
echo "== Done"
