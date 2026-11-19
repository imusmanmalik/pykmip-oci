# pykmip-oci

[![Lint](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/lint.yml/badge.svg)](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/lint.yml)
[![Release](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/release.yml/badge.svg)](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/release.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/imusmanmalik/pykmip-oci/badge)](https://scorecard.dev/viewer/?uri=github.com/imusmanmalik/pykmip-oci)
[![License](https://img.shields.io/github/license/imusmanmalik/pykmip-oci)](LICENSE)

The upstream [PyKMIP](https://github.com/OpenKMIP/PyKMIP) KMIP server, packaged for test and lab use only. It is not a production key manager. Use it to give something like ceph-csi KMIP encryption a key server in a lab cluster or a CI job, and throw it away afterwards.

From PyKMIP `0.11.0`, with no source patches, the repo builds a multi-arch distroless image `ghcr.io/imusmanmalik/pykmip`, a Helm chart `oci://ghcr.io/imusmanmalik/charts/pykmip` and plain Kubernetes manifests in `deploy/`. The image runs as UID 65532 on a read-only root filesystem, and the server asks for a client certificate on every connection. Each release is signed with cosign keyless and has SLSA provenance and SBOM attestations. The GitHub Release has the SPDX and CycloneDX SBOM files.

This project is not affiliated with, endorsed by or sponsored by OpenKMIP or the PyKMIP authors. It is Apache-2.0 licensed, and [NOTICE](NOTICE) names the upstream copyright.

## What it is not

- There is no HA. The chart runs one replica with the `Recreate` strategy, because the server keeps every key in one SQLite file on a ReadWriteOnce volume.
- There is no HSM. Key material sits in that SQLite file.
- The server binds IPv4 only, so IPv6-only clusters are not supported. The Service is `SingleStack` IPv4. The upstream issue is [OpenKMIP/PyKMIP#711](https://github.com/OpenKMIP/PyKMIP/issues/711).
- The pod is slow to stop. The server exits only after its serve loop times out, which takes up to about 10 seconds after SIGTERM, so the grace period is 15 seconds.
- The server reads its TLS files once at start. A cert-manager renewal needs a pod restart, for example `kubectl -n pykmip rollout restart deployment/pykmip`.
- `helm uninstall` keeps the PersistentVolumeClaim, because it holds the keys. Delete it by hand with `kubectl -n pykmip delete pvc pykmip`, or install with `persistence.keepOnUninstall=false`.

## TLS material

Every path needs a CA, a server certificate and a client certificate. The client certificate must be signed by the same CA and have the `clientAuth` extended key usage. The server certificate needs a SAN for every name clients dial. For a throwaway set that is valid for 30 days, use the script the tests use.

```sh
bash test/gen-certs.sh test/certs localhost pykmip pykmip.pykmip.svc
```

It writes `ca.crt`, `tls.crt`, `tls.key`, `client.crt` and `client.key` to `test/certs`, which git ignores. It also writes `ca.key` and a few certs for the refusal tests. Keep `ca.key` out of the server.

## Quick start with docker

The server reads `/etc/pykmip/server.conf` and the three files in `/etc/pykmip/tls`. UID 65532 must be able to read them through the bind mount.

```sh
mkdir -p test/certs/tls
cp test/certs/tls.crt test/certs/tls.key test/certs/ca.crt test/certs/tls/
cat >test/certs/server.conf <<'EOF'
[server]
hostname=0.0.0.0
port=5696
certificate_path=/etc/pykmip/tls/tls.crt
key_path=/etc/pykmip/tls/tls.key
ca_path=/etc/pykmip/tls/ca.crt
auth_suite=TLS1.2
enable_tls_client_auth=True
policy_path=/etc/pykmip/policies
database_path=/var/lib/pykmip/pykmip.db
logging_level=INFO
EOF
chmod -R a+rX test/certs

docker run -d --name pykmip -p 5696:5696 \
  --read-only --tmpfs /tmp --tmpfs /var/lib/pykmip:uid=65532,gid=65532 \
  --cap-drop ALL --security-opt no-new-privileges \
  -v "$PWD/test/certs/server.conf:/etc/pykmip/server.conf:ro" \
  -v "$PWD/test/certs/tls:/etc/pykmip/tls:ro" \
  ghcr.io/imusmanmalik/pykmip:0.11.0-1
```

The tmpfs on `/var/lib/pykmip` loses the keys when the container stops. Swap it for `-v pykmip-data:/var/lib/pykmip` to keep them in a named volume.

## Quick start with helm

Create the TLS Secret with the keys `tls.crt`, `tls.key` and `ca.crt`, then install the chart.

```sh
kubectl create namespace pykmip
kubectl -n pykmip create secret generic pykmip-tls \
  --from-file tls.crt=test/certs/tls.crt \
  --from-file tls.key=test/certs/tls.key \
  --from-file ca.crt=test/certs/ca.crt
helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip --version 0.1.0 \
  --namespace pykmip \
  --set tls.existingSecret=pykmip-tls
```

With cert-manager, the chart makes the server certificate itself. The issuer must write `ca.crt` into the Secret, as the CA issuer does, and your client certificates must come from the same CA.

```sh
helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip --version 0.1.0 \
  --namespace pykmip \
  --set tls.certManager.enabled=true \
  --set tls.certManager.issuerRef.name=my-ca-issuer
```

The issuer kind defaults to `Issuer`. Set `tls.certManager.issuerRef.kind=ClusterIssuer` for a cluster-wide one. The chart [README](charts/pykmip/README.md) lists every value.

## Quick start with kustomize

`deploy/` holds the same resources as plain YAML for the namespace `pykmip`. It expects a Secret named `pykmip-tls` with the same three keys, so create the namespace and the Secret as in the helm section, then apply it from a checkout.

```sh
kubectl apply -k deploy
```

The NetworkPolicy is off. Uncomment `networkpolicy.yaml` in `deploy/kustomization.yaml` to allow ingress on the KMIP port only.

## Connect a client

Clients speak KMIP over mutual TLS on port 5696. In the cluster, the address is `pykmip.pykmip.svc`. For a quick look from your machine, `kubectl -n pykmip port-forward svc/pykmip 5696` works with the `localhost` SAN from above. A short client with PyKMIP (`pip install pykmip==0.11.0`), run from the repo root against the docker or port-forward setup, looks like this.

```python
import os

from kmip.core import enums
from kmip.pie.client import ProxyKmipClient

client = ProxyKmipClient(
    hostname="localhost",
    port=5696,
    cert="test/certs/client.crt",
    key="test/certs/client.key",
    ca="test/certs/ca.crt",
    # Skip the default client config file lookup.
    config_file=os.devnull,
    kmip_version=enums.KMIPVersion.KMIP_1_2,
)
with client:
    uid = client.create(enums.CryptographicAlgorithm.AES, 256)
    print("created", uid, "with", len(client.get(uid).value), "key bytes")
```

The server refuses a client with no certificate, one from another CA, and one without the `clientAuth` extended key usage. To drop the last check, set `server.enableTlsClientAuth=false` in the chart. The CA check stays either way.

## Logs and probes

`kubectl logs` shows every operation the server logs, because `entrypoint.py` adds a stdout handler to the upstream `kmip.server` logger before it starts the server. Upstream also writes a rotated file to `/tmp/pykmip/server.log`, at 1 MB per file with 5 old files. So `/tmp` must be writable. The chart and `deploy/` mount an emptyDir there, and the docker example uses a tmpfs.

The readiness and liveness probes look for a socket listening on port 5696 in `/proc/net/tcp`. A TCP probe would open a connection with no certificate, and the server would log a failed handshake with a traceback every time. The listen check keeps the log clean, but it won't notice an accept loop that hangs.

## Verify a release

The GitHub Release notes list the image digest and the chart digest. Both are signed by the release workflow on `main`.

```sh
cosign verify ghcr.io/imusmanmalik/pykmip@<digest> \
  --certificate-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com

cosign verify ghcr.io/imusmanmalik/charts/pykmip@<digest> \
  --certificate-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

The image also has SLSA build provenance from the same workflow.

```sh
gh attestation verify oci://ghcr.io/imusmanmalik/pykmip@<digest> \
  --repo imusmanmalik/pykmip-oci \
  --cert-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --cert-oidc-issuer https://token.actions.githubusercontent.com \
  --predicate-type https://slsa.dev/provenance/v1
```

To pin the chart to the image you checked, install with `--set image.digest=<digest>`.

## Versioning

The image tag is `<upstream version>-<packaging revision>`, starting at `0.11.0-1`. There is no `latest` tag and no `v` prefix. The chart has its own SemVer, starting at `0.1.0`, because Helm reads `0.11.0-1` as a prerelease and skips it without `--version`. The chart `appVersion` is the image tag, and `charts/pykmip/Chart.yaml` holds both numbers.

| Change | Image tag | Chart version | Who bumps |
|---|---|---|---|
| Base image digest, apt pin or Python lock | revision + 1, `0.11.0-1` -> `0.11.0-2` | patch, `0.1.0` -> `0.1.1` | Renovate "image dependencies" PR, which runs `bash hack/bump-version.sh` and automerges |
| GitHub Actions, BuildKit, kind node or cert-manager pin | unchanged | unchanged | Renovate "ci dependencies" PR, automerge with no bump |
| Upstream PyKMIP release | new upstream, revision 1, `0.11.0-2` -> `0.12.0-1` | minor, `0.2.0` -> `0.3.0` | Renovate PR with the bump script, merged by hand after review |
| Chart-only change | unchanged | patch or minor by hand | Human PR that edits `version` in `Chart.yaml` |
| Hand change to the Dockerfile or `entrypoint.py` | revision + 1 | patch | Human PR that runs `bash hack/bump-version.sh` |

A made-up timeline shows how the numbers move.

- Day 1. The first release is image `0.11.0-1` with chart `0.1.0`.
- Day 9. Renovate bumps the distroless digest, the PR automerges, and `0.11.0-2` ships with chart `0.1.1`.
- Day 10. A new chart value lands by hand as chart `0.2.0`, still on image `0.11.0-2`.
- Day 30. PyKMIP tags `v0.12.0`. Renovate opens a PR with image `0.12.0-1` and chart `0.3.0`, and the owner merges it after a look.

A merge to `main` releases only when `Chart.yaml`, the Dockerfile, a lock file or `entrypoint.py` changed, and only the versions the registry does not have yet. A published tag never moves.

Renovate holds an update for 3 days after its release. A security update skips that hold, because the Renovate default for `vulnerabilityAlerts` sets `minimumReleaseAge` to null, and the OSV alerts use that config. The weekly lock refresh has no release dates to check, so the Renovate workflow sets `UV_EXCLUDE_NEWER` to 3 days for every uv run, and the refresh still waits 3 days. The same variable reaches the uv run of a security PR. So a Python security fix younger than 3 days fails to lock. Wait for it, or regenerate the lock by hand with the uv command in its header and run `bash hack/bump-version.sh` in the same PR. Keep that header line exactly as uv wrote it, because Renovate reads the command from it.

The image dependency branch and the weekly lock refresh both automerge, and each one bumps the revision. So one Renovate cycle can ship two releases, for example `0.11.0-3` and `0.11.0-4` on the same day.

If a release run fails after a push, use "Re-run failed jobs" on that run. For the image job that works for one day, while the digest artifacts last. After that, the next run stops with an error that names the unsigned or unattested artifact, and the fix is a new packaging revision with `bash hack/bump-version.sh` in a PR. If that error follows a network or registry failure, re-run instead of bumping. Two failures leave no error for a later run to find, so only a re-run repairs them. One is a failure between the provenance and the SBOM attestations. The other is a failed publish job, which leaves the git tags and the GitHub Release missing. The header comment of `.github/workflows/release.yml` explains each case.

## Owner setup

These settings live in GitHub, not in the repo.

- Add the Actions secret `RENOVATE_TOKEN`. It must be a personal access token, because a merge made with `GITHUB_TOKEN` does not start the release workflow. The [Renovate GitHub platform docs](https://docs.renovatebot.com/modules/platform/github/) list the permissions of a fine-grained token. They are read and write on Commit statuses, Contents, Issues, Pull requests and Workflows, plus read on Dependabot alerts. The Members permission in that list applies only to an organization.
- Turn on "Allow auto-merge" in the repo settings, because Renovate uses GitHub auto-merge.
- Protect `main` with the required status checks `Lint`, `Test (amd64)` and `Test (arm64)`. Require signed commits and linear history, and block force pushes. Renovate commits through the API, so GitHub signs them.
- After the first release, set the GHCR packages `pykmip` and `charts/pykmip` to public. GHCR creates them private, and the dry-run packages can stay that way.
- Turn on private vulnerability reporting under the repo's code security settings, so [SECURITY.md](SECURITY.md) works.

## Run the tests locally

You need docker with buildx, plus kind, kubectl and helm for the kind tests, and chart-testing for the `ct` mode. The kind test makes its own cluster and kubeconfig, so your current context stays as it is.

```sh
docker buildx build --load --target runtime --tag pykmip:ci .
docker buildx build --load --target test --tag pykmip-test:ci .

test/image-test.sh pykmip:ci
test/container-test.sh pykmip:ci pykmip-test:ci
test/kind-test.sh pykmip:ci pykmip-test:ci chart
test/kind-test.sh pykmip:ci pykmip-test:ci deploy
test/kind-test.sh pykmip:ci pykmip-test:ci ct
```

The checks from the lint workflow run without a cluster.

```sh
hack/check-versions.sh
bash test/bump-version-test.sh
hadolint Dockerfile
shellcheck hack/*.sh test/*.sh
actionlint
helm lint --strict charts/pykmip
ct lint --config ct.yaml --all
helm-docs --chart-search-root charts
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers commits, lock files and version bumps.
