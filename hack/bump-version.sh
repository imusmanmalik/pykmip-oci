#!/usr/bin/env bash
set -euo pipefail

# Run from the repo root. A new PYKMIP_VERSION in the Dockerfile starts revision 1 and bumps the
# chart minor version. Any other run bumps the packaging revision and the chart patch version.
# Every run hashes the tarball of PYKMIP_COMMIT. A commit that differs from HEAD gets the new hash.
# A commit that matches HEAD must keep its hash, so a changed tarball fails the run instead of being trusted.
# The image tag in deploy/deployment.yaml follows appVersion.
# BUMP_TARBALL_CMD replaces the download command. It gets the URL as its last argument and
# writes the tarball to stdout.

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi

dockerfile=Dockerfile
chart_file=charts/pykmip/Chart.yaml
deploy_file=deploy/deployment.yaml

for input_file in "$dockerfile" "$chart_file" "$deploy_file"; do
  if [ ! -f "$input_file" ]; then
    echo "FAIL $input_file not found, run from the repo root" >&2
    exit 1
  fi
done

# only_line <file> <sed script> <name>. The edits below replace by line, so each field must be on one line only.
only_line() {
  local matches
  matches=$(sed -n "$2" "$1")
  if [ -z "$matches" ] || [ "$(grep -c '' <<<"$matches")" -ne 1 ]; then
    echo "FAIL $1 must have one $3 line" >&2
    exit 1
  fi
  echo "$matches"
}

pykmip_version=$(only_line "$dockerfile" 's/^ARG PYKMIP_VERSION=//p' "ARG PYKMIP_VERSION")
pykmip_commit=$(only_line "$dockerfile" 's/^ARG PYKMIP_COMMIT=//p' "ARG PYKMIP_COMMIT")
pykmip_sha256=$(only_line "$dockerfile" 's/^ARG PYKMIP_SHA256=//p' "ARG PYKMIP_SHA256")
app_version=$(only_line "$chart_file" 's/^appVersion: "\(.*\)"$/\1/p' "quoted appVersion")
chart_version=$(only_line "$chart_file" 's/^version: //p' "version")
only_line "$deploy_file" 's|^ *image: ghcr\.io/imusmanmalik/pykmip:||p' "pykmip image" >/dev/null

if ! [[ "$pykmip_version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "FAIL PYKMIP_VERSION '$pykmip_version' is not a dotted number" >&2
  exit 1
fi
if ! [[ "$pykmip_commit" =~ ^[0-9a-f]{40}$ ]]; then
  echo "FAIL PYKMIP_COMMIT '$pykmip_commit' is not a full commit hash" >&2
  exit 1
fi
if ! [[ "$app_version" =~ ^(.+)-([1-9][0-9]*)$ ]]; then
  echo "FAIL appVersion '$app_version' does not have the form <upstream version>-<revision>" >&2
  exit 1
fi
app_upstream=${BASH_REMATCH[1]}
revision=${BASH_REMATCH[2]}
if ! [[ "$chart_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
  echo "FAIL chart version '$chart_version' does not have the form <major>.<minor>.<patch>" >&2
  exit 1
fi
chart_major=${BASH_REMATCH[1]}
chart_minor=${BASH_REMATCH[2]}
chart_patch=${BASH_REMATCH[3]}

# rewrite <file> <sed script>. sed -i differs between GNU and BSD sed, so the file is written back by the shell.
rewrite() {
  local new_content
  new_content=$(sed "$2" "$1")
  printf '%s\n' "$new_content" >"$1"
}

if [ "$pykmip_version" = "$app_upstream" ]; then
  new_app_version=$pykmip_version-$((revision + 1))
  new_chart_version=$chart_major.$chart_minor.$((chart_patch + 1))
else
  new_app_version=$pykmip_version-1
  new_chart_version=$chart_major.$((chart_minor + 1)).0
fi

tarball_url=https://github.com/OpenKMIP/PyKMIP/archive/$pykmip_commit.tar.gz
read -r -a tarball_cmd <<<"${BUMP_TARBALL_CMD:-curl -fsSL --retry 3 --retry-all-errors}"
# pipefail stops the script here on a failed download, before any file changes.
tarball_sha256=$("${tarball_cmd[@]}" "$tarball_url" | sha256sum)
tarball_sha256=${tarball_sha256%% *}
head_commit=$(git show "HEAD:$dockerfile" | sed -n 's/^ARG PYKMIP_COMMIT=//p')
if [ "$pykmip_commit" = "$head_commit" ] && [ "$tarball_sha256" != "$pykmip_sha256" ]; then
  echo "FAIL the tarball of PYKMIP_COMMIT $pykmip_commit hashes to $tarball_sha256, not to PYKMIP_SHA256 $pykmip_sha256" >&2
  echo "     The commit is the same as in HEAD, so its tarball must not change. Check the tarball by hand." >&2
  echo "     If PYKMIP_COMMIT changed in an earlier commit of this branch, set PYKMIP_SHA256 by hand after that check." >&2
  exit 1
fi
rewrite "$dockerfile" "s/^ARG PYKMIP_SHA256=.*/ARG PYKMIP_SHA256=$tarball_sha256/"
echo "ok   PYKMIP_SHA256 $tarball_sha256 from $tarball_url"

rewrite "$chart_file" "s/^appVersion: .*/appVersion: \"$new_app_version\"/; s/^version: .*/version: $new_chart_version/"
rewrite "$deploy_file" "s|^\( *image: ghcr\.io/imusmanmalik/pykmip:\).*|\1$new_app_version|"
echo "ok   appVersion $app_version -> $new_app_version, chart version $chart_version -> $new_chart_version"
