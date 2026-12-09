#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
chart_file=charts/pykmip/Chart.yaml
deploy_file=deploy/deployment.yaml
fake_version=0.12.0
fake_commit=0123456789abcdef0123456789abcdef01234567
failures=0

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT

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

dockerfile_arg() {
  sed -n "s/^ARG $2=//p" "$1/Dockerfile"
}

# url_sha256 <commit>. The stub prints its last argument, the URL, so the hash proves which URL the script asked for.
url_sha256() {
  local sha256
  sha256=$(printf '%s' "https://github.com/OpenKMIP/PyKMIP/archive/$1.tar.gz" | sha256sum)
  echo "${sha256%% *}"
}

# Each case starts from the tracked versions, 0.11.0-1 and 0.1.0 with PyKMIP 0.11.0, and the deploy tag 0.11.0-1.
# The copy is a git repo with that state in HEAD, and PYKMIP_SHA256 is the stub hash of the tracked commit.
new_copy() {
  local copy_dir=$work_dir/$1
  mkdir -p "$copy_dir/charts/pykmip" "$copy_dir/deploy" "$copy_dir/hack"
  cp "$repo_dir/Dockerfile" "$copy_dir/Dockerfile"
  cp "$repo_dir/$chart_file" "$copy_dir/$chart_file"
  cp "$repo_dir/$deploy_file" "$copy_dir/$deploy_file"
  cp "$repo_dir"/hack/*.sh "$copy_dir/hack/"
  sed -e 's/^ARG PYKMIP_VERSION=.*/ARG PYKMIP_VERSION=0.11.0/' "$copy_dir/Dockerfile" >"$copy_dir/Dockerfile.new"
  mv "$copy_dir/Dockerfile.new" "$copy_dir/Dockerfile"
  sed -e 's/^version: .*/version: 0.1.0/' -e 's/^appVersion: .*/appVersion: "0.11.0-1"/' \
    "$copy_dir/$chart_file" >"$copy_dir/$chart_file.new"
  mv "$copy_dir/$chart_file.new" "$copy_dir/$chart_file"
  sed -e 's|^\( *image: ghcr\.io/imusmanmalik/pykmip:\).*|\10.11.0-1|' \
    "$copy_dir/$deploy_file" >"$copy_dir/$deploy_file.new"
  mv "$copy_dir/$deploy_file.new" "$copy_dir/$deploy_file"
  local tracked_sha256
  tracked_sha256=$(url_sha256 "$(dockerfile_arg "$copy_dir" PYKMIP_COMMIT)")
  sed -e "s/^ARG PYKMIP_SHA256=.*/ARG PYKMIP_SHA256=$tracked_sha256/" "$copy_dir/Dockerfile" >"$copy_dir/Dockerfile.new"
  mv "$copy_dir/Dockerfile.new" "$copy_dir/Dockerfile"
  git -C "$copy_dir" init -q
  git -C "$copy_dir" add -A
  git -C "$copy_dir" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q -m base
  echo "$copy_dir"
}

run_bump() {
  (cd "$1" && bash hack/bump-version.sh)
}

chart_field() {
  sed -n "s/^$2: //p" "$1/$chart_file"
}

deploy_tag() {
  sed -n 's|^ *image: ghcr\.io/imusmanmalik/pykmip:||p' "$1/$deploy_file"
}

revision_dir=$(new_copy revision)
tracked_commit=$(dockerfile_arg "$revision_dir" PYKMIP_COMMIT)
if BUMP_TARBALL_CMD="printf %s" run_bump "$revision_dir"; then
  pass "revision bump runs"
else
  fail "revision bump exits with an error"
fi
expect_equal "revision bump appVersion" '"0.11.0-2"' "$(chart_field "$revision_dir" appVersion)"
expect_equal "revision bump chart version" "0.1.1" "$(chart_field "$revision_dir" version)"
expect_equal "revision bump deploy image tag" "0.11.0-2" "$(deploy_tag "$revision_dir")"
expect_equal "revision bump PYKMIP_SHA256" "$(url_sha256 "$tracked_commit")" "$(dockerfile_arg "$revision_dir" PYKMIP_SHA256)"

if bash "$revision_dir/hack/check-versions.sh" "$revision_dir"; then
  pass "check-versions passes after the revision bump"
else
  fail "check-versions fails after the revision bump"
fi

if BUMP_TARBALL_CMD="printf %s" run_bump "$revision_dir"; then
  pass "second revision bump runs"
else
  fail "second revision bump exits with an error"
fi
expect_equal "second revision bump appVersion" '"0.11.0-3"' "$(chart_field "$revision_dir" appVersion)"
expect_equal "second revision bump chart version" "0.1.2" "$(chart_field "$revision_dir" version)"
expect_equal "second revision bump deploy image tag" "0.11.0-3" "$(deploy_tag "$revision_dir")"

# A new commit with the same version is a revision bump, and the hash must follow the new commit.
commit_dir=$(new_copy commit-only)
sed -e "s/^ARG PYKMIP_COMMIT=.*/ARG PYKMIP_COMMIT=$fake_commit/" \
  "$commit_dir/Dockerfile" >"$commit_dir/Dockerfile.new"
mv "$commit_dir/Dockerfile.new" "$commit_dir/Dockerfile"
if BUMP_TARBALL_CMD="printf %s" run_bump "$commit_dir"; then
  pass "commit-only bump runs"
else
  fail "commit-only bump exits with an error"
fi
expect_equal "commit-only bump appVersion" '"0.11.0-2"' "$(chart_field "$commit_dir" appVersion)"
expect_equal "commit-only bump chart version" "0.1.1" "$(chart_field "$commit_dir" version)"
expect_equal "commit-only bump PYKMIP_SHA256" "$(url_sha256 "$fake_commit")" "$(dockerfile_arg "$commit_dir" PYKMIP_SHA256)"
expect_equal "commit-only bump keeps PYKMIP_COMMIT" "$fake_commit" "$(dockerfile_arg "$commit_dir" PYKMIP_COMMIT)"

upstream_dir=$(new_copy upstream)
sed -e "s/^ARG PYKMIP_VERSION=.*/ARG PYKMIP_VERSION=$fake_version/" \
  -e "s/^ARG PYKMIP_COMMIT=.*/ARG PYKMIP_COMMIT=$fake_commit/" \
  "$upstream_dir/Dockerfile" >"$upstream_dir/Dockerfile.new"
mv "$upstream_dir/Dockerfile.new" "$upstream_dir/Dockerfile"
if BUMP_TARBALL_CMD="printf %s" run_bump "$upstream_dir"; then
  pass "upstream bump runs"
else
  fail "upstream bump exits with an error"
fi
expect_equal "upstream bump appVersion" "\"$fake_version-1\"" "$(chart_field "$upstream_dir" appVersion)"
expect_equal "upstream bump chart version" "0.2.0" "$(chart_field "$upstream_dir" version)"
expect_equal "upstream bump deploy image tag" "$fake_version-1" "$(deploy_tag "$upstream_dir")"
expect_equal "upstream bump PYKMIP_SHA256" "$(url_sha256 "$fake_commit")" "$(dockerfile_arg "$upstream_dir" PYKMIP_SHA256)"
expect_equal "upstream bump keeps PYKMIP_COMMIT" "$fake_commit" "$(dockerfile_arg "$upstream_dir" PYKMIP_COMMIT)"

if bash "$upstream_dir/hack/check-versions.sh" "$upstream_dir"; then
  pass "check-versions passes after the upstream bump"
else
  fail "check-versions fails after the upstream bump"
fi

# A failed download must stop the script before it writes any file.
failed_dir=$(new_copy failed-download)
sha256_before=$(dockerfile_arg "$failed_dir" PYKMIP_SHA256)
if BUMP_TARBALL_CMD=false run_bump "$failed_dir" 2>/dev/null; then
  fail "bump with a failed download exits 0"
else
  pass "bump with a failed download exits with an error"
fi
expect_equal "failed download keeps appVersion" '"0.11.0-1"' "$(chart_field "$failed_dir" appVersion)"
expect_equal "failed download keeps chart version" "0.1.0" "$(chart_field "$failed_dir" version)"
expect_equal "failed download keeps deploy image tag" "0.11.0-1" "$(deploy_tag "$failed_dir")"
expect_equal "failed download keeps PYKMIP_SHA256" "$sha256_before" "$(dockerfile_arg "$failed_dir" PYKMIP_SHA256)"

# The same commit as HEAD with a different tarball must stop the script before it writes any file.
changed_dir=$(new_copy changed-tarball)
sha256_before=$(dockerfile_arg "$changed_dir" PYKMIP_SHA256)
if BUMP_TARBALL_CMD="printf changed-%s" run_bump "$changed_dir" 2>/dev/null; then
  fail "bump with a changed tarball for the same commit exits 0"
else
  pass "bump with a changed tarball for the same commit exits with an error"
fi
expect_equal "changed tarball keeps appVersion" '"0.11.0-1"' "$(chart_field "$changed_dir" appVersion)"
expect_equal "changed tarball keeps PYKMIP_SHA256" "$sha256_before" "$(dockerfile_arg "$changed_dir" PYKMIP_SHA256)"

if [ "$failures" -ne 0 ]; then
  echo "FAIL $failures check(s) failed" >&2
  exit 1
fi
echo "ok   all bump-version checks passed"
