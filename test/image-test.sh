#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <image>" >&2
  exit 2
fi

image=$1
repo_dir=$(cd "$(dirname "$0")/.." && pwd)
pykmip_version=$(sed -n 's/^ARG PYKMIP_VERSION=//p' "$repo_dir/Dockerfile")
venv_python=/opt/pykmip/bin/python
failures=0

fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

pass() {
  echo "ok   $*"
}

expect_equal() {
  local name=$1 want=$2 got=$3
  if [ "$got" = "$want" ]; then
    pass "$name"
  else
    fail "$name, want '$want', got '$got'"
  fi
}

inspect() {
  docker image inspect --format "$1" "$image"
}

label() {
  inspect "{{ index .Config.Labels \"$1\" }}"
}

# A missing image would make the "binary is absent" checks below pass for the wrong reason.
if ! docker image inspect "$image" >/dev/null 2>&1; then
  echo "FAIL image $image not found" >&2
  exit 1
fi

expect_equal "user" "65532:65532" "$(inspect '{{ .Config.User }}')"
expect_equal "entrypoint" '["/opt/pykmip/bin/python","-I","/opt/pykmip/entrypoint.py"]' "$(inspect '{{ json .Config.Entrypoint }}')"
expect_equal "cmd" '["-f","/etc/pykmip/server.conf","-l","/tmp/pykmip/server.log"]' "$(inspect '{{ json .Config.Cmd }}')"

for absent_binary in /bin/sh /bin/bash /usr/bin/apt; do
  if docker run --rm --entrypoint "$absent_binary" "$image" >/dev/null 2>&1; then
    fail "$absent_binary runs in the image"
  else
    pass "$absent_binary is absent"
  fi
done

kmip_version=$(docker run --rm --entrypoint "$venv_python" "$image" -c 'import kmip; print(kmip.__version__)') || kmip_version="import failed"
expect_equal "kmip version" "$pykmip_version" "$kmip_version"

# The build tools must not ship, because they are not needed at run time.
for absent_module in setuptools wheel pip; do
  module_state=$(docker run --rm --entrypoint "$venv_python" "$image" -c '
import importlib.util, sys
print("absent" if importlib.util.find_spec(sys.argv[1]) is None else "present")' "$absent_module") || module_state="run failed"
  expect_equal "python module $absent_module is absent" "absent" "$module_state"
done

# Upstream ships a demo TLS key in kmip/demos. The CA bundle of certifi has public certs only.
key_files=$(docker run --rm --entrypoint "$venv_python" "$image" -c '
import pathlib
for path in sorted(pathlib.Path("/opt/pykmip").rglob("*")):
    if path.suffix in (".key", ".pem") and path.parts[-2:] != ("certifi", "cacert.pem"):
        print(path)') || key_files="run failed"
expect_equal "no key or pem file under /opt/pykmip" "" "$key_files"

for required_label in \
  org.opencontainers.image.source \
  org.opencontainers.image.revision \
  org.opencontainers.image.version \
  org.opencontainers.image.base.name \
  org.opencontainers.image.base.digest \
  io.github.imusmanmalik.pykmip.upstream.commit; do
  if [ -n "$(label "$required_label")" ]; then
    pass "label $required_label"
  else
    fail "label $required_label is missing or empty"
  fi
done

expect_equal "label org.opencontainers.image.licenses" "Apache-2.0" "$(label org.opencontainers.image.licenses)"

# A release build sets <upstream>-<revision>, and a local build gets <upstream>-dev from the Dockerfile default.
image_version=$(label org.opencontainers.image.version)
if [[ "$image_version" == "$pykmip_version-"* ]]; then
  pass "label org.opencontainers.image.version $image_version starts with $pykmip_version-"
else
  fail "label org.opencontainers.image.version '$image_version' does not start with $pykmip_version-"
fi

# pyvenv.cfg holds the version of the build stage interpreter that created the venv.
build_minor=$(docker run --rm --entrypoint "$venv_python" "$image" -c '
import re, sys
cfg = open(sys.prefix + "/pyvenv.cfg").read()
print(re.search(r"^version = (\d+\.\d+)", cfg, re.M).group(1))') || build_minor="read failed"
runtime_minor=$(docker run --rm --entrypoint "$venv_python" "$image" -c '
import sys
print("%d.%d" % sys.version_info[:2])') || runtime_minor="run failed"
expect_equal "python minor version matches the build stage" "$build_minor" "$runtime_minor"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed" >&2
  exit 1
fi
echo "all checks passed"
