#!/usr/bin/env bash
# Create the Azure Storage accounts that hold Terraform state, once, outside the stacks.
# Two tiers so non-prod credentials can never touch prod state:
#   nonprod: dev, qa, stage      prod: prod, dr
#
# Usage: ./scripts/bootstrap-state.sh            create (idempotent) and write backend/<env>.hcl
#        ./scripts/bootstrap-state.sh destroy    delete both state resource groups (clean up all envs first!)
#
# Env vars: STATE_LOCATION (default eastus2), STATE_REGION_ABBR (default eus2)
# Prerequisites: az logged in, with rights to create resource groups and role assignments.
set -euo pipefail

cd "$(dirname "$0")/.."
SUB_ID="$(az account show --query id -o tsv)"
STATE_LOCATION="${STATE_LOCATION:-eastus2}"
ABBR="${STATE_REGION_ABBR:-eus2}"
HASH="$(printf '%s' "$SUB_ID" | shasum | cut -c1-8)"
CONTAINER="tfstate"

# tier | storage account suffix | environments (CAF names: rg-<workload>-tfstate-<tier>-<region>-001, st<workload><suffix><hash>)
TIERS=("nonprod|np|dev qa stage" "prod|p|prod dr")

rg_name()  { echo "rg-tessera-tfstate-$1-$ABBR-001"; }
acct_name() { echo "sttessera$1$HASH"; }

if [[ "${1:-}" == "destroy" ]]; then
  read -r -p "Delete ALL Terraform state resource groups (nonprod and prod)? Type 'delete-state': " ANSWER
  [[ "$ANSWER" == "delete-state" ]] || { echo "Aborted."; exit 1; }
  for t in "${TIERS[@]}"; do
    az group delete --name "$(rg_name "${t%%|*}")" --yes --no-wait 2>/dev/null || true
  done
  az group delete --name rg-tessera-tfstate --yes --no-wait 2>/dev/null || true   # single-account layout used earlier, if present
  rm -f infra/terraform/backend/*.hcl infra/terraform/backend_override.tf
  echo "Deleting in the background."
  exit 0
fi

ME="$(az ad signed-in-user show --query id -o tsv)"
mkdir -p infra/terraform/backend

for entry in "${TIERS[@]}"; do
  IFS='|' read -r TIER SUFFIX ENVS <<<"$entry"
  RG="$(rg_name "$TIER")"; ACCT="$(acct_name "$SUFFIX")"
  echo "==> [$TIER] $RG / $ACCT ($STATE_LOCATION) for: $ENVS"
  az group create --name "$RG" --location "$STATE_LOCATION" \
    --tags project=tessera-support-assistant owner="${OWNER_TAG:-sre-team}" managed-by=script tier="$TIER" -o none

  if ! az storage account show --name "$ACCT" --resource-group "$RG" -o none 2>/dev/null; then
    az storage account create --name "$ACCT" --resource-group "$RG" --location "$STATE_LOCATION" \
      --sku Standard_GRS --kind StorageV2 --min-tls-version TLS1_2 \
      --allow-blob-public-access false --allow-shared-key-access false \
      --tags project=tessera-support-assistant managed-by=script tier="$TIER" -o none
  fi
  # Versioning and soft delete let you recover a bad or deleted state file.
  az storage account blob-service-properties update --account-name "$ACCT" --resource-group "$RG" \
    --enable-versioning true --enable-delete-retention true --delete-retention-days 30 \
    --enable-container-delete-retention true --container-delete-retention-days 30 -o none

  # Entra ID auth only (shared keys are off), so the signed-in user needs a data-plane role.
  # In a real team, grant prod's role to a small group or pipeline identity, not to everyone.
  SCOPE="/subscriptions/$SUB_ID/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/$ACCT"
  az role assignment create --assignee-object-id "$ME" --assignee-principal-type User \
    --role "Storage Blob Data Contributor" --scope "$SCOPE" -o none 2>/dev/null || true

  echo "    creating container (role assignments can take a few minutes to propagate)"
  for i in {1..20}; do
    az storage container create --name "$CONTAINER" --account-name "$ACCT" --auth-mode login -o none 2>/dev/null && break
    [[ $i -eq 20 ]] && { echo "Could not create the container in $ACCT. Check your role and retry." >&2; exit 1; }
    sleep 15
  done

  for e in $ENVS; do
    cat > "infra/terraform/backend/$e.hcl" <<HCL
resource_group_name  = "$RG"
storage_account_name = "$ACCT"
container_name       = "$CONTAINER"
key                  = "tessera-$e.tfstate"
use_azuread_auth     = true
HCL
  done
done
echo "Wrote infra/terraform/backend/{dev,qa,stage,prod,dr}.hcl. deploy.sh and cleanup.sh now use remote state."
echo "To go back to local state for an environment, delete its backend/<env>.hcl file."
