#!/usr/bin/env bash
# Makes the timed jobs start only at their set times. Safe to run again. It never starts a job
# that has work to do. Run with: sudo bash guard/install.sh
set -euo pipefail

[ "$(id -u)" -eq 0 ] || { echo "Run with sudo: sudo bash $0" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"
units="${UNIT_DIR:-/etc/systemd/system}"
app="${APP_DIR:-/opt/homeserver}"
report_dir="${REPORT_DIR:-/srv/vault/Life/Reports}"
today="${TODAY:-$(date +%F)}"
now="${NOW:-$(date +%H:%M)}"

[ -f "$here/on-time.sh" ] || { echo "Missing $here/on-time.sh" >&2; exit 1; }
install -d -m 755 "$app"
install -m 755 "$here/on-time.sh" "$app/on-time.sh"

# job, name in alerts, set time. The times match the timers.
guarded=()
for entry in "backup|Backup|01:00" "night-notes|Night notes|02:00" "search-index|Search index|03:00" \
             "morning-report|Morning report|07:30"; do
  IFS='|' read -r job name at <<< "$entry"
  [ -f "$units/$job.service" ] || continue
  mkdir -p "$units/$job.service.d"
  printf '[Service]\nExecCondition=%s "%s" %s\n' "$app/on-time.sh" "$name" "$at" > "$units/$job.service.d/on-time.conf"
  chmod 644 "$units/$job.service.d/on-time.conf"
  guarded+=("$job")
done
[ "${#guarded[@]}" -gt 0 ] || { echo "No job is installed yet, so nothing was guarded." >&2; exit 1; }
systemctl daemon-reload

failed=0
for job in "${guarded[@]}"; do
  if systemctl show "$job.service" -p ExecCondition | grep -q 'on-time.sh'; then
    echo "OK    $job starts only at its set time"
  else
    echo "FAIL  $job has no start condition"; failed=1
  fi
done
[ "$failed" -eq 0 ] || exit 1

# Proof on the real machine, only when it cannot cause work: the report does nothing if today's
# report exists, and outside 07:30 to 07:45 the guard should skip it anyway.
minute=$(( 10#${now%:*} * 60 + 10#${now#*:} ))
if [[ " ${guarded[*]} " == *" morning-report "* ]] && [ -e "$report_dir/$today Morning Report.md" ] &&
   { [ "$minute" -lt 450 ] || [ "$minute" -ge 465 ]; }; then
  echo "== Test start outside the set time (your phone should get \"Morning report skipped\")"
  since="$(date '+%F %T')"
  systemctl start morning-report.service || true   # the journal below is what decides
  if journalctl -u morning-report.service --since "$since" --no-pager | grep 'SKIPPED' >/dev/null; then
    echo "OK    a start outside the set time was skipped"
  else
    echo "FAIL  the test start was not skipped"; exit 1
  fi
else
  echo "(No live test: today's report is missing, or it is the report's set time.)"
fi
echo "== Done"
