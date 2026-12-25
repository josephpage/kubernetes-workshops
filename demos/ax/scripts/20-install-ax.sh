#!/usr/bin/env bash
# Étape 2 de l'atelier (clouds) : installe le CLI `ax` sur le poste, puis AX dans
# le cluster (ax-server et sa base PostgreSQL, namespace ax-system).
#
# `ax install` déploie les images publiées avec la release, épinglées par digest,
# et enregistre ax-server auprès de Substrate.
source "$(dirname "$0")/lib.sh"

require_cmd curl kubectl
load_workshop_env
[[ "${AX_CLOUD}" != "local" ]] || die "variante locale : « ax local start » (lancé par local/up.sh) a déjà installé AX"

kubectl get deployment ate-api-server -n ate-system >/dev/null 2>&1 \
  || die "Substrate introuvable (ate-api-server dans ate-system) : lancez d'abord scripts/10-install-substrate.sh"

install_ax_cli

log "Installation d'AX ${AX_VERSION} dans ax-system"
ax install --context "$(kubectl config current-context)"

ok "AX ${AX_VERSION} est installé"
kubectl -n ax-system get pods
echo
echo "Ajoutez ${AX_BIN_DIR} à votre PATH (source workshop.env le fait), puis : ax version && ax ctx"
