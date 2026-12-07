#!/usr/bin/env bash
# Uptime Kuma (the monitor), reachable over Tailscale only. Safe to run again.
# The old Homepage dashboard was removed on 2026-12-06; the custom dashboard in scripts/dashboard replaced it.
# Run with: sudo bash apps/install.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
for f in compose.yaml heartbeat.sh; do
  [ -f "$here/$f" ] || { echo "Missing $here/$f" >&2; exit 1; }
done
ts_ip="$(tailscale ip -4 | head -n 1)"
[ -n "$ts_ip" ] || { echo "Tailscale has no address. Is it running?" >&2; exit 1; }
docker container inspect ntfy >/dev/null 2>&1 || { echo "Run report/install.sh first (ntfy is missing)." >&2; exit 1; }

app=/opt/homeserver/apps
install -d -m 755 /opt/homeserver "$app"
install -m 644 "$here/compose.yaml" "$app/compose.yaml"
install -m 755 "$here/heartbeat.sh" /opt/homeserver/heartbeat.sh
cat > "$app/.env" <<ENV
TS_IP=$ts_ip
ENV

echo "== Starting the monitor"
docker compose --project-directory "$app" -f "$app/compose.yaml" up -d

# Lets the monitor and dashboard reach the alert service by its name, "ntfy".
network=homeserver-apps_default
docker network inspect "$network" --format '{{range .Containers}}{{.Name}} {{end}}' | grep -qw ntfy ||
  docker network connect "$network" ntfy

echo "== Checks"
failed=0
for target in "Uptime Kuma|http://$ts_ip:3001"; do
  name="${target%%|*}"; url="${target#*|}"; ok=0
  for _ in $(seq 1 40); do
    if curl -fsSL --max-time 5 -o /dev/null "$url"; then ok=1; break; fi
    sleep 3
  done
  if [ "$ok" -eq 1 ]; then echo "OK    $name answers at $url"; else echo "FAIL  $name does not answer at $url"; failed=1; fi
done
for port in 3001; do
  listening="$(ss -ltnH "sport = :$port" | awk '{print $4}' | tr '\n' ' ')"
  if [ "$listening" = "$ts_ip:$port " ]; then
    echo "OK    port $port listens on Tailscale only"
  else
    echo "FAIL  port $port listens on: ${listening:-nothing}"; failed=1
  fi
done
if [ "$failed" -ne 0 ]; then
  docker compose --project-directory "$app" -f "$app/compose.yaml" logs --tail 20
  echo "== A check FAILED"
  exit 1
fi
echo "== Done. Next: open http://$ts_ip:3001 and create your Uptime Kuma account."
