#!/usr/bin/env bash
# Étape 3 de l'atelier : construit et pousse l'image des sandboxes (OpenCode,
# Python, pytest), voir images/agent-runner/Dockerfile.
#
# PUSH=false construit sans pousser (validation locale, sans cluster).
source "$(dirname "$0")/lib.sh"

require_cmd docker
PUSH="${PUSH:-true}"

if [[ "${PUSH}" == "true" ]]; then
  load_workshop_env
else
  # shellcheck source=/dev/null
  [[ -f "${WORKSHOP_ENV}" ]] && source "${WORKSHOP_ENV}"
  AGENT_IMAGE_REPO="${AGENT_IMAGE_REPO:-localhost/ax-agent-runner}"
fi
# Nœuds amd64 sur les clouds ; architecture du poste dans la variante locale.
PLATFORM="${PLATFORM:-${AGENT_IMAGE_PLATFORM:-linux/amd64}}"

AGENT_IMAGE="${AGENT_IMAGE_REPO}:${AGENT_IMAGE_TAG}"
log "Build de ${AGENT_IMAGE} (${PLATFORM})"
output=(--load)
[[ "${PUSH}" == "true" ]] && output=(--push)
docker buildx build \
  --platform "${PLATFORM}" \
  --build-arg OPENCODE_VERSION="${OPENCODE_VERSION}" \
  --build-arg RIPGREP_VERSION="${RIPGREP_VERSION}" \
  --tag "${AGENT_IMAGE}" \
  "${output[@]}" \
  "${AX_DEMO_DIR}/images/agent-runner"

if [[ "${PUSH}" == "true" ]]; then
  ok "Image poussée : $(resolve_agent_image)"
else
  ok "Image construite : ${AGENT_IMAGE}"
fi
