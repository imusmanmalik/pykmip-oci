# Contributing

Bug fixes and small improvements to the packaging are welcome. Server bugs and server features belong upstream at https://github.com/OpenKMIP/PyKMIP, because this repo does not patch the PyKMIP source.

For anything bigger than a small fix, open an issue first, so we can agree on the shape before you write it.

## Commits

Commit messages follow Conventional Commits with the prefixes `feat:`, `fix:`, `chore:`, `refactor:`, `docs:`, `test:` and `ci:`. Keep the subject under 50 characters, in the imperative and lowercase after the prefix, with no trailing period. Add a body only when the diff does not show why the change is needed.

```text
fix: keep pvc on helm uninstall
```

Every commit must be signed, because branch protection on `main` refuses unsigned commits. Set up a GPG or SSH signing key once with `git config commit.gpgsign true` and your key, then check a commit with `git log --show-signature -1`. GitHub shows the commit as "Verified" when it knows the key.

History on `main` stays linear, and every PR gets squash-merged, so GitHub signs the commit that lands on `main`.

## Pull requests

A PR runs the `Lint`, `Test (amd64)` and `Test (arm64)` checks, and all three must pass before the merge. Run the same tests locally first, as the next section shows.

- A change to the Dockerfile, `entrypoint.py` or a lock file needs a new packaging revision. Run `bash hack/bump-version.sh` from the repo root in the same PR. Without it, the release workflow finds the version already published and ships nothing.
- A chart-only change bumps `version` in `charts/pykmip/Chart.yaml` by hand. Use a patch bump for a fix and a minor bump for a new value or a breaking values change, and say so in the PR.
- A change to `charts/pykmip/values.yaml` or `README.md.gotmpl` needs a fresh chart README from `helm-docs --chart-search-root charts`. The lint job fails on drift.
- YAML stays in block style, and every tracked text file stays ASCII. `LC_ALL=C git grep -I -n '[^ -~]'` must print nothing.

## Running the tests

The test workflow builds two images. The runtime image is the one that ships, and the test image adds the PyKMIP client.

```sh
docker buildx build --load --target runtime --tag pykmip:ci .
docker buildx build --load --target test --tag pykmip-test:ci .
```

The image and container tests need only docker. The kind tests also need kind, kubectl and helm, and the `ct` mode needs chart-testing. Each kind run makes its own cluster and kubeconfig.

```sh
test/image-test.sh pykmip:ci
test/container-test.sh pykmip:ci pykmip-test:ci
test/kind-test.sh pykmip:ci pykmip-test:ci chart
test/kind-test.sh pykmip:ci pykmip-test:ci deploy
test/kind-test.sh pykmip:ci pykmip-test:ci ct
```

The lint job runs these, with no cluster.

```sh
LC_ALL=C git grep -I -n '[^ -~]'
hack/check-versions.sh
bash test/bump-version-test.sh
hadolint Dockerfile
shellcheck hack/*.sh test/*.sh
actionlint
helm lint --strict charts/pykmip
ct lint --config ct.yaml --all
helm template pykmip charts/pykmip --set tls.existingSecret=pykmip-tls | kubeconform -strict -summary
kubeconform -strict -summary -ignore-filename-pattern 'kustomization\.yaml$' deploy
helm-docs --chart-search-root charts
```

The ASCII check passes when it prints nothing. The workflow also runs kubeconform on the cert-manager and NetworkPolicy variants of the chart.

## Lock files

`requirements.txt` and `build-requirements.txt` are hash-locked by uv from the `.in` files. After a change to an `.in` file, regenerate the lock from the repo root with the command in its header.

```sh
uv pip compile --universal --generate-hashes --python-version=3.13 requirements.in --output-file=requirements.txt
uv pip compile --universal --generate-hashes --python-version=3.13 build-requirements.in --output-file=build-requirements.txt
```

Leave the header lines exactly as uv writes them. Renovate reads the command from the header to refresh the lock, and a changed header breaks that refresh. Then run `bash hack/bump-version.sh`, because a new lock is a new image.

Renovate refreshes the locks weekly, and `UV_EXCLUDE_NEWER` in the Renovate workflow keeps every uv run 3 days behind new releases. A security PR skips the Renovate hold, but its uv run gets the same variable. So a Python security fix younger than 3 days fails to lock. To take it sooner, run the commands above by hand in a PR, together with `bash hack/bump-version.sh`.

## Upstream PyKMIP updates

Renovate opens a PR for a new upstream tag. Its bump script sets `PYKMIP_SHA256`, revision 1 and a new chart minor version. Those PRs never automerge. Read the upstream changes, check that the tests pass on both architectures, and merge by hand.

## Versions and Renovate

| Change | Image tag | Chart version | Who bumps |
|---|---|---|---|
| Base image digest, apt pin or Python lock | revision + 1, `0.11.0-1` -> `0.11.0-2` | patch, `0.1.0` -> `0.1.1` | Renovate "image dependencies" PR, which runs `bash hack/bump-version.sh`. Renovate merges it on its next run once every check is green |
| GitHub Actions, BuildKit, Dockerfile frontend or cert-manager pin | unchanged | unchanged | Renovate "ci dependencies" PR, automerge with no bump. A major version of an action is merged by hand |
| Renovate image | unchanged | unchanged | Renovate "renovate image" PR on the 1st of the month for a version at least 14 days old, merged by hand |
| kind node image digest or patch | unchanged | unchanged | Renovate "kind node image" PR, merged by hand together with `KIND_VERSION` in `.github/workflows/test.yml` |
| Upstream PyKMIP release | new upstream, revision 1, `0.11.0-2` -> `0.12.0-1` | minor, `0.2.0` -> `0.3.0` | Renovate PR with the bump script, merged by hand after review |
| Chart-only change | unchanged | patch or minor by hand | Human PR that edits `version` in `Chart.yaml` |
| Hand change to the Dockerfile or `entrypoint.py` | revision + 1 | patch | Human PR that runs `bash hack/bump-version.sh` |

A made-up timeline shows how the numbers move.

- Day 1. The first release is image `0.11.0-1` with chart `0.1.0`.
- Day 9. Renovate bumps the distroless digest, the PR automerges, and `0.11.0-2` ships with chart `0.1.1`.
- Day 10. A new chart value lands by hand as chart `0.2.0`, still on image `0.11.0-2`.
- Day 30. PyKMIP tags `v0.12.0`. Renovate opens a PR with image `0.12.0-1` and chart `0.3.0`, and the owner merges it after a look.

Renovate holds an update for 3 days after its release. The hold needs a release date. PyPI, GitHub and Docker Hub give one. The distroless base on gcr.io and the apt packages have none, so Renovate opens those PRs at once with a warning on the Dependency Dashboard, and the tests are their only gate. A security update skips that hold, because the Renovate default for `vulnerabilityAlerts` sets `minimumReleaseAge` to null, and the OSV alerts use that config. The lock files section covers the hold of the weekly lock refresh.

The image dependency branch and the weekly lock refresh both automerge, and both bump the revision from the same base. If both merged as they are, the second would carry the same bump as the first, and the release workflow would find its versions published and ship nothing. Branch protection requires a branch to be up to date before it merges, so GitHub holds the second PR after the first merge. Renovate then rebases it, and the rebase runs the bump again on the new `main`. So the two branches ship two releases, for example `0.11.0-3` and then `0.11.0-4`. If the bump script fails, Renovate sets its `renovate/artifacts` status to failed and leaves the PR open.

Never use the "Update branch" button on a Renovate PR. It merges `main` into the branch without the bump script, so the PR would carry a stale or missing revision bump. Tick the rebase checkbox in the PR description instead, and Renovate rebuilds the branch and runs the bump again.

## Release and recovery

The release workflow publishes the image tag from `appVersion` and the chart version from `charts/pykmip/Chart.yaml`, each only when the registry does not have it yet. A merge to `main` starts it only when `Chart.yaml`, the Dockerfile, a lock file or `entrypoint.py` changed. A run on versions that are published and complete does nothing. A published tag never moves and is never signed later. The cosign identity is `.github/workflows/release.yml` at `refs/heads/main`, so a release from any other ref fails.

If a release run fails after a push, use "Re-run failed jobs" on that run. For the image job that works for one day, because the `digest-*` artifacts are kept for one day. After that, the versions job of the next run stops with an error on an image with no signature or no provenance, or on a chart with no signature. The fix is a new packaging revision with `bash hack/bump-version.sh` in a PR, so a fresh build releases. If that error follows a network or registry failure, re-run instead of bumping.

Two failures leave no error for a later run to find, so only a re-run repairs them. One is a failure between the provenance and the SBOM attestations. The other is a failure in the publish job after both artifacts are complete, which leaves the git tags and the GitHub Release missing. A failed Docker Hub job also holds back the tags and the GitHub Release. Its re-run needs no artifact, so it works at any time. Re-run a failed release before you merge anything else that starts a release, because a newer run sees the complete image and skips its tag and its GitHub Release.

## Maintainer setup

These settings live in GitHub, not in the repo.

- Add the Actions secret `RENOVATE_TOKEN`. It must be a fine-grained personal access token with repository access limited to this one repo, because a merge made with `GITHUB_TOKEN` does not start the release workflow. A token limited to one repo cannot touch the other repos of the account. The [Renovate GitHub platform docs](https://docs.renovatebot.com/modules/platform/github/) list the permissions of a fine-grained token. They are read and write on Commit statuses, Contents, Issues, Pull requests and Workflows, plus read on Dependabot alerts. The Members permission in that list applies only to an organization.
- Add the Actions secret `DOCKERHUB_TOKEN`. It is a Docker Hub personal access token of the account `immalik` with the Read & Write scope, and the release workflow pushes and signs the Docker Hub copy with it. Create the public repository `immalik/pykmip` on Docker Hub before the first release, because a push would create it with the default privacy of the account.
- The Artifact Hub repository `pykmip-oci` lists the chart from `oci://ghcr.io/imusmanmalik/charts/pykmip`. Its repository ID is in `artifacthub-repo.yml`. The chart job pushes that file as the `artifacthub.io` tag, so Artifact Hub labels the chart as from a verified publisher.
- Turn on "Allow auto-merge" in the repo settings, because Renovate uses GitHub auto-merge.
- Protect `main` with the required status checks `Lint`, `Test (amd64)` and `Test (arm64)`, and turn on "Require branches to be up to date before merging". Then GitHub holds the second of two automerge PRs until Renovate rebases it with a fresh bump. Require signed commits and linear history, and block force pushes. Renovate commits with the PAT, and those commits are unsigned. They reach `main` only through a squash merge, which GitHub signs.
- Turn on "Do not allow bypassing the above settings" in the same branch protection rule. Without it, the owner token can merge past the required checks.
- GHCR links the packages `pykmip` and `charts/pykmip` to this public repo, so they are public from the first release. The dry-run packages stay private.
- Turn on private vulnerability reporting under the repo's code security settings, so [SECURITY.md](SECURITY.md) works.
