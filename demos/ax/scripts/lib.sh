# Fonctions communes aux scripts de l'atelier AX. À sourcer, pas à exécuter.
# shellcheck shell=bash

set -euo pipefail

AX_DEMO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="${WORK_DIR:-${AX_DEMO_DIR}/.work}"
WORKSHOP_ENV="${WORKSHOP_ENV:-${AX_DEMO_DIR}/workshop.env}"

# shellcheck source=../versions.env
source "${AX_DEMO_DIR}/versions.env"
mkdir -p "${WORK_DIR}"

log()  { printf '\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '\033[1;32m✔ %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[1;31m✘ %s\033[0m\n' "$*" >&2; exit 1; }

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "${cmd}" >/dev/null 2>&1 || die "commande introuvable : ${cmd} (voir les prérequis du README)"
  done
}

# Charge le contrat généré par OpenTofu (terraform/<cloud>).
load_workshop_env() {
  [[ -f "${WORKSHOP_ENV}" ]] || die "${WORKSHOP_ENV} introuvable : lancez d'abord tofu apply dans terraform/<cloud> (ou local/up.sh)"
  # shellcheck source=/dev/null
  source "${WORKSHOP_ENV}"
  [[ -f "${KUBECONFIG}" ]] || die "kubeconfig introuvable : ${KUBECONFIG}"
}

# Binaires installés par l'atelier (ax, kubectl-ate), aux versions épinglées.
AX_BIN_DIR="${AX_BIN_DIR:-${HOME}/.ax/bin}"
export PATH="${AX_BIN_DIR}:${PATH}"

# Installe le CLI ax de la release épinglée. L'installeur officiel, lu au tag de
# la release, vérifie la somme SHA-256 de l'archive.
install_ax_cli() {
  if [[ -x "${AX_BIN_DIR}/ax" ]] && "${AX_BIN_DIR}/ax" version 2>/dev/null | grep -qF "${AX_VERSION} "; then
    return 0
  fi
  log "Installation du CLI ax ${AX_VERSION} dans ${AX_BIN_DIR}"
  curl -fsSL "https://raw.githubusercontent.com/google/ax/${AX_VERSION}/install.sh" -o "${WORK_DIR}/ax-install.sh"
  AX_VERSION="${AX_VERSION}" AX_INSTALL_DIR="${AX_BIN_DIR}" sh "${WORK_DIR}/ax-install.sh"
}

# Installe le plugin kubectl-ate publié avec la release de Substrate, après
# vérification de sa somme SHA-256.
install_kubectl_ate() {
  local os arch asset url expected actual
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$(uname -m)" in
    x86_64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *) die "architecture non supportée : $(uname -m)" ;;
  esac
  asset="kubectl-ate-${os}-${arch}"
  url="https://github.com/agent-substrate/substrate/releases/download/${SUBSTRATE_VERSION}/${asset}"
  log "Installation du plugin kubectl-ate ${SUBSTRATE_VERSION} dans ${AX_BIN_DIR}"
  mkdir -p "${AX_BIN_DIR}"
  curl -fsSL "${url}" -o "${WORK_DIR}/${asset}"
  expected="$(curl -fsSL "${url}.sha256" | awk '{print $1}')"
  actual="$( (sha256sum "${WORK_DIR}/${asset}" 2>/dev/null || shasum -a 256 "${WORK_DIR}/${asset}") | awk '{print $1}')"
  [[ -n "${expected}" && "${expected}" == "${actual}" ]] || die "somme SHA-256 inattendue pour ${asset}"
  install -m 0755 "${WORK_DIR}/${asset}" "${AX_BIN_DIR}/kubectl-ate"
}

# Clone (ou réutilise) un dépôt GitHub à un tag donné, en lecture seule.
clone_at() {
  local repo="$1" tag="$2" dir="$3"
  if [[ -d "${dir}/.git" ]]; then
    local current
    current="$(git -C "${dir}" describe --tags --exact-match 2>/dev/null || true)"
    [[ "${current}" == "${tag}" ]] || die "${dir} n'est pas au tag ${tag} (trouvé : ${current:-aucun}) ; supprimez-le pour recloner"
    return 0
  fi
  log "Clone de ${repo}@${tag}"
  git clone --quiet --depth 1 --branch "${tag}" "https://github.com/${repo}.git" "${dir}"
}

# Remplace ${VAR} par la valeur de la variable d'environnement VAR (comme envsubst,
# sans dépendre de gettext). Échoue si une variable référencée n'est pas définie.
render() {
  perl -pe 's/\$\{(\w+)\}/defined $ENV{$1} ? $ENV{$1} : die "variable non définie : $1\n"/ge' "$@"
}

# Référence de l'image des sandboxes, épinglée par digest : Substrate refuse les
# ActorTemplates dont l'image n'est désignée que par un tag (« must be pinned by
# digest ») ; un tag peut changer, un golden snapshot doit rester reproductible.
resolve_agent_image() {
  local ref="${AGENT_IMAGE_REPO}:${AGENT_IMAGE_TAG}" digest
  digest="$(docker buildx imagetools inspect "${ref}" --format '{{.Manifest.Digest}}' 2>/dev/null)" \
    || die "image ${ref} introuvable : lancez d'abord scripts/30-build-agent-image.sh"
  echo "${ref}@${digest}"
}

# Vérifie que le cluster sert les APIs de certificats dont Substrate a besoin.
check_cluster_prereqs() {
  local server_version resource
  server_version="$(kubectl version -o json | perl -0ne 'print "$1.$2" if /"serverVersion".*?"major":\s*"(\d+)".*?"minor":\s*"(\d+)/s')"
  log "Cluster Kubernetes ${server_version} (minimum ${KUBERNETES_MIN_VERSION})"
  for resource in clustertrustbundles podcertificaterequests; do
    kubectl api-resources --api-group=certificates.k8s.io -o name | grep -q "^${resource}" \
      || die "l'API ${resource} n'est pas servie : Kubernetes ${KUBERNETES_MIN_VERSION}+ requis (ou 1.36 avec les APIs bêta activées)"
  done
  # Le cache d'images de Substrate monte ses couches avec lowerdir+ (Linux 6.8).
  local kernel
  for kernel in $(kubectl get nodes -o jsonpath='{.items[*].status.nodeInfo.kernelVersion}'); do
    printf '6.8\n%s\n' "${kernel}" | sort -V -C \
      || warn "nœud en noyau ${kernel} : Substrate attend Linux 6.8+ (sauf correctif rétroporté)"
  done
  ok "APIs ClusterTrustBundle et PodCertificateRequest disponibles"
}
