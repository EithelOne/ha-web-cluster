#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEMP_ROOT="$(mktemp -d)"

cleanup() {
  for pid_file in "$TEMP_ROOT/a.pid" "$TEMP_ROOT/b.pid"; do
    if [ -f "$pid_file" ]; then
      read -r pid < "$pid_file" || true
      if [[ "${pid:-}" =~ ^[0-9]+$ ]]; then
        kill "$pid" 2>/dev/null || true
      fi
    fi
  done
  rm -rf "$TEMP_ROOT"
}
trap cleanup EXIT

find_free_port() {
  python3 -c 'import socket; sock = socket.socket(); sock.bind(("", 0)); print(sock.getsockname()[1]); sock.close()'
}
PORT_A="${PORT_A:-$(find_free_port)}"
PORT_B="${PORT_B:-$(find_free_port)}"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

assert_contains() {
  local file=$1
  local expected=$2
  grep -Fq -- "$expected" "$file" || fail "$file does not contain: $expected"
}

for service in a b; do
  script="$REPO_ROOT/backend-$service/deploy.sh"
  assert_contains "$script" 'DOCROOT="${DOCROOT:-'
  assert_contains "$script" 'PIDFILE="${PIDFILE:-'
  assert_contains "$script" 'LOGFILE="${LOGFILE:-'
done

[ "$PORT_A" != "$PORT_B" ] || fail "A and B must use different ports"

DOCROOT="$TEMP_ROOT/a" \
PIDFILE="$TEMP_ROOT/a.pid" \
LOGFILE="$TEMP_ROOT/a.log" \
  "$REPO_ROOT/backend-a/deploy.sh" "$PORT_A"

DOCROOT="$TEMP_ROOT/b" \
PIDFILE="$TEMP_ROOT/b.pid" \
LOGFILE="$TEMP_ROOT/b.log" \
  "$REPO_ROOT/backend-b/deploy.sh" "$PORT_B"

body_a="$(curl --noproxy '*' --fail --silent "http://127.0.0.1:${PORT_A}/healthz")"
body_b="$(curl --noproxy '*' --fail --silent "http://127.0.0.1:${PORT_B}/healthz")"
[ "$body_a" = '{"status":"ok"}' ] || fail "Backend A health body was: $body_a"
[ "$body_b" = "$body_a" ] || fail "Backend B health body differs: $body_b"

assert_contains "$TEMP_ROOT/a/index.html" 'Backend A'
assert_contains "$TEMP_ROOT/b/index.html" 'Backend B'
if grep -Fq '192.168.10.13' "$TEMP_ROOT/a/index.html"; then
  fail "Backend A page still contains the old fixed node address"
fi
if grep -Fq '192.168.10.14' "$TEMP_ROOT/b/index.html"; then
  fail "Backend B page still contains the old fixed node address"
fi

old_a_pid="$(cat "$TEMP_ROOT/a.pid")"
DOCROOT="$TEMP_ROOT/a" \
PIDFILE="$TEMP_ROOT/a.pid" \
LOGFILE="$TEMP_ROOT/a.log" \
  "$REPO_ROOT/backend-a/deploy.sh" "$PORT_A"

new_a_pid="$(cat "$TEMP_ROOT/a.pid")"
[ "$new_a_pid" != "$old_a_pid" ] || fail "Backend A was not restarted"
if kill -0 "$old_a_pid" 2>/dev/null; then
  fail "Backend A's previous process is still running after redeployment"
fi
body_a="$(curl --noproxy '*' --fail --silent "http://127.0.0.1:${PORT_A}/healthz")"
[ "$body_a" = '{"status":"ok"}' ] || fail "Backend A failed after redeployment"

echo "PASS: A/B run independently, expose matching health checks, and redeploy cleanly."
