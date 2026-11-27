#!/usr/bin/env bash
# Tear down one environment (Helm release, then all Azure resources).
# Usage: ./scripts/cleanup.sh <dev|qa|stage|prod|dr>
# stage, prod and dr require FORCE=yes.
set -euo pipefail

ENV_NAME="${1:-}"
case "$ENV_NAME" in
  dev|qa|stage|prod|dr) ;;
  *) echo "Usage: $0 <dev|qa|stage|prod|dr>" >&2; exit 1 ;;
esac
if [[ "$ENV_NAME" != "dev" && "$ENV_NAME" != "qa" && "${FORCE:-}" != "yes" ]]; then
  echo "Refusing to destroy '$ENV_NAME' without FORCE=yes." >&2; exit 1
fi

cd "$(dirname "$0")/.."
export ARM_SUBSCRIPTION_ID="${ARM_SUBSCRIPTION_ID:-$(az account show --query id -o tsv)}"   # required by azurerm 4+/5
TF_DIR="infra/terraform"
VAR_FILE="${VAR_FILE:-environments/$ENV_NAME.tfvars}"
[[ -f "$VAR_FILE" ]] && VAR_FILE="$(cd "$(dirname "$VAR_FILE")" && pwd)/$(basename "$VAR_FILE")"
source scripts/backend.sh   # sets BACKEND_ARGS: Azure Storage if backend/<env>.hcl exists, else local
TF_VARS=(-var-file="$VAR_FILE" -var="environment=$ENV_NAME")

echo "==> 1/2 helm uninstall (best effort; cluster may already be gone)"
helm uninstall support-assistant --namespace support --kube-context "tessera-$ENV_NAME" 2>/dev/null || true

echo "==> 2/2 terraform destroy ($TF_DIR)"
export TF_VAR_allowed_ip_ranges='["0.0.0.0/32"]'   # required variable; irrelevant for destroy
terraform -chdir="$TF_DIR" init -input=false -reconfigure "${BACKEND_ARGS[@]}"
if [[ "$ENV_NAME" == "dev" || "$ENV_NAME" == "qa" ]]; then
  terraform -chdir="$TF_DIR" destroy -input=false -auto-approve "${TF_VARS[@]}"
else
  terraform -chdir="$TF_DIR" destroy -input=false "${TF_VARS[@]}"
fi
echo "Done. Confirm the resource group is gone in the Azure Portal."
