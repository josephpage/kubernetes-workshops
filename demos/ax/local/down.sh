#!/usr/bin/env bash
# Nettoyage de la variante locale : supprime le cluster kind créé par
# `ax local start` (avec ses volumes), le registre local et les fichiers générés.
source "$(dirname "$0")/../scripts/lib.sh"

require_cmd docker
load_workshop_env
[[ "${AX_CLOUD}" == "local" ]] || die "${WORKSHOP_ENV} n'est pas celui de la variante locale (AX_CLOUD=${AX_CLOUD})"
require_cmd ax

log "Suppression du cluster ${CLUSTER_NAME}"
ax local delete --name "${CLUSTER_NAME}"

log "Suppression des images de l'atelier"
docker images --format '{{.Repository}} {{.ID}}' | awk -v repo="${AGENT_IMAGE_REPO}" '$1 == repo {print $2}' | sort -u \
  | xargs docker rmi -f >/dev/null 2>&1 || true

# Le nom kind-registry est une convention partagée par d'autres outils : on ne
# supprime le registre que s'il ne contient que l'image de l'atelier.
catalog="$(curl -sf http://localhost:5001/v2/_catalog || true)"
if [[ "${catalog}" =~ ^\{\"repositories\":\[(\"ax-agent-runner\")?\]\}$ ]]; then
  log "Suppression du registre local"
  docker rm -f -v kind-registry >/dev/null
else
  warn "le registre kind-registry contient d'autres images : il est conservé (docker rm -f -v kind-registry pour le supprimer)"
fi

rm -f "${KUBECONFIG}" "${WORKSHOP_ENV}"
ok "Variante locale nettoyée"
echo "Avec Colima, rendez l'espace disque à macOS : colima ssh -- sudo fstrim -a"
echo "Binaires installés par l'atelier (ax, kubectl-ate, kind...) : ${AX_BIN_DIR}"
