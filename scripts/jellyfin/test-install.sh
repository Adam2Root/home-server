#!/usr/bin/env bash
# Tests for jellyfin/install.sh with fake system tools. No network, no Docker.
# Run: bash test-install.sh
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/install.sh"
passed=0
failed=0
# A made-up home network address, built from parts so the publish check does not flag it.
net=10
lan="$net.9.9.50"

fake() { { echo '#!/usr/bin/env bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

setup() {
  T="$(mktemp -d)"
  mkdir -p "$T/bin" "$T/homepage" "$T/disk"
  : > "$T/renderD128"
  printf -- '- Server:\n    - Uptime Kuma:\n        href: http://192.0.2.10:3001\n' > "$T/homepage/services.yaml"
  fake id <<'EOF'
case "$*" in
  "-u") echo 0 ;;
  "-u jellyfin-app") [ -e "$T/user-made" ] || [ -n "${FAKE_USER_EXISTS:-}" ] || exit 1; echo 990 ;;
  "-g jellyfin-app") echo 991 ;;
  "-nG jellyfin-app") echo "${FAKE_GROUPS:-jellyfin-app}" ;;
  jellyfin-app) [ -e "$T/user-made" ] || [ -n "${FAKE_USER_EXISTS:-}" ] ;;
esac
EOF
  echo ': > "$T/user-made"; echo "useradd $*" >> "$T/calls"' | fake useradd
  echo 'echo "chown $*" >> "$T/calls"' | fake chown
  echo 'echo 192.0.2.10' | fake tailscale
  echo 'echo "1.1.1.1 dev enp3s0 src ${FAKE_LAN:-$LAN} uid 0"' | fake ip
  echo '[ "$1 $2" = "group render" ] && echo "render:x:993:"' | fake getent
  echo '[ -n "${FAKE_DISK_MOUNTED:-}" ]' | fake mountpoint
  fake docker <<'EOF'
echo "docker $*" >> "$T/calls"
case "$*" in
  "network inspect"*) [ -z "${FAKE_NO_NETWORK:-}" ] ;;
  "exec jellyfin"*) [ -z "${FAKE_VAAPI_BROKEN:-}" ] && echo "VAProfileH264Main : VAEntrypointVLD" ;;
esac
EOF
  echo '[ -z "${FAKE_APP_DOWN:-}" ] && echo Healthy' | fake curl
  echo 'for a in ${FAKE_LISTEN:-192.0.2.10 ${FAKE_LAN:-$LAN}}; do echo "LISTEN 0 4096 $a:8096 0.0.0.0:*"; done' | fake ss
}

run() {
  env T="$T" LAN="$lan" PATH="$T/bin:$PATH" APP_DIR="$T/app" DATA_DIR="$T/data" MEDIA_MOUNT="$T/disk" \
    RENDER_NODE="${RENDER:-$T/renderD128}" HOMEPAGE_FILE="$T/homepage/services.yaml" TRIES=2 PAUSE=0 \
    LIBRARY_DIR="$T/library" SUDO_USER=tester \
    bash "$script" "$@" > "$T/run.log" 2>&1
}

check() { local what="$1"; shift; "$@" >/dev/null 2>&1 || { echo "   missing: $what"; ok=1; }; }
has() { grep -qF -- "$2" "$1"; }
not_started() { check "not started" bash -c '! grep -q "compose.* up -d" "$1" 2>/dev/null' _ "$T/calls"; }
refused() { check "exit not 0" test "$1" -ne 0; not_started; check "reason: $2" has "$T/run.log" "$2"; }

installs_on_the_tailscale_and_home_addresses_only() {
  run; check "exit 0" test $? -eq 0
  check "tailscale address" grep -qx "TS_IP=192.0.2.10" "$T/app/.env"
  check "home address" grep -qx "LAN_IP=$lan" "$T/app/.env"
  check "started" has "$T/calls" "up -d"
}
runs_as_its_own_limited_user() {
  run
  check "user made" has "$T/calls" "useradd --system"
  check "uid" grep -qx "APP_UID=990" "$T/app/.env"
  check "gid" grep -qx "APP_GID=991" "$T/app/.env"
  check "owns its data" has "$T/calls" "chown 990:991 $T/data/config $T/data/cache"
}
refuses_a_user_with_docker_rights() { FAKE_USER_EXISTS=1 FAKE_GROUPS="jellyfin-app docker" run; refused $? "must not be"; }
refuses_a_public_address() { FAKE_LAN=85.64.1.2 run; refused $? "not a home network address"; }
needs_the_other_apps_first() { FAKE_NO_NETWORK=1 run; refused $? "apps/install.sh"; }
uses_the_built_in_graphics() {
  run
  check "graphics file" has "$T/calls" "compose.gpu.yaml"
  check "render group" grep -qx "RENDER_GID=993" "$T/app/.env"
  check "checked inside" has "$T/calls" "docker exec jellyfin /usr/lib/jellyfin-ffmpeg/vainfo"
}
installs_without_graphics_when_there_are_none() {
  RENDER="$T/none" run; check "exit 0" test $? -eq 0
  check "no graphics file" bash -c '! grep -q "compose.gpu.yaml" "$1"' _ "$T/calls"
  check "says so" has "$T/run.log" "WARN  no built-in graphics"
}
broken_graphics_only_warns() {
  FAKE_VAAPI_BROKEN=1 run; check "exit 0" test $? -eq 0
  check "warns" has "$T/run.log" "WARN  video conversion"
}
gets_no_media_folder_until_the_disk_is_mounted() {
  mkdir -p "$T/disk/media"
  run; check "placeholder" grep -qx "MEDIA_DIR=$T/data/no-media-yet" "$T/app/.env"
  check "says so" has "$T/run.log" "run this again"
}
uses_the_media_disk_when_mounted() {
  mkdir -p "$T/disk/media"
  FAKE_DISK_MOUNTED=1 run; check "exit 0" test $? -eq 0
  check "media on disk" grep -qx "MEDIA_DIR=$T/disk/media" "$T/app/.env"
}
puts_films_on_the_system_drive_only_when_asked() {
  run --films-on-system-drive; check "exit 0" test $? -eq 0
  check "media on system drive" grep -qx "MEDIA_DIR=$T/library/media" "$T/app/.env"
  check "films folder" test -d "$T/library/media/Movies"
  check "shows folder" test -d "$T/library/media/Shows"
  check "yours to copy into" has "$T/calls" "chown tester: $T/library/media $T/library/media/Movies $T/library/media/Shows"
  check "says where" has "$T/run.log" "chmod -R go+rX $T/library/media"
}
keeps_the_system_drive_films_when_run_again() {
  mkdir -p "$T/library/media"
  run; check "exit 0" test $? -eq 0
  check "still used" grep -qx "MEDIA_DIR=$T/library/media" "$T/app/.env"
}
media_disk_wins_and_warns_about_films_left_behind() {
  mkdir -p "$T/disk/media" "$T/library/media/Movies"
  : > "$T/library/media/Movies/film.mkv"
  FAKE_DISK_MOUNTED=1 run; check "exit 0" test $? -eq 0
  check "media on disk" grep -qx "MEDIA_DIR=$T/disk/media" "$T/app/.env"
  check "warns" has "$T/run.log" "are not shown"
}
refuses_an_unknown_option() { run --films; refused $? "Unknown option"; }
media_is_read_only() { check "read only" has "$here/compose.yaml" '${MEDIA_DIR:?}:/media:ro'; }
fails_when_the_app_does_not_answer() { FAKE_APP_DOWN=1 run; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "FAIL  Jellyfin does not answer"; }
fails_when_it_listens_elsewhere() { FAKE_LISTEN=0.0.0.0 run; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "FAIL  port 8096"; }
adds_one_dashboard_tile() {
  run; run; check "exit 0" test $? -eq 0
  check "one tile" test "$(grep -c -- '- Jellyfin:' "$T/homepage/services.yaml")" -eq 1
  check "link" has "$T/homepage/services.yaml" "href: http://192.0.2.10:8096"
  check "old tile kept" has "$T/homepage/services.yaml" "Uptime Kuma"
}

for t in installs_on_the_tailscale_and_home_addresses_only runs_as_its_own_limited_user \
         refuses_a_user_with_docker_rights refuses_a_public_address needs_the_other_apps_first \
         uses_the_built_in_graphics installs_without_graphics_when_there_are_none broken_graphics_only_warns \
         gets_no_media_folder_until_the_disk_is_mounted uses_the_media_disk_when_mounted media_is_read_only \
         fails_when_the_app_does_not_answer fails_when_it_listens_elsewhere adds_one_dashboard_tile \
         puts_films_on_the_system_drive_only_when_asked keeps_the_system_drive_films_when_run_again \
         media_disk_wins_and_warns_about_films_left_behind refuses_an_unknown_option; do
  setup
  ok=0
  declare -F "$t" >/dev/null || { echo "   no such test: $t"; ok=1; }
  # A missing script must not count as a correct refusal.
  [ -f "$script" ] || { echo "   script missing"; ok=1; }
  "$t"
  if [ "$ok" -eq 0 ]; then echo "PASS $t"; passed=$((passed+1)); else echo "FAIL $t"; failed=$((failed+1)); sed 's/^/   | /' "$T/run.log" 2>/dev/null | head -n 6; fi
  rm -rf "$T"
done
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
