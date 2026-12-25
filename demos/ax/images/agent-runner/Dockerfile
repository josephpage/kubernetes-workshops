# syntax=docker/dockerfile:1.7
#
# Image des sandboxes de l'atelier : l'agent de code OpenCode, son lanceur, Python
# et pytest. Rien d'AX dedans : depuis AX v0.4.0, le runner (PID 1) est monté dans
# la sandbox depuis son propre volume, et suit donc la version du serveur.
#
# Construite par scripts/30-build-agent-image.sh. Les étapes lourdes s'exécutent
# sur l'architecture de la machine de build ($BUILDPLATFORM) : l'étape finale ne
# contient que des COPY, donc aucune émulation QEMU même depuis un Mac ARM.

ARG PYTHON_IMAGE=python:3.12-bookworm

# 1. OpenCode, ripgrep et dépendances Python, téléchargés pour l'architecture cible.
#    ripgrep : sans rg dans le PATH, OpenCode le télécharge au premier appel de
#    ses outils de recherche, et son extraction échoue dans gVisor (chown refusé).
FROM --platform=$BUILDPLATFORM ${PYTHON_IMAGE} AS deps
ARG TARGETARCH
ARG OPENCODE_VERSION
ARG RIPGREP_VERSION
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) oc=x64-baseline; plat=x86_64; rg=x86_64-unknown-linux-musl ;; \
      arm64) oc=arm64; plat=aarch64; rg=aarch64-unknown-linux-gnu ;; \
      *) echo "architecture non supportée : ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    mkdir -p /opt/opencode/bin; \
    curl -fsSL "https://github.com/anomalyco/opencode/releases/download/${OPENCODE_VERSION}/opencode-linux-${oc}.tar.gz" \
      | tar -xz -C /opt/opencode/bin; \
    curl -fsSL "https://github.com/BurntSushi/ripgrep/releases/download/${RIPGREP_VERSION}/ripgrep-${RIPGREP_VERSION}-${rg}.tar.gz" \
      | tar -xz --no-same-owner --strip-components=1 -C /opt/opencode/bin "ripgrep-${RIPGREP_VERSION}-${rg}/rg"; \
    pip install --no-cache-dir --target /opt/python --only-binary=:all: \
      --python-version 3.12 --implementation cp \
      --platform "manylinux_2_17_${plat}" --platform "manylinux2014_${plat}" --platform "manylinux_2_28_${plat}" \
      pytest

# 2. Image finale : uniquement des COPY.
# python:3.12-bookworm fournit déjà git, curl, openssh-client et procps.
FROM ${PYTHON_IMAGE}
ENV PYTHONPATH=/opt/python \
    PATH=/opt/python/bin:/opt/opencode/bin:${PATH} \
    OPENCODE_CONFIG=/etc/opencode/opencode.json \
    OPENCODE_DISABLE_AUTOUPDATE=true \
    LLM_GATEWAY_URL=http://litellm.llm-gateway.svc.cluster.local:4000/v1
COPY --from=deps /opt/opencode /opt/opencode
COPY --from=deps /opt/python /opt/python
COPY opencode.json /etc/opencode/opencode.json
# Exécuté par le runner pour une Task qui a un `goal` et pas de `commands`.
COPY --chmod=0755 ax-launcher /usr/local/bin/ax-launcher
