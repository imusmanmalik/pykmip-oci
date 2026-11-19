# Security policy

This repo packages the PyKMIP server for test and lab use. It is not a production key manager, so please don't report "no HA" or "no HSM" as a vulnerability. The README lists those limits.

## Reporting a vulnerability

Use GitHub private vulnerability reporting. Open the Security tab of this repo and pick "Report a vulnerability", or go straight to https://github.com/imusmanmalik/pykmip-oci/security/advisories/new. Please don't open a public issue for it.

Say which image tag or chart version you used, how to reproduce the problem, and what an attacker gains. You'll get an answer when the maintainer has looked at it. There is no fixed response time, because this is a one-person project.

## Scope

Reports here cover the packaging.

- The Dockerfile and the image contents, for example a secret or a vulnerable package in the image.
- `entrypoint.py`, the Helm chart and the manifests in `deploy/`, for example a weak default in the pod security settings or the TLS setup.
- The GitHub workflows, the signatures and the attestations.

A bug in the KMIP server itself belongs upstream at https://github.com/OpenKMIP/PyKMIP. That covers the KMIP protocol handling, the TLS and client certificate checks inside the server, and the key storage. If you aren't sure where a problem lives, report it here and it gets passed on.

## Supported versions

Only the newest image tag and the newest chart version get fixes. A fix ships as a new packaging revision, for example `0.11.0-2` after `0.11.0-1`. A published tag never changes.
