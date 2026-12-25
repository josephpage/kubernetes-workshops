#!/usr/bin/env bash
# Exercice 5 de l'atelier : déploie la passerelle LLM (LiteLLM) configurée pour le
# fournisseur du cloud hôte (${LLM_PROVIDER}), voir platform/llm-gateway.
source "$(dirname "$0")/lib.sh"

require_cmd kubectl openssl perl
load_workshop_env
export LITELLM_IMAGE

config="${AX_DEMO_DIR}/platform/llm-gateway/config/${LLM_PROVIDER}.yaml"
[[ -f "${config}" ]] || die "fournisseur LLM inconnu : ${LLM_PROVIDER} (attendu : scaleway, aws, gcp, azure ou local)"

log "Passerelle LLM : ${LLM_PROVIDER} / ${LLM_MODEL}"
kubectl create namespace llm-gateway --dry-run=client -o yaml | kubectl apply -f -

# Clé d'accès à la passerelle, générée une fois. Le label autorise le fournisseur
# d'identifiants de Substrate à la lire (voir credential-namespace-policy.yaml).
if ! kubectl -n llm-gateway get secret llm-gateway-access >/dev/null 2>&1; then
  kubectl -n llm-gateway create secret generic llm-gateway-access --from-literal=api-key="sk-$(openssl rand -hex 24)"
fi
kubectl -n llm-gateway label secret llm-gateway-access ax.io/credential=true --overwrite

render "${AX_DEMO_DIR}/platform/llm-gateway/litellm.yaml" | kubectl apply -f -

# Identité de workload éventuelle (ex. clé=valeur fournie par terraform/<cloud>).
if [[ -n "${LLM_SERVICE_ACCOUNT_ANNOTATION}" ]]; then
  kubectl -n llm-gateway annotate serviceaccount litellm --overwrite "${LLM_SERVICE_ACCOUNT_ANNOTATION}"
fi

# Seules les valeurs non vides vont dans le Secret (sur AWS et GCP, aucune clé :
# l'identité de workload suffit).
args=()
[[ -n "${LLM_API_BASE}" ]] && args+=(--from-literal=LLM_API_BASE="${LLM_API_BASE}")
[[ -n "${LLM_API_KEY}" ]] && args+=(--from-literal=LLM_API_KEY="${LLM_API_KEY}")
kubectl -n llm-gateway create secret generic llm-gateway-credentials ${args[@]+"${args[@]}"} --dry-run=client -o yaml | kubectl apply -f -

render "${config}" > "${WORK_DIR}/litellm-config.yaml"
kubectl -n llm-gateway create configmap litellm-config --from-file=config.yaml="${WORK_DIR}/litellm-config.yaml" \
  --dry-run=client -o yaml | kubectl apply -f -

# Prise en compte d'une configuration modifiée lors d'un second passage.
kubectl -n llm-gateway rollout restart deployment/litellm
kubectl -n llm-gateway rollout status deployment/litellm --timeout=5m

# Le fournisseur d'identifiants ne lit sa politique qu'au démarrage.
log "Autorisation de l'atespace « default » à utiliser la clé d'accès"
kubectl apply --server-side --force-conflicts -f "${AX_DEMO_DIR}/platform/substrate/credential-namespace-policy.yaml"
kubectl -n ate-system rollout restart deployment/k8s-credential-provider
kubectl -n ate-system rollout status deployment/k8s-credential-provider --timeout=5m

ok "Passerelle LLM prête : http://litellm.llm-gateway.svc.cluster.local:4000/v1 (modèle « workshop-model »)"
