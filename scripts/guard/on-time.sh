#!/usr/bin/env bash
# Lets a timed job start only at its set time, with a correct clock. systemd runs it as the
# job's ExecCondition. A timer can also fire when the clock jumps forward, for example after
# the BIOS was reset, and Persistent=false does not stop that.
# Usage: on-time.sh "<job name>" <HH:MM>
# Exit 0: start. Exit 1: skip the job (not a failure). Exit 255: wrong setting.
set -uo pipefail
job="${1:-}"
at="${2:-}"
window="${WINDOW_MINUTES:-15}"
alerts_env="${ALERTS_ENV:-/etc/homeserver/alerts.env}"
curl_bin="${CURL_BIN:-curl}"

[[ -n $job && $at =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] ||
  { echo "Usage: on-time.sh \"<job name>\" <HH:MM>" >&2; exit 255; }

minutes() { echo $(( 10#${1%:*} * 60 + 10#${1#*:} )); }
now="${NOW:-$(date +%H:%M)}"
late=$(( ($(minutes "$now") - $(minutes "$at") + 1440) % 1440 ))

reason=""
[ "$late" -lt "$window" ] || reason="it is $now, not $at"
# A wrong clock can show the right time at the wrong moment.
[ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ] ||
  reason="the clock is not synchronized"
[ -n "$reason" ] || exit 0

echo "SKIPPED: $job: $reason"
if [ -z "${QUIET:-}" ] && [ -r "$alerts_env" ]; then
  NTFY_URL=""
  # shellcheck disable=SC1090
  . "$alerts_env"
  [ -n "$NTFY_URL" ] && "$curl_bin" -fsS --max-time 30 -H "Title: $job skipped" \
    --data-raw "Not started: $reason. It runs again at its next set time." "$NTFY_URL" >/dev/null
fi
exit 1
