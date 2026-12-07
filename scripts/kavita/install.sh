#!/usr/bin/env bash
# Kavita ebook library, reachable over Tailscale and the home network only. Safe to run again.
# Run with: sudo bash kavita/install.sh
set -euo pipefail

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
here="$(cd "$(dirname "$0")" && pwd)"
app="${APP_DIR:-/opt/homeserver/kavita}"
data="${DATA_DIR:-/var/lib/homeserver/kavita}"
books="${BOOKS_DIR:-/srv/library/books}"
homepage="${HOMEPAGE_FILE:-/opt/homeserver/apps/homepage/services.yaml}"
owner="${SUDO_USER:-}"
user=kavita-app

[ -f "$here/compose.yaml" ] || die "Missing $here/compose.yaml"
ts_ip="$(tailscale ip -4 | head -n 1)"
[ -n "$ts_ip" ] || die "Tailscale has no address. Is it running?"
# The address used on the home network. Never publish the app on a public one.
lan_ip="$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1)"
[[ $lan_ip =~ ^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]] ||
  die "'$lan_ip' is not a home network address."
docker network inspect homeserver-apps_default >/dev/null 2>&1 || die "Run apps/install.sh first."

echo "== Limited user"
id "$user" >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin "$user"
if id -nG "$user" | tr ' ' '\n' | grep -qxE 'sudo|docker'; then
  die "$user is in the sudo or docker group, which it must not be."
fi
uid="$(id -u "$user")"
gid="$(id -g "$user")"
mkdir -p "$app" "$data/config"
chown "$uid:$gid" "$data/config"
# A new books folder belongs to the person installing, so books can be copied in without sudo.
if [ ! -d "$books" ]; then
  mkdir -p "$books"
  chmod 755 "$books"
  [ -z "$owner" ] || chown "$owner:" "$books"
fi

cp "$here/compose.yaml" "$app/"
cat > "$app/.env" <<ENV
TS_IP=$ts_ip
LAN_IP=$lan_ip
APP_UID=$uid
APP_GID=$gid
DATA_DIR=$data
BOOKS_DIR=$books
ENV

echo "== Downloading and starting Kavita"
docker compose --project-directory "$app" -f "$app/compose.yaml" up -d

echo "== Checks"
failed=0
answered=0
for _ in $(seq 1 "${TRIES:-60}"); do
  if curl -fsS --max-time 5 -o /dev/null "http://$ts_ip:5000/api/health" 2>/dev/null; then answered=1; break; fi
  sleep "${PAUSE:-3}"
done
if [ "$answered" -eq 1 ]; then
  echo "OK    Kavita answers at http://$ts_ip:5000 and http://$lan_ip:5000"
else
  echo "FAIL  Kavita does not answer"; failed=1
fi
listening="$(ss -ltnH "sport = :5000" | awk '{print $4}' | sort | tr '\n' ' ')"
expected="$(printf '%s:5000\n' "$ts_ip" "$lan_ip" | sort | tr '\n' ' ')"
if [ "$listening" = "$expected" ]; then
  echo "OK    port 5000 listens on Tailscale and the home network only"
else
  echo "FAIL  port 5000 listens on: ${listening:-nothing}"; failed=1
fi
if [ "$failed" -ne 0 ]; then
  docker compose --project-directory "$app" -f "$app/compose.yaml" logs --tail 30
  die "A check failed."
fi

# One tile on the dashboard. Only adds; your own edits stay.
if [ -f "$homepage" ] && ! grep -q -- '- Kavita:' "$homepage"; then
  cat >> "$homepage" <<TILE

- Books:
    - Kavita:
        href: http://$ts_ip:5000
        description: Ebooks and comics
        siteMonitor: http://kavita:5000/api/health
TILE
  echo "OK    added a Kavita tile to the dashboard"
fi
echo "Books go in $books, each book or series in its own folder."
echo "== Done. Open http://$ts_ip:5000 NOW and create your admin account: until you do, anyone on your network could."
