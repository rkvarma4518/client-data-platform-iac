#!/usr/bin/env bash

# Creates a temporary Azure Databricks workspace. Delete it manually when finished (see end of output).
#
# chmod +x create-databricks-workspace.sh
# ./create-databricks-workspace.sh \
#   --name            myorg-dbx-dev \
#   --resource-group  azure-devops \
#   --location        eastus \
#   [--sku            premium]      # premium (default) | trial | standard

set -euo pipefail

# ─── Input ────────────────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 --name <workspace-name> --resource-group <rg> --location <region> [--sku premium|trial|standard]"
  exit 1
}

SKU="premium"

while [[ $# -gt 0 ]]; do
  case $1 in
    --name)            WORKSPACE_NAME=$2;  shift 2 ;;
    --resource-group)  RESOURCE_GROUP=$2;  shift 2 ;;
    --location)        LOCATION=$2;        shift 2 ;;
    --sku)             SKU=$2;             shift 2 ;;
    *) echo "Unknown argument: $1"; usage ;;
  esac
done

[[ -z "${WORKSPACE_NAME:-}" ]] && { echo "Missing --name";           usage; }
[[ -z "${RESOURCE_GROUP:-}" ]] && { echo "Missing --resource-group"; usage; }
[[ -z "${LOCATION:-}"       ]] && { echo "Missing --location";       usage; }

# Unity Catalog, service principals and access connectors need premium (trial is premium for 14 days)
if [[ "$SKU" == "standard" ]]; then
  echo "WARNING: the standard SKU has no Unity Catalog. This project needs premium or trial."
fi

# ─── Resolve subscription ─────────────────────────────────────────────────────
SUBSCRIPTION_ID=$(az account show --query id -o tsv)
SUBSCRIPTION_NAME=$(az account show --query name -o tsv)

echo ""
echo "Subscription  : $SUBSCRIPTION_NAME ($SUBSCRIPTION_ID)"
echo "Resource group: $RESOURCE_GROUP"
echo "Workspace     : $WORKSPACE_NAME ($SKU, $LOCATION)"
echo ""

# ─── Prerequisites ────────────────────────────────────────────────────────────
echo "▶ Checking Azure CLI extension..."
if az extension show --name databricks -o none 2>/dev/null; then
  echo "  Already installed, skipping."
else
  az extension add --name databricks -y -o none
  echo "  ✓ Installed databricks extension"
fi

echo ""
echo "▶ Checking resource providers..."
for NS in Microsoft.Databricks Microsoft.Compute Microsoft.Storage Microsoft.Network; do
  STATE=$(az provider show --namespace "$NS" --query registrationState -o tsv 2>/dev/null || true)
  if [[ "$STATE" == "Registered" ]]; then
    echo "  Already registered, skipping: $NS"
  else
    az provider register --namespace "$NS" --wait -o none
    echo "  ✓ Registered: $NS"
  fi
done

# ─── Resource Group ───────────────────────────────────────────────────────────
echo ""
echo "▶ Checking resource group..."

if [[ "$(az group exists --name "$RESOURCE_GROUP")" == "true" ]]; then
  echo "  Already exists, skipping create."
else
  az group create --name "$RESOURCE_GROUP" --location "$LOCATION" -o none
  echo "  ✓ Created: $RESOURCE_GROUP"
fi

# ─── Databricks Workspace ─────────────────────────────────────────────────────
echo ""
echo "▶ Checking Databricks workspace..."

EXISTING_WS=$(az databricks workspace show \
  --name "$WORKSPACE_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query id -o tsv 2>/dev/null || true)

if [[ -n "$EXISTING_WS" ]]; then
  echo "  Already exists, skipping create."
else
  echo "  Creating (this takes a few minutes)..."
  az databricks workspace create \
    --name "$WORKSPACE_NAME" \
    --resource-group "$RESOURCE_GROUP" \
    --location "$LOCATION" \
    --sku "$SKU" \
    --tags purpose=temporary-test \
    -o none
  echo "  ✓ Created: $WORKSPACE_NAME"
fi

WORKSPACE_URL=$(az databricks workspace show \
  --name "$WORKSPACE_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query workspaceUrl -o tsv)
MANAGED_RG=$(az databricks workspace show \
  --name "$WORKSPACE_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query managedResourceGroupId -o tsv)

# ─── Summary ─────────────────────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════════"
echo " Done! Use these values:"
echo "═══════════════════════════════════════════════"
echo " Workspace             = $WORKSPACE_NAME"
echo " DATABRICKS_HOST       = https://${WORKSPACE_URL}"
echo " Managed resource group= $MANAGED_RG"
echo "═══════════════════════════════════════════════"
echo ""
echo "Next: open https://accounts.azuredatabricks.net, add your Entra app as a service principal,"
echo "and grant the metastore privileges."
echo ""
echo "To delete later (manual):"
echo "  az databricks workspace delete --name $WORKSPACE_NAME --resource-group $RESOURCE_GROUP --yes"
