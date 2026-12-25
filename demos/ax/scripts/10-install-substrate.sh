#!/usr/bin/env bash
# Étape 1 de l'atelier (clouds) : installe Agent Substrate, le runtime de
# sandboxes d'AX, puis crée le WorkerPool sur lequel AX placera ses tâches.
#
# L'installeur officiel (cmd/ate-setup) est lancé depuis le tag
# ${SUBSTRATE_VERSION}, avec les images publiées par la release : aucun build.
source "$(dirname "$0")/lib.sh"

require_cmd curl go git kubectl perl
load_workshop_env
[[ "${AX_CLOUD}" != "local" ]] || die "variante locale : « ax local start » (lancé par local/up.sh) a déjà installé Substrate"
check_cluster_prereqs

SUBSTRATE_DIR="${WORK_DIR}/substrate-${SUBSTRATE_VERSION}"
clone_at agent-substrate/substrate "${SUBSTRATE_VERSION}" "${SUBSTRATE_DIR}"

# Les composants de l'atelier sont greffés sur l'overlay que l'installeur
# applique. Le clone sert d'une session à l'autre : on repart de l'overlay
# d'origine pour ne greffer que ce que demande l'environnement courant.
OVERLAY=manifests/ate-install/base/kustomization.yaml
COMPONENTS_DIR="${SUBSTRATE_DIR}/manifests/ate-install/components"
git -C "${SUBSTRATE_DIR}" checkout --quiet -- "${OVERLAY}"
rm -rf "${COMPONENTS_DIR}"/ax-workshop-*

kubectl create namespace ate-system --dry-run=client -o yaml | kubectl apply -f -

if [[ "${SNAPSHOT_BACKEND}" == "s3" ]]; then
  # Hors GKE : snapshots S3, images des sandboxes tirées anonymement
  # (voir platform/substrate/non-gke).
  log "Ajout du composant « non-gke » à l'overlay de Substrate"
  cp -R "${AX_DEMO_DIR}/platform/substrate/non-gke" "${COMPONENTS_DIR}/ax-workshop-non-gke"
  printf '\ncomponents:\n  - ../components/ax-workshop-non-gke\n' >> "${SUBSTRATE_DIR}/${OVERLAY}"

  log "Secret ate-system/ate-snapshot-storage (accès S3 des snapshots)"
  args=(--from-literal=AWS_REGION="${S3_REGION}")
  [[ -n "${S3_ENDPOINT}" ]] && args+=(--from-literal=AWS_ENDPOINT_URL="${S3_ENDPOINT}")
  [[ "${S3_FORCE_PATH_STYLE}" == "true" ]] && args+=(--from-literal=AWS_S3_USE_PATH_STYLE=true)
  [[ -n "${S3_ACCESS_KEY_ID}" ]] && args+=(--from-literal=AWS_ACCESS_KEY_ID="${S3_ACCESS_KEY_ID}" --from-literal=AWS_SECRET_ACCESS_KEY="${S3_SECRET_ACCESS_KEY}")
  kubectl -n ate-system create secret generic ate-snapshot-storage "${args[@]}" --dry-run=client -o yaml | kubectl apply -f -

  if [[ "${S3_IN_CLUSTER}" == "true" ]]; then
    log "Déploiement de rustfs (stockage S3 dans le cluster)"
    SNAPSHOT_BUCKET="${SNAPSHOT_LOCATION#gs://}"
    export SNAPSHOT_BUCKET="${SNAPSHOT_BUCKET%%/*}"
    render "${AX_DEMO_DIR}/platform/substrate/rustfs.yaml" | kubectl apply -f -
    kubectl -n ate-system rollout status deployment/rustfs --timeout=5m
    kubectl -n ate-system wait --for=condition=complete job/rustfs-bucket-init --timeout=5m
  fi
fi

# Compte GCP de transfert des snapshots : fourni par terraform/gcp sur GKE,
# factice ailleurs (exigé par l'installeur, ignoré par le backend S3).
export SNAPSHOT_TRANSFER_GSA_NAME="${SNAPSHOT_TRANSFER_GSA_NAME:-inutilise-hors-gke}"
export SNAPSHOT_TRANSFER_PROJECT_ID="${SNAPSHOT_TRANSFER_PROJECT_ID:-inutilise-hors-gke}"
export SUBSTRATE_IMAGE_REPO SUBSTRATE_VERSION WORKER_IMAGE
render "${AX_DEMO_DIR}/platform/substrate/substrate-install.yaml" > "${WORK_DIR}/substrate-install.yaml"

# CLUSTER_NAME est exporté par workshop.env ; ate-setup le lirait comme le nom
# d'un cluster GKE. Il suit ici le contexte courant du kubeconfig de l'atelier.
KUBECTL_CONTEXT="$(kubectl config current-context)"
log "Installation du plan de contrôle Substrate ${SUBSTRATE_VERSION}"
(
  cd "${SUBSTRATE_DIR}"
  env -u CLUSTER_NAME KUBECTL_CONTEXT="${KUBECTL_CONTEXT}" \
    go run ./cmd/ate-setup --no-dev-env --config "${WORK_DIR}/substrate-install.yaml" \
    deploy ate-system --sandbox-classes=gvisor
)

log "WorkerPool ax-workers"
render "${AX_DEMO_DIR}/platform/substrate/workerpool.yaml" | kubectl apply -f -
kubectl -n ax-workers wait --for=jsonpath='{.status.readyReplicas}'=3 workerpool/ax-workers --timeout=10m

install_kubectl_ate

ok "Agent Substrate ${SUBSTRATE_VERSION} est installé"
kubectl -n ate-system get pods
kubectl get workerpools -A
