#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -gt 1 ]; then
  echo "usage: $0 [repo-dir]" >&2
  exit 2
fi

repo_dir=${1:-$(cd "$(dirname "$0")/.." && pwd)}

pykmip_version=$(sed -n 's/^ARG PYKMIP_VERSION=//p' "$repo_dir/Dockerfile")
app_version=$(awk '$1 == "appVersion:" { gsub(/"/, "", $2); print $2 }' "$repo_dir/charts/pykmip/Chart.yaml")

if [ -z "$pykmip_version" ]; then
  echo "FAIL the Dockerfile has no ARG PYKMIP_VERSION" >&2
  exit 1
fi
if [ -z "$app_version" ]; then
  echo "FAIL Chart.yaml has no appVersion" >&2
  exit 1
fi

# The image tag is <upstream version>-<revision>, and appVersion is that tag.
revision=${app_version#"$pykmip_version-"}
if [ "$revision" = "$app_version" ]; then
  echo "FAIL appVersion $app_version does not start with $pykmip_version-, the PYKMIP_VERSION of the Dockerfile" >&2
  exit 1
fi
if ! [[ "$revision" =~ ^[1-9][0-9]*$ ]]; then
  echo "FAIL the revision '$revision' of appVersion $app_version is not a positive integer" >&2
  exit 1
fi

echo "ok   appVersion $app_version has PyKMIP $pykmip_version and revision $revision"
