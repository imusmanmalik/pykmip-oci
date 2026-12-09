# Contributing

Bug fixes and small improvements to the packaging are welcome. Server bugs and server features belong upstream at https://github.com/OpenKMIP/PyKMIP, because this repo does not patch the PyKMIP source.

For anything bigger than a small fix, open an issue first, so we can agree on the shape before you write it.

## Commits

Commit messages follow Conventional Commits with the prefixes `feat:`, `fix:`, `chore:`, `refactor:`, `docs:`, `test:` and `ci:`. Keep the subject under 50 characters, in the imperative and lowercase after the prefix, with no trailing period. Add a body only when the diff does not show why the change is needed.

```text
fix: keep pvc on helm uninstall
```

Every commit must be signed, because branch protection on `main` refuses unsigned commits. Set up a GPG or SSH signing key once with `git config commit.gpgsign true` and your key, then check a commit with `git log --show-signature -1`. GitHub shows the commit as "Verified" when it knows the key.

History on `main` stays linear, so a PR gets squashed or rebased, never merged with a merge commit.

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
