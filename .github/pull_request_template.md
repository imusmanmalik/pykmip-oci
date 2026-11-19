## What changed

## Why

## How it was tested

## Checklist

- [ ] The commits are signed and follow Conventional Commits.
- [ ] A change to the Dockerfile, `entrypoint.py` or a lock file includes `bash hack/bump-version.sh`.
- [ ] A chart change bumps the chart `version` and includes the output of `helm-docs --chart-search-root charts`.
- [ ] The tests in CONTRIBUTING.md pass locally, or the PR says which ones did not run.
