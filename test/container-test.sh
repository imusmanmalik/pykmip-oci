#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <runtime-image> <test-image>" >&2
  exit 2
fi

runtime_image=$1
test_image=$2
test_dir=$(cd "$(dirname "$0")" && pwd)
venv_python=/opt/pykmip/bin/python
port=5696
# RotatingFileHandler in the server rolls over at 1000000 bytes.
log_bytes_target=1200000
failures=0

server=pykmip-server-$$
network=pykmip-test-$$

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

pass() {
  echo "ok   $*"
}

for image in "$runtime_image" "$test_image"; do
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "FAIL image $image not found" >&2
    exit 1
  fi
done

# The directory is inside the repo, because a docker VM on macOS mounts only paths under the home directory.
mkdir -p "$test_dir/out"
run_dir=$(mktemp -d "$test_dir/out/run.XXXXXX")

cleanup() {
  local status=$?
  if [ "$status" -ne 0 ] || [ "$failures" -ne 0 ]; then
    echo "last server log lines" >&2
    docker logs --tail 40 "$server" >&2 2>&1 || true
  fi
  docker rm -f "$server" >/dev/null 2>&1 || true
  docker network rm "$network" >/dev/null 2>&1 || true
  rm -rf "$run_dir"
}
trap cleanup EXIT

bash "$test_dir/gen-certs.sh" "$run_dir/certs" "$server" localhost
mkdir "$run_dir/tls" "$run_dir/config"
cp "$run_dir/certs/tls.crt" "$run_dir/certs/tls.key" "$run_dir/certs/ca.crt" "$run_dir/tls/"
sed -e 's/@HOSTNAME@/0.0.0.0/' -e "s/@PORT@/$port/" -e 's/@LOGGING_LEVEL@/INFO/' \
  "$test_dir/server.conf.tmpl" >"$run_dir/config/server.conf"
# UID 65532 in the containers reads these throwaway files through a bind mount.
chmod -R a+rX "$run_dir"

docker network create "$network" >/dev/null

docker run -d --name "$server" --network "$network" \
  --read-only --tmpfs /tmp --tmpfs /var/lib/pykmip:uid=65532,gid=65532 \
  --cap-drop ALL --security-opt no-new-privileges \
  -v "$run_dir/config/server.conf:/etc/pykmip/server.conf:ro" \
  -v "$run_dir/tls:/etc/pykmip/tls:ro" \
  "$runtime_image" >/dev/null

client() {
  docker run --rm --network "$network" \
    --read-only --cap-drop ALL --security-opt no-new-privileges \
    -v "$run_dir/certs:/certs:ro" \
    "$test_image" --host "$server" --port "$port" --ca /certs/ca.crt "$@"
}

good_client() {
  client --cert /certs/client.crt --key /certs/client.key "$@"
}

server_running() {
  [ "$(docker inspect --format '{{ .State.Running }}' "$server" 2>/dev/null)" = "true" ]
}

server_log() {
  docker logs "$server" 2>&1
}

if docker run --rm --network "$network" --entrypoint "$venv_python" "$test_image" -c '
import socket, sys, time
deadline = time.monotonic() + 30
while True:
    try:
        socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=2).close()
        break
    except OSError:
        if time.monotonic() > deadline:
            raise
        time.sleep(0.5)' "$server" "$port"; then
  pass "server accepts connections on port $port"
else
  echo "FAIL server did not open port $port in 30 seconds" >&2
  exit 1
fi

if good_client; then
  pass "round trip with the client cert"
else
  fail "round trip with the client cert"
fi

if client --cert /certs/foreign-client.crt --key /certs/foreign-client.key --expect-refused; then
  pass "client cert from a foreign CA is refused"
else
  fail "client cert from a foreign CA is not refused"
fi

if client --cert /certs/noeku-client.crt --key /certs/noeku-client.key --expect-refused; then
  pass "client cert without the clientAuth EKU is refused"
else
  fail "client cert without the clientAuth EKU is not refused"
fi

if client --expect-refused; then
  pass "client without a cert is refused"
else
  fail "client without a cert is not refused"
fi

log_bytes=$(server_log | wc -c)
for _ in $(seq 1 40); do
  if [ "$log_bytes" -gt "$log_bytes_target" ]; then
    break
  fi
  if ! good_client --repeat 100 | tail -n 1; then
    fail "round trip batch while the log grows, at $log_bytes bytes"
    break
  fi
  log_bytes=$(server_log | wc -c)
done
log_bytes=$((log_bytes))
if [ "$log_bytes" -gt "$log_bytes_target" ]; then
  pass "server log is $log_bytes bytes, past the 1 MB rollover limit"
else
  fail "server log is $log_bytes bytes, want more than $log_bytes_target"
fi

if good_client; then
  pass "round trip after the log passed the rollover limit"
else
  fail "round trip after the log passed the rollover limit"
fi

if server_running; then
  pass "server is still running"
else
  fail "server is not running"
fi

# grep reads a file, because an early grep exit would break the docker logs pipe under pipefail.
server_log >"$run_dir/server.log"

if grep -q -- '--- Logging error ---' "$run_dir/server.log"; then
  fail "server log has a logging error"
else
  pass "server log has no logging error"
fi

# The formatter prefix keeps a "Message:" line of a logging traceback from matching.
if grep -q -- ' - kmip.server - INFO - Server successfully bound socket handler' "$run_dir/server.log"; then
  pass "server log has the bound socket line"
else
  fail "server log does not have the bound socket line"
fi

# The first rotated file shows that the upstream handler rolled over on the tmpfs.
if docker exec "$server" "$venv_python" -c '
import os, sys
sys.exit(0 if os.path.isfile("/tmp/pykmip/server.log.1") else 1)'; then
  pass "upstream log rotation made /tmp/pykmip/server.log.1"
else
  fail "/tmp/pykmip/server.log.1 does not exist"
fi

stop_start=$SECONDS
docker stop -t 10 "$server" >/dev/null
echo "info docker stop -t 10 took $((SECONDS - stop_start)) seconds, exit code $(docker inspect --format '{{ .State.ExitCode }}' "$server")"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
