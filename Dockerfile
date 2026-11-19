# syntax=docker/dockerfile:1.27.1@sha256:4edf897a3ffa55b89f906fc8cc78afdb3f1834cc9c7083565e611a8a7d5fe99e

ARG BUILD_BASE=debian:trixie-slim
ARG BUILD_DIGEST=sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
ARG RUNTIME_BASE=gcr.io/distroless/python3-debian13:nonroot
ARG RUNTIME_DIGEST=sha256:6c4cb3bfa4b555429dd19541796a6ba6b30c84675b460bd0bd5072f7d5bdae71

# renovate: datasource=github-tags depName=OpenKMIP/PyKMIP
ARG PYKMIP_VERSION=0.11.0
ARG PYKMIP_COMMIT=ac56700c254b8070f48f54a3fdcf14a94dc0e409
# Hash of the commit tarball. hack/bump-version.sh sets it from PYKMIP_COMMIT.
ARG PYKMIP_SHA256=cff605f9c08f9d8ee87d061519e957e9e2acdaeb12771974c888d6eb2ae0e339

FROM ${BUILD_BASE}@${BUILD_DIGEST} AS build

ARG PYKMIP_VERSION
ARG PYKMIP_COMMIT
ARG PYKMIP_SHA256

# The venv links to /usr/bin/python3, the same interpreter path that distroless has.
# The Debian release and Python minor version must match the runtime base.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      python3=3.13.5-1 \
      python3-venv=3.13.5-1 \
      python3.13=3.13.5-2+deb13u5 \
      python3.13-venv=3.13.5-2+deb13u5 \
      libpython3.13-stdlib=3.13.5-2+deb13u5 \
 && rm -rf /var/lib/apt/lists/* \
 && /usr/bin/python3 -m venv /opt/pykmip

# No bytecode, because the runtime root filesystem is read-only and the image stays smaller.
ENV PIP_NO_COMPILE=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Wheels only, so a dependency that needs a compiler fails the build.
COPY build-requirements.txt requirements.txt /tmp/
RUN /opt/pykmip/bin/python -m pip install --require-hashes --no-deps --only-binary :all: \
      -r /tmp/build-requirements.txt -r /tmp/requirements.txt

ADD --checksum=sha256:${PYKMIP_SHA256} \
    https://github.com/OpenKMIP/PyKMIP/archive/${PYKMIP_COMMIT}.tar.gz /tmp/pykmip.tar.gz

# Build isolation would download an unpinned setuptools, so the build uses the locked one.
# The version check stops a commit bump that leaves PYKMIP_VERSION stale.
# kmip/demos holds a demo TLS key, and the server does not import it.
RUN /opt/pykmip/bin/python -m pip install --no-build-isolation --no-deps /tmp/pykmip.tar.gz \
 && test "$(/opt/pykmip/bin/python -c 'import kmip; print(kmip.__version__)')" = "${PYKMIP_VERSION}" \
 && /opt/pykmip/bin/python -m pip uninstall -y setuptools pip \
 && rm -r /opt/pykmip/lib/python3*/site-packages/kmip/demos \
 && find /opt/pykmip -depth -type d -name __pycache__ -exec rm -rf {} + \
 && install -d -o 65532 -g 65532 /var/lib/pykmip /etc/pykmip/policies

# The KMIP client for the container tests. It stays before runtime, so runtime is the default target.
FROM build AS test

COPY test/kmip_round_trip.py /opt/test/kmip_round_trip.py

USER 65532:65532
ENTRYPOINT ["/opt/pykmip/bin/python", "/opt/test/kmip_round_trip.py"]

FROM ${RUNTIME_BASE}@${RUNTIME_DIGEST} AS runtime

ARG RUNTIME_BASE
ARG RUNTIME_DIGEST
ARG PYKMIP_COMMIT
ARG PYKMIP_VERSION
# The release build sets both. The defaults mark a local build.
ARG IMAGE_VERSION=${PYKMIP_VERSION}-dev
ARG IMAGE_REVISION=unknown

LABEL org.opencontainers.image.title="pykmip" \
      org.opencontainers.image.description="Unofficial PyKMIP server image for test and lab setups" \
      org.opencontainers.image.source="https://github.com/imusmanmalik/pykmip-oci" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      org.opencontainers.image.revision="${IMAGE_REVISION}" \
      org.opencontainers.image.licenses="Apache-2.0" \
      org.opencontainers.image.base.name="${RUNTIME_BASE}" \
      org.opencontainers.image.base.digest="${RUNTIME_DIGEST}" \
      io.github.imusmanmalik.pykmip.upstream.commit="${PYKMIP_COMMIT}"

COPY --from=build /opt/pykmip /opt/pykmip
COPY entrypoint.py /opt/pykmip/entrypoint.py
COPY --from=build --chown=65532:65532 /var/lib/pykmip /var/lib/pykmip
COPY --from=build --chown=65532:65532 /etc/pykmip /etc/pykmip

USER 65532:65532
EXPOSE 5696
# -I keeps the working directory and user site packages off sys.path.
ENTRYPOINT ["/opt/pykmip/bin/python", "-I", "/opt/pykmip/entrypoint.py"]
# The upstream file log needs a writable /tmp. It rotates at 1 MB and keeps 5 old files.
CMD ["-f", "/etc/pykmip/server.conf", "-l", "/tmp/pykmip/server.log"]
