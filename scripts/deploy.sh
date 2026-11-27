#!/usr/bin/env bash
# Deploy one environment end to end: Terraform -> build/push image -> Helm.
#
# Usage: ./scripts/deploy.sh <dev|qa|stage|prod|dr>
# Prerequisites: az (logged in), terraform, docker, helm, kubectl, curl, jq.
#
# Env vars:
#   VAR_FILE           tfvars file (default: infra/terraform/environments/<env>.tfvars)
#   ALLOWED_IP_RANGES  JSON list of CIDRs for AKS API + ACR access (default: your public IP /32)
#   IMAGE_TAG          image tag (default: short git SHA, else "latest")
#   AUTO_APPROVE=yes   skip the terraform apply prompt (always on for dev and qa)
set -euo pipefail

ENV_NAME="${1:-}"
case "$ENV_NAME" in
  dev|qa|stage|prod|dr) ;;
  *) echo "Usage: $0 <dev|qa|stage|prod|dr>" >&2; exit 1 ;;
esac

cd "$(dirname "$0")/.."
export ARM_SUBSCRIPTION_ID="${ARM_SUBSCRIPTION_ID:-$(az account show --query id -o tsv)}"   # required by azurerm 4+/5
TF_DIR="infra/terraform"
VAR_FILE="${VAR_FILE:-environments/$ENV_NAME.tfvars}"   # relative to $TF_DIR; absolute paths also work
# A path that exists relative to where you ran the script is made absolute (terraform runs in $TF_DIR).
[[ -f "$VAR_FILE" ]] && VAR_FILE="$(cd "$(dirname "$VAR_FILE")" && pwd)/$(basename "$VAR_FILE")"
[[ -f "$VAR_FILE" || -f "$TF_DIR/$VAR_FILE" ]] || { echo "tfvars file not found: $VAR_FILE" >&2; exit 1; }
source scripts/backend.sh   # sets BACKEND_ARGS: Azure Storage if backend/<env>.hcl exists, else local
# -var wins over the file, so state, kube context and resource names always agree on the env.
TF_VARS=(-var-file="$VAR_FILE" -var="environment=$ENV_NAME")
KCTX="tessera-$ENV_NAME"
NS="support"   # must match the stack module default k8s_namespace (workload identity federated credential subject)
# Unique tag per build so nodes never reuse a stale cached image: git SHA when the tree is clean,
# otherwise SHA-or-"local" plus a timestamp (never the mutable "latest").
if [[ -z "${IMAGE_TAG:-}" ]]; then
  if git diff --quiet HEAD 2>/dev/null && [[ -z "$(git status --porcelain 2>/dev/null)" ]] && git rev-parse --short HEAD >/dev/null 2>&1; then
    IMAGE_TAG="$(git rev-parse --short HEAD)"
  else
    IMAGE_TAG="$(git rev-parse --short HEAD 2>/dev/null || echo local)-$(date +%Y%m%d%H%M%S)"
  fi
fi
TAG="$IMAGE_TAG"

if [[ -z "${ALLOWED_IP_RANGES:-}" ]]; then
  ALLOWED_IP_RANGES="[\"$(curl -fsS https://api.ipify.org)/32\"]"
fi
export TF_VAR_allowed_ip_ranges="$ALLOWED_IP_RANGES"

echo "==> Environment: $ENV_NAME | state: $STATE_DESC | image tag: $TAG | AKS API + ACR allowed from: $ALLOWED_IP_RANGES"

echo "==> 1/5 Terraform ($TF_DIR, $VAR_FILE)"
terraform -chdir="$TF_DIR" init -input=false -reconfigure "${BACKEND_ARGS[@]}"
if [[ "$ENV_NAME" == "dev" || "$ENV_NAME" == "qa" || "${AUTO_APPROVE:-}" == "yes" ]]; then
  terraform -chdir="$TF_DIR" apply -input=false -auto-approve "${TF_VARS[@]}"
else
  terraform -chdir="$TF_DIR" plan -input=false -out="tfplan-$ENV_NAME" "${TF_VARS[@]}"
  read -r -p "Apply this plan to '$ENV_NAME'? Type '$ENV_NAME' to continue: " ANSWER
  [[ "$ANSWER" == "$ENV_NAME" ]] || { echo "Aborted."; exit 1; }
  terraform -chdir="$TF_DIR" apply -input=false "tfplan-$ENV_NAME"
  rm -f "$TF_DIR/tfplan-$ENV_NAME"
fi

OUT=$(terraform -chdir="$TF_DIR" output -json stack)
o() { jq -r ".$1" <<<"$OUT"; }
ACR_SERVER=$(o acr_login_server); ACR_NAME=$(o acr_name)
AKS_NAME=$(o aks_cluster_name);  RG_NAME=$(o resource_group_name)

echo "==> 2/5 Cluster credentials (kube context: $KCTX)"
az aks get-credentials --resource-group "$RG_NAME" --name "$AKS_NAME" --context "$KCTX" --overwrite-existing

echo "==> 3/5 Build & push $ACR_SERVER/support-assistant:$TAG"
az acr login --name "$ACR_NAME"
docker build --platform linux/amd64 -t "$ACR_SERVER/support-assistant:$TAG" -f app/Dockerfile app
docker push "$ACR_SERVER/support-assistant:$TAG"

echo "==> 4/5 namespace '$NS' + helm upgrade --install (explicit --kube-context, no secrets: workload identity)"
kubectl --context "$KCTX" create namespace "$NS" --dry-run=client -o yaml | kubectl --context "$KCTX" apply -f -
kubectl --context "$KCTX" label namespace "$NS" \
  pod-security.kubernetes.io/enforce=baseline pod-security.kubernetes.io/warn=restricted --overwrite
VALUES_FILE=()
[[ -f "helm/tessera-support/values-$ENV_NAME.yaml" ]] && VALUES_FILE=(-f "helm/tessera-support/values-$ENV_NAME.yaml")
helm upgrade --install support-assistant helm/tessera-support \
  --kube-context "$KCTX" --namespace "$NS" ${VALUES_FILE[@]+"${VALUES_FILE[@]}"} \
  --set image.repository="$ACR_SERVER/support-assistant" \
  --set image.tag="$TAG" \
  --set-string env.AZURE_OPENAI_CHAT_DEPLOYMENT="$(o azure_openai_chat_deployment)" \
  --set-string env.AZURE_OPENAI_EMBEDDING_DEPLOYMENT="$(o azure_openai_embedding_deployment)" \
  --set-string azureOpenAI.endpoint="$(o azure_openai_endpoint)" \
  --set-string workloadIdentity.clientId="$(o app_identity_client_id)" \
  --set-string networkPolicy.privateEndpointCidr="$(o private_endpoint_subnet_cidr)"

echo "==> 5/5 Waiting for rollout"
kubectl --context "$KCTX" -n "$NS" rollout status deployment/support-assistant --timeout=240s

echo
echo "Deployed '$ENV_NAME'. Reach it with:"
echo "  kubectl --context $KCTX -n $NS port-forward svc/support-assistant 8080:80"
