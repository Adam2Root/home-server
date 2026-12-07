#!/usr/bin/env bash
# Jellyfin, reachable over Tailscale and the home network only. Safe to run again, for example
# after the media disk is mounted. Run with: sudo bash jellyfin/install.sh
# Without a media disk, --films-on-system-drive keeps films in /srv/library/media instead.
set -euo pipefail

die() { echo "STOP: $1" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die "Run with sudo: sudo bash $0"
here="$(cd "$(dirname "$0")" && pwd)"
app="${APP_DIR:-/opt/homeserver/jellyfin}"
data="${DATA_DIR:-/var/lib/homeserver/jellyfin}"
media_mount="${MEDIA_MOUNT:-/srv/data}"
render_node="${RENDER_NODE:-/dev/dri/renderD128}"
homepage="${HOMEPAGE_FILE:-/opt/homeserver/apps/homepage/services.yaml}"
user=jellyfin-app
films="${LIBRARY_DIR:-/srv/library}/media"
make_films=0
case "${1:-}" in
  "") ;;
  --films-on-system-drive) make_films=1 ;;
  *) die "Unknown option: $1" ;;
esac

for f in compose.yaml compose.gpu.yaml; do [ -f "$here/$f" ] || die "Missing $here/$f"; done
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
mkdir -p "$app" "$data/config" "$data/cache"
chown "$uid:$gid" "$data/config" "$data/cache"

# Without the media disk the app gets an empty folder, so films never land on the system drive
# by accident, hidden later under the disk. Using the system drive has to be asked for once.
if [ "$make_films" -eq 1 ]; then
  mkdir -p "$films/Movies" "$films/Shows"
  chmod 755 "$films" "$films/Movies" "$films/Shows"
  [ -z "${SUDO_USER:-}" ] || chown "$SUDO_USER:" "$films" "$films/Movies" "$films/Shows"
fi
if mountpoint -q "$media_mount" && [ -d "$media_mount/media" ]; then
  media="$media_mount/media"
  if [ -n "$(find "$films" -type f -print -quit 2>/dev/null)" ]; then
    echo "WARN  films in $films are not shown while the media disk is used. Move them to $media."
  fi
elif [ -d "$films" ]; then
  media="$films"
  echo "Films are on the system drive. Copy them to $films/Movies or $films/Shows,"
  echo "then run: chmod -R go+rX $films"
else
  media="$data/no-media-yet"
  mkdir -p "$media"
  echo "The media disk is not mounted yet. When it is, run this again to connect it."
fi

files=(-f "$app/compose.yaml")
render_gid=""
if [ -e "$render_node" ]; then
  render_gid="$(getent group render | cut -d: -f3)"
  [ -n "$render_gid" ] && files+=(-f "$app/compose.gpu.yaml")
fi

cp "$here/compose.yaml" "$here/compose.gpu.yaml" "$app/"
cat > "$app/.env" <<ENV
TS_IP=$ts_ip
LAN_IP=$lan_ip
APP_UID=$uid
APP_GID=$gid
DATA_DIR=$data
MEDIA_DIR=$media
RENDER_GID=$render_gid
ENV

echo "== Downloading and starting Jellyfin"
docker compose --project-directory "$app" "${files[@]}" up -d

echo "== Checks"
failed=0
answered=0
for _ in $(seq 1 "${TRIES:-60}"); do
  if curl -fsS --max-time 5 "http://$ts_ip:8096/health" 2>/dev/null | grep -q Healthy; then answered=1; break; fi
  sleep "${PAUSE:-3}"
done
if [ "$answered" -eq 1 ]; then
  echo "OK    Jellyfin answers at http://$ts_ip:8096 and http://$lan_ip:8096"
else
  echo "FAIL  Jellyfin does not answer"; failed=1
fi
listening="$(ss -ltnH "sport = :8096" | awk '{print $4}' | sort | tr '\n' ' ')"
expected="$(printf '%s:8096\n' "$ts_ip" "$lan_ip" | sort | tr '\n' ' ')"
if [ "$listening" = "$expected" ]; then
  echo "OK    port 8096 listens on Tailscale and the home network only"
else
  echo "FAIL  port 8096 listens on: ${listening:-nothing}"; failed=1
fi
if [ "${#files[@]}" -eq 2 ]; then
  echo "WARN  no built-in graphics found: video conversion would use the processor"
elif docker exec jellyfin /usr/lib/jellyfin-ffmpeg/vainfo 2>/dev/null | grep -q 'VAProfileH264'; then
  echo "OK    video conversion can use the built-in graphics"
else
  echo "WARN  video conversion cannot use the built-in graphics yet. Show this to Claude."
fi

if [ "$failed" -ne 0 ]; then
  docker compose --project-directory "$app" "${files[@]}" logs --tail 30
  die "A check failed."
fi

# One tile on the dashboard. Only adds; your own edits stay.
if [ -f "$homepage" ] && ! grep -q -- '- Jellyfin:' "$homepage"; then
  cat >> "$homepage" <<TILE

- Media:
    - Jellyfin:
        href: http://$ts_ip:8096
        description: Films and shows
        siteMonitor: http://jellyfin:8096/health
TILE
  echo "OK    added a Jellyfin tile to the dashboard"
fi
echo "== Done. Open http://$ts_ip:8096 NOW and create your admin account: until you do, anyone on your network could."
