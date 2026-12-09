# pykmip-oci

[![Lint](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/lint.yml/badge.svg)](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/lint.yml)
[![Release](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/release.yml/badge.svg)](https://github.com/imusmanmalik/pykmip-oci/actions/workflows/release.yml)
[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/imusmanmalik/pykmip-oci/badge)](https://scorecard.dev/viewer/?uri=github.com/imusmanmalik/pykmip-oci)
[![License](https://img.shields.io/github/license/imusmanmalik/pykmip-oci)](LICENSE)
[![Artifact Hub](https://img.shields.io/endpoint?url=https://artifacthub.io/badge/repository/pykmip-oci)](https://artifacthub.io/packages/search?repo=pykmip-oci)
[![Docker Hub](https://img.shields.io/docker/pulls/immalik/pykmip?label=docker%20hub)](https://hub.docker.com/r/immalik/pykmip)

The upstream [PyKMIP](https://github.com/OpenKMIP/PyKMIP) KMIP server, packaged for test and lab use only. It is not a production key manager. Use it to give something like ceph-csi KMIP encryption a key server in a lab cluster or a CI job, and throw it away afterwards.

From PyKMIP `0.11.0`, with no source patches, the repo builds a multi-arch distroless image for amd64 and arm64, a Helm chart and plain Kubernetes manifests. The image runs as UID 65532 on a read-only root filesystem, and the server asks for a client certificate on every connection. Each release is signed with cosign keyless and has SLSA provenance and SBOM attestations. The GitHub Release has the SPDX and CycloneDX SBOM files.

This project is not affiliated with, endorsed by or sponsored by OpenKMIP or the PyKMIP authors. It is Apache-2.0 licensed, and [NOTICE](NOTICE) names the upstream copyright.

## Where to get it

- The image is `ghcr.io/imusmanmalik/pykmip:<tag>`.
- Docker Hub has the same image as [`immalik/pykmip:<tag>`](https://hub.docker.com/r/immalik/pykmip), with the same digest and its own signature. Use it in place of the GHCR name in any command below.
- The Helm chart is `oci://ghcr.io/imusmanmalik/charts/pykmip`, also listed on [Artifact Hub](https://artifacthub.io/packages/search?repo=pykmip-oci).
- The kustomize manifests are in `deploy/`.
- The [GitHub Releases](https://github.com/imusmanmalik/pykmip-oci/releases) list every image tag and chart version with its digest.

## What it is not

- There is no HA. The chart runs one replica with the `Recreate` strategy, because the server keeps every key in one SQLite file on a ReadWriteOnce volume.
- There is no HSM. Key material sits in that SQLite file.
- The server binds IPv4 only, so IPv6-only clusters are not supported. The Service is `SingleStack` IPv4. The upstream issue is [OpenKMIP/PyKMIP#711](https://github.com/OpenKMIP/PyKMIP/issues/711), and [OpenKMIP/PyKMIP#745](https://github.com/OpenKMIP/PyKMIP/pull/745) adds IPv6 bind support.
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

The server reads `/etc/pykmip/server.conf` and the three files in `/etc/pykmip/tls`. UID 65532 must be able to read them through the bind mount. Set `PYKMIP_IMAGE_TAG` to the image tag in the notes of the [latest GitHub Release](https://github.com/imusmanmalik/pykmip-oci/releases/latest).

```sh
PYKMIP_IMAGE_TAG=0.11.0-1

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
  "ghcr.io/imusmanmalik/pykmip:$PYKMIP_IMAGE_TAG"
```

The tmpfs on `/var/lib/pykmip` loses the keys when the container stops. Swap it for `-v pykmip-data:/var/lib/pykmip` to keep them in a named volume.

## Quick start with helm

Create the TLS Secret with the keys `tls.crt`, `tls.key` and `ca.crt`, then install the chart. Set `CHART_VERSION` to the chart version in the notes of the [latest GitHub Release](https://github.com/imusmanmalik/pykmip-oci/releases/latest).

```sh
CHART_VERSION=0.1.0

kubectl create namespace pykmip
kubectl -n pykmip create secret generic pykmip-tls \
  --from-file tls.crt=test/certs/tls.crt \
  --from-file tls.key=test/certs/tls.key \
  --from-file ca.crt=test/certs/ca.crt
helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip --version "$CHART_VERSION" \
  --namespace pykmip \
  --set tls.existingSecret=pykmip-tls
```

With cert-manager, the chart makes the server certificate itself. The issuer must write `ca.crt` into the Secret, as the CA issuer does, and your client certificates must come from the same CA.

```sh
CHART_VERSION=0.1.0

helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip --version "$CHART_VERSION" \
  --namespace pykmip --create-namespace \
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

Clients speak KMIP over mutual TLS on port 5696. In the cluster, the address is `pykmip.pykmip.svc`. For a quick look from your machine, `kubectl -n pykmip port-forward svc/pykmip 5696` works with the `localhost` SAN from above. Install the PyKMIP version of the image tag, which is the part before the dash. For the image `0.11.0-1` that is `pip install pykmip==0.11.0`. A short client, run from the repo root against the docker or port-forward setup, looks like this.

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

The GitHub Release notes list the image digest and the chart digest. Both are signed by the release workflow on `main`. The image digest is the digest of the multi-arch index, and that is the digest to verify, because the per-platform manifests have no signature of their own. The release signs with cosign v3, so verify with cosign v3 or later. Set the two variables from the release notes.

```sh
IMAGE_DIGEST="sha256:<image index digest from the release notes>"
CHART_DIGEST="sha256:<chart digest from the release notes>"

cosign verify "ghcr.io/imusmanmalik/pykmip@$IMAGE_DIGEST" \
  --certificate-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com

cosign verify "ghcr.io/imusmanmalik/charts/pykmip@$CHART_DIGEST" \
  --certificate-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

The image also has SLSA build provenance from the same workflow.

```sh
gh attestation verify "oci://ghcr.io/imusmanmalik/pykmip@$IMAGE_DIGEST" \
  --repo imusmanmalik/pykmip-oci \
  --cert-identity https://github.com/imusmanmalik/pykmip-oci/.github/workflows/release.yml@refs/heads/main \
  --cert-oidc-issuer https://token.actions.githubusercontent.com \
  --predicate-type https://slsa.dev/provenance/v1
```

The Docker Hub copy `docker.io/immalik/pykmip` has the same digest and its own signature from the same workflow. To check it, put `docker.io/immalik/pykmip` in place of `ghcr.io/imusmanmalik/pykmip` in the image commands above. GitHub stores the provenance by digest, so `gh attestation verify` works with either name.

To pin the chart to the image you checked, install with `--set image.digest="$IMAGE_DIGEST"`.

## Versioning

The image tag is `<upstream version>-<packaging revision>`, starting at `0.11.0-1`. There is no `latest` tag and no `v` prefix. The chart has its own SemVer, starting at `0.1.0`, because Helm reads `0.11.0-1` as a prerelease and skips it without `--version`. The chart `appVersion` is the image tag, and `charts/pykmip/Chart.yaml` holds both numbers. [CONTRIBUTING.md](CONTRIBUTING.md) explains when each number changes, how releases run, and the maintainer setup.
