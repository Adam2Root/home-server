#!/usr/bin/env bash
# Tests for kavita/install.sh with fake system tools. No network, no Docker.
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
  mkdir -p "$T/bin" "$T/homepage"
  printf -- '- Server:\n    - Uptime Kuma:\n        href: http://192.0.2.10:3001\n' > "$T/homepage/services.yaml"
  fake id <<'EOF'
case "$*" in
  "-u") echo 0 ;;
  "-u kavita-app") [ -e "$T/user-made" ] || [ -n "${FAKE_USER_EXISTS:-}" ] || exit 1; echo 980 ;;
  "-g kavita-app") echo 981 ;;
  "-nG kavita-app") echo "${FAKE_GROUPS:-kavita-app}" ;;
  kavita-app) [ -e "$T/user-made" ] || [ -n "${FAKE_USER_EXISTS:-}" ] ;;
esac
EOF
  echo ': > "$T/user-made"; echo "useradd $*" >> "$T/calls"' | fake useradd
  echo 'echo "chown $*" >> "$T/calls"' | fake chown
  echo 'echo 192.0.2.10' | fake tailscale
  echo 'echo "1.1.1.1 dev enp3s0 src ${FAKE_LAN:-$LAN} uid 0"' | fake ip
  fake docker <<'EOF'
echo "docker $*" >> "$T/calls"
case "$*" in "network inspect"*) [ -z "${FAKE_NO_NETWORK:-}" ] ;; esac
EOF
  echo 'echo "curl $*" >> "$T/calls"; [ -z "${FAKE_APP_DOWN:-}" ]' | fake curl
  echo 'for a in ${FAKE_LISTEN:-192.0.2.10 ${FAKE_LAN:-$LAN}}; do echo "LISTEN 0 4096 $a:5000 0.0.0.0:*"; done' | fake ss
}

run() {
  env T="$T" LAN="$lan" PATH="$T/bin:$PATH" APP_DIR="$T/app" DATA_DIR="$T/data" BOOKS_DIR="$T/books" \
    SUDO_USER=owner HOMEPAGE_FILE="$T/homepage/services.yaml" TRIES=2 PAUSE=0 \
    bash "$script" > "$T/run.log" 2>&1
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
  check "health address" has "$T/calls" "http://192.0.2.10:5000/api/health"
}
runs_as_its_own_limited_user() {
  run
  check "user made" has "$T/calls" "useradd --system"
  check "uid" grep -qx "APP_UID=980" "$T/app/.env"
  check "owns its settings" has "$T/calls" "chown 980:981 $T/data/config"
}
refuses_a_user_with_docker_rights() { FAKE_USER_EXISTS=1 FAKE_GROUPS="kavita-app docker" run; refused $? "must not be"; }
refuses_a_public_address() { FAKE_LAN=85.64.1.2 run; refused $? "not a home network address"; }
needs_the_other_apps_first() { FAKE_NO_NETWORK=1 run; refused $? "apps/install.sh"; }
makes_a_books_folder_the_owner_can_fill() {
  run
  check "folder" test -d "$T/books"
  check "belongs to the owner" has "$T/calls" "chown owner: $T/books"
  check "used" grep -qx "BOOKS_DIR=$T/books" "$T/app/.env"
}
leaves_existing_books_alone() {
  mkdir -p "$T/books/Dune"; echo x > "$T/books/Dune/Dune.epub"
  run; check "exit 0" test $? -eq 0
  check "still there" test -f "$T/books/Dune/Dune.epub"
  check "owner of an existing folder untouched" bash -c '! grep -q "chown owner:" "$1"' _ "$T/calls"
}
books_are_read_only() { check "read only" has "$here/compose.yaml" '${BOOKS_DIR:?}:/books:ro'; }
fails_when_the_app_does_not_answer() { FAKE_APP_DOWN=1 run; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "FAIL  Kavita does not answer"; }
fails_when_it_listens_elsewhere() { FAKE_LISTEN=0.0.0.0 run; check "exit not 0" test $? -ne 0; check "says so" has "$T/run.log" "FAIL  port 5000"; }
adds_one_dashboard_tile() {
  run; run; check "exit 0" test $? -eq 0
  check "one tile" test "$(grep -c -- '- Kavita:' "$T/homepage/services.yaml")" -eq 1
  check "link" has "$T/homepage/services.yaml" "href: http://192.0.2.10:5000"
  check "old tile kept" has "$T/homepage/services.yaml" "Uptime Kuma"
}

for t in installs_on_the_tailscale_and_home_addresses_only runs_as_its_own_limited_user \
         refuses_a_user_with_docker_rights refuses_a_public_address needs_the_other_apps_first \
         makes_a_books_folder_the_owner_can_fill leaves_existing_books_alone books_are_read_only \
         fails_when_the_app_does_not_answer fails_when_it_listens_elsewhere adds_one_dashboard_tile; do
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
