#!/usr/bin/env bash
# Étape 0 de la variante locale : remplace `tofu apply` et les étapes 1 et 2 par
# l'installeur local officiel d'AX (`ax local start`) : un cluster kind avec Agent
# Substrate, un stockage S3 (rustfs), un WorkerPool et AX. Produit le même
# demos/ax/workshop.env que les Terraform : les exercices restent identiques.
#
# Le LLM de l'agent est celui du poste (LM Studio, Ollama, llama.cpp...), via
# son API compatible OpenAI :
#   LOCAL_LLM_URL=http://127.0.0.1:1234 LOCAL_LLM_MODEL=<modèle> \
#   LOCAL_LLM_API_KEY=<jeton, si le serveur en exige un> ./local/up.sh
# Les valeurs sont conservées dans workshop.env : un nouveau lancement (par
# exemple après un redémarrage de Docker) n'a pas besoin de les repréciser.
#
# Prérequis : un Docker « rootful » démarré (voir « Variante locale » du README).
source "$(dirname "$0")/../scripts/lib.sh"

require_cmd curl docker

CLUSTER=ax-local
NODE="${CLUSTER}-control-plane"
# Nom imposé : l'atelet installé par `ax local` lit les images de localhost:*
# dans le conteneur « kind-registry », port 5000.
REGISTRY_NAME=kind-registry
REGISTRY_PORT=5001
LOCAL_KUBECONFIG="${HOME}/.kube/kubeconfig-ax-local"

docker info >/dev/null 2>&1 || die "Docker ne répond pas (Colima : colima start, voir le README)"

# Le workshop.env d'une session cloud contient ses propres secrets : on ne
# l'écrase pas.
if [[ -f "${WORKSHOP_ENV}" ]] && ! grep -q '^export AX_CLOUD="local"$' "${WORKSHOP_ENV}"; then
  die "${WORKSHOP_ENV} appartient à une session cloud : détruisez-la (tofu destroy) ou déplacez ce fichier"
fi

# Valeur d'un lancement précédent (vide sinon), lue en sourçant workshop.env
# dans un sous-shell, comme le font les scripts de l'atelier.
previous() {
  [[ -f "${WORKSHOP_ENV}" ]] || return 0
  # shellcheck source=/dev/null
  (source "${WORKSHOP_ENV}" >/dev/null 2>&1 && printf '%s' "${!1:-}")
}

# --- LLM du poste -----------------------------------------------------------
LOCAL_LLM_URL="${LOCAL_LLM_URL:-$(previous LOCAL_LLM_URL || true)}"
LOCAL_LLM_MODEL="${LOCAL_LLM_MODEL:-$(previous LLM_MODEL || true)}"
LOCAL_LLM_API_KEY="${LOCAL_LLM_API_KEY:-$(previous LOCAL_LLM_API_KEY || true)}"
[[ -n "${LOCAL_LLM_URL}" && -n "${LOCAL_LLM_MODEL}" ]] \
  || die "LOCAL_LLM_URL et LOCAL_LLM_MODEL sont requis, par exemple LOCAL_LLM_URL=http://127.0.0.1:11434 LOCAL_LLM_MODEL=qwen3:8b pour Ollama (voir le README)"
LOCAL_LLM_URL="${LOCAL_LLM_URL%/}"
LOCAL_LLM_URL="${LOCAL_LLM_URL%/v1}"

log "LLM du poste : ${LOCAL_LLM_MODEL} (${LOCAL_LLM_URL})"
auth=()
[[ -n "${LOCAL_LLM_API_KEY}" ]] && auth=(-H "Authorization: Bearer ${LOCAL_LLM_API_KEY}")
models="$(curl -sf --max-time 10 ${auth[@]+"${auth[@]}"} "${LOCAL_LLM_URL}/v1/models")" \
  || die "serveur LLM injoignable ou jeton refusé : ${LOCAL_LLM_URL}/v1/models (serveur démarré ? LOCAL_LLM_API_KEY ?)"
grep -qF "\"${LOCAL_LLM_MODEL}\"" <<<"${models}" \
  || warn "modèle ${LOCAL_LLM_MODEL} absent de ${LOCAL_LLM_URL}/v1/models : vérifiez son identifiant"
ok "Serveur LLM joignable"

# --- Registre local -----------------------------------------------------------
# Registre sans TLS, réservé au poste (127.0.0.1). Le port 5001 évite le 5000 de
# macOS (récepteur AirPlay). Docker accepte le HTTP pour localhost.
if [[ "$(docker inspect -f '{{.State.Running}}' "${REGISTRY_NAME}" 2>/dev/null || true)" != "true" ]]; then
  if docker inspect "${REGISTRY_NAME}" >/dev/null 2>&1; then
    docker start "${REGISTRY_NAME}" >/dev/null
  else
    log "Registre local ${REGISTRY_NAME} (localhost:${REGISTRY_PORT})"
    docker run -d --restart=always --name "${REGISTRY_NAME}" \
      -p "127.0.0.1:${REGISTRY_PORT}:5000" "${REGISTRY_IMAGE}" >/dev/null
  fi
fi
for _ in $(seq 30); do
  curl -sf "http://localhost:${REGISTRY_PORT}/v2/" >/dev/null && break
  sleep 1
done
curl -sf "http://localhost:${REGISTRY_PORT}/v2/" >/dev/null \
  || die "registre injoignable sur localhost:${REGISTRY_PORT} (docker logs ${REGISTRY_NAME})"
ok "Registre prêt"

# --- Cluster, Substrate et AX ---------------------------------------------------
# Kubeconfig dédié : ~/.kube/config et son contexte courant ne changent pas.
mkdir -p "$(dirname "${LOCAL_KUBECONFIG}")"
export KUBECONFIG="${LOCAL_KUBECONFIG}"
install_ax_cli
install_kubectl_ate
log "Cluster local : ax local start (≈ 3 min au premier lancement)"
ax local start --name "${CLUSTER}" --workers 3
chmod 600 "${LOCAL_KUBECONFIG}"

# atelet joint le registre par son nom, sur le réseau Docker du cluster.
if ! docker inspect -f '{{json .NetworkSettings.Networks}}' "${REGISTRY_NAME}" | grep -q '"kind"'; then
  docker network connect kind "${REGISTRY_NAME}"
fi

# --- Adresse du LLM vue depuis le cluster ----------------------------------------
# Docker Desktop, OrbStack et Colima donnent au poste le nom host.docker.internal.
# Sous Linux, c'est la passerelle du réseau Docker « kind » : le serveur LLM doit
# alors écouter sur cette adresse (ou sur 0.0.0.0), pas seulement sur 127.0.0.1.
if [[ -z "${LOCAL_LLM_HOST:-}" ]]; then
  if [[ "$(uname -s)" == "Darwin" ]]; then
    LOCAL_LLM_HOST=host.docker.internal
  else
    LOCAL_LLM_HOST="$(docker network inspect kind -f '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' | grep -m1 -E '^[0-9.]+$' || true)"
    [[ -n "${LOCAL_LLM_HOST}" ]] || die "passerelle du réseau Docker « kind » introuvable : précisez LOCAL_LLM_HOST"
  fi
fi
LLM_API_BASE="$(sed -E "s#^(https?://)(localhost|127\.0\.0\.1|\[::1\])#\1${LOCAL_LLM_HOST}#" <<<"${LOCAL_LLM_URL}")/v1"
docker exec "${NODE}" curl -sf --max-time 10 -o /dev/null ${auth[@]+"${auth[@]}"} "${LLM_API_BASE}/models" \
  || warn "le cluster ne joint pas le LLM sur ${LLM_API_BASE} : le serveur doit accepter les connexions venant de Docker (sinon, relancez avec LOCAL_LLM_HOST=<adresse du poste>)"

# --- workshop.env -------------------------------------------------------------
case "$(docker version -f '{{.Server.Arch}}')" in
  arm64) AGENT_IMAGE_PLATFORM=linux/arm64 ;;
  *) AGENT_IMAGE_PLATFORM=linux/amd64 ;;
esac

log "Écriture de ${WORKSHOP_ENV}"
# Les valeurs variables sont échappées (printf %q) : le fichier est sourcé par
# les scripts et par le shell du participant, et un jeton peut contenir ", $ ou `.
q() { printf '%q' "$1"; }
(umask 077 && cat > "${WORKSHOP_ENV}") <<EOF_ENV
# Généré par local/up.sh — NE PAS COMMITER : peut contenir un jeton LLM.
# Même contrat que terraform/workshop.env.tftpl, réduit à ce dont la variante
# locale a besoin. Usage : source demos/ax/workshop.env

# --- Cluster ---------------------------------------------------------------
export AX_CLOUD="local"
export CLUSTER_NAME=$(q "${CLUSTER}")
export KUBECONFIG=$(q "${LOCAL_KUBECONFIG}")
export PATH=$(q "${AX_BIN_DIR}"):"\${PATH}"
export WORKERS_NAMESPACE="ate-workers"

# --- Image des sandboxes -----------------------------------------------------
export AGENT_IMAGE_REPO="localhost:${REGISTRY_PORT}/ax-agent-runner"
export AGENT_IMAGE_PLATFORM="${AGENT_IMAGE_PLATFORM}"

# --- Snapshots des sandboxes : rustfs installé par ax local -------------------
# Identifiants de développement fixés par ax local, joignables dans le cluster
# seulement (utiles pour explorer le bucket à l'exercice 3).
export SNAPSHOT_LOCATION="gs://ate-snapshots"
export S3_REGION="us-east-1"
export S3_ACCESS_KEY_ID="rustfsadmin"
export S3_SECRET_ACCESS_KEY="rustfsadmin"

# --- LLM : serveur du poste, derrière la passerelle LiteLLM --------------------
export LOCAL_LLM_URL=$(q "${LOCAL_LLM_URL}")
export LOCAL_LLM_API_KEY=$(q "${LOCAL_LLM_API_KEY}")
export LLM_PROVIDER="local"
export LLM_MODEL=$(q "${LOCAL_LLM_MODEL}")
export LLM_API_BASE=$(q "${LLM_API_BASE}")
# LiteLLM exige une clé : valeur factice si le serveur n'en demande pas.
export LLM_API_KEY=$(q "${LOCAL_LLM_API_KEY:-sans-cle}")
export LLM_API_VERSION=""
export LLM_AWS_REGION=""
export LLM_VERTEX_PROJECT=""
export LLM_VERTEX_LOCATION=""
export LLM_SERVICE_ACCOUNT_ANNOTATION=""
EOF_ENV

ok "Environnement local prêt (cluster ${CLUSTER}, registre localhost:${REGISTRY_PORT}, LLM ${LLM_API_BASE})"
ax local status --name "${CLUSTER}"
echo "Chargez l'environnement : source workshop.env"
