# pykmip

PyKMIP KMIP server for lab and test use

The chart runs one replica of the upstream PyKMIP server with a SQLite database on a PersistentVolumeClaim. It needs Kubernetes `>=1.29.0-0`.

## Install

The server needs a TLS Secret with the keys `tls.crt`, `tls.key` and `ca.crt`. Clients must present a certificate that `ca.crt` signed.

```sh
helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip --set tls.existingSecret=pykmip-tls
```

With cert-manager, the chart creates the server certificate from an issuer.

```sh
helm install pykmip oci://ghcr.io/imusmanmalik/charts/pykmip \
  --set tls.certManager.enabled=true \
  --set tls.certManager.issuerRef.name=my-ca-issuer
```

## Limits

- The Service is IPv4 only, because the server binds IPv4 only.
- The server takes up to 10 seconds to exit after SIGTERM, so `terminationGracePeriodSeconds` defaults to 15.
- `helm uninstall` keeps the chart-made PersistentVolumeClaim, because it holds every stored key. Delete the claim by hand to drop the keys, or set `persistence.keepOnUninstall` to `false`.
- The server reads the TLS files at start. Restart the pod after a certificate renewal.

## Values

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| affinity | object | `{}` | Affinity for the pod. |
| fullnameOverride | string | `""` | Overrides the full resource name. |
| image.digest | string | `""` | Image digest, for example `sha256:...`. When set, the chart ignores `image.tag`. |
| image.pullPolicy | string | `"IfNotPresent"` | Image pull policy. |
| image.repository | string | `"ghcr.io/imusmanmalik/pykmip"` | Image repository. |
| image.tag | string | `""` | Image tag. Defaults to the chart appVersion. |
| nameOverride | string | `""` | Overrides the chart name in resource names and labels. |
| networkPolicy.enabled | bool | `false` | Creates a NetworkPolicy that limits ingress to the KMIP port. |
| networkPolicy.ingressFrom | list | `[]` | NetworkPolicy peers that may connect to the KMIP port. Empty allows every source. |
| nodeSelector | object | `{}` | Node selector for the pod. |
| persistence.enabled | bool | `true` | Stores the SQLite database on a PersistentVolumeClaim. When false, the keys are lost on pod restart. |
| persistence.existingClaim | string | `""` | Name of an existing PersistentVolumeClaim to use. The chart then creates no claim. |
| persistence.keepOnUninstall | bool | `true` | Keeps the chart-made PersistentVolumeClaim on `helm uninstall`. Delete the claim by hand to drop the keys. |
| persistence.size | string | `"1Gi"` | Size of the PersistentVolumeClaim. |
| persistence.storageClass | string | `""` | StorageClass of the PersistentVolumeClaim. Empty uses the cluster default. |
| podAnnotations | object | `{}` | Extra annotations for the pod. |
| podLabels | object | `{}` | Extra labels for the pod. |
| resources | object | `{"requests":{"cpu":"10m","memory":"64Mi"}}` | Container resource requests and limits. |
| server.enableTlsClientAuth | bool | `true` | Checks that a client certificate has the clientAuth extended key usage. The server requires a client certificate signed by `ca.crt` in both cases. |
| server.extraConfig | object | `{}` | Extra `key=value` settings for the `[server]` section of `server.conf`. The keys can be `auth_suite`, `enable_tls_client_auth`, `logging_level` and `tls_cipher_suites`, the upstream options that the Service, the probes and the mounts do not depend on. An entry replaces the chart default for the same key. A value must fit on one line. |
| server.logLevel | string | `"INFO"` | Server log level. One of `DEBUG`, `INFO`, `WARNING`, `ERROR` or `CRITICAL`. `DEBUG` logs every KMIP message in hex, key material included. |
| service.port | int | `5696` | Service port. The container always listens on 5696. |
| service.type | string | `"ClusterIP"` | Service type. |
| terminationGracePeriodSeconds | int | `15` | Seconds the pod gets to stop. The server takes up to 10 seconds to exit after SIGTERM. |
| tls.certManager.dnsNames | list | `[]` | Extra DNS names for the server certificate. The Service DNS names are always included. |
| tls.certManager.duration | string | `"2160h"` | Lifetime of the server certificate. |
| tls.certManager.enabled | bool | `false` | Creates a cert-manager Certificate for the server. The issuer must write `ca.crt` to the Secret, as the CA issuer does. |
| tls.certManager.issuerRef | object | `{"group":"cert-manager.io","kind":"Issuer","name":""}` | Issuer that signs the server certificate. `name` is required when `tls.certManager.enabled` is true. |
| tls.existingSecret | string | `""` | Name of an existing Secret with the keys `tls.crt`, `tls.key` and `ca.crt`. Set this or enable `tls.certManager`, not both. |
| tolerations | list | `[]` | Tolerations for the pod. |
