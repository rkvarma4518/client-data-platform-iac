#!/usr/bin/env bash
#
# Find out which Azure resources ALREADY EXIST, so the Bicep deployment reuses them
# instead of creating them (existing resources are not modified).
#
# The common stack is checked in <resource-group>, each client in its own group (naming.json).
# For every stack it checks:
#   storage account, user-assigned identity, access connector,
#   containers (inside an existing storage account), Blob Data Contributor role of the identity
#
# Usage:   scripts/preflight.sh <resource-group>        (needs: az logged in, jq)
# Output:  JSON on stdout (logs go to stderr), e.g.
#   { "clienta": { "storageAccount": true, "uami": true, "accessConnector": false,
#                  "blobRole": true, "containers": ["log","bronze"] }, "common": {...} }
# The deploy workflow puts this JSON in the EXISTING_RESOURCES env var, which
# scripts/build-params.sh reads. Without it (e.g. a local deploy) everything is created.
#
# Names come from `names.sh --tsv`, so they always match what Bicep deploys.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RG="${1:-${AZURE_RESOURCE_GROUP:-}}"
[[ -z "$RG" ]] && { echo "Usage: $0 <resource-group>" >&2; exit 1; }

BLOB_DATA_CONTRIBUTOR='ba92f5b4-2d11-453d-a403-e96b0029c9fe'

log() { echo "$@" >&2; }

# resource_exists <resource-type> <name>   -> exit 0 if it is in the resource group
resource_exists() {
  local n
  n="$(az resource list --resource-group "$RG" --resource-type "$1" --name "$2" --query 'length(@)' --output tsv)"
  [[ "$n" -gt 0 ]]
}

result='{}'

DEPLOY_RG="$RG"
# assigned first, so that a names.sh failure stops the script
stacks="$(bash "$HERE/names.sh" --tsv)"

while IFS=$'\t' read -r stack sa uami ac stack_rg containers; do
  RG="$stack_rg"
  [[ "$RG" == "-" ]] && RG="$DEPLOY_RG"
  log "── $stack  (resource group: $RG)"
  sa_exists=false; uami_exists=false; ac_exists=false; role_exists=false
  existing_containers=''

  # --- storage account ---
  if resource_exists Microsoft.Storage/storageAccounts "$sa"; then
    sa_exists=true
    log "   storage account   $sa : exists -> will be used as is"
    if [[ "$(az storage account show -g "$RG" -n "$sa" --query isHnsEnabled -o tsv)" != "true" ]]; then
      log "::warning::$sa exists but hierarchical namespace (ADLS Gen2) is OFF - Unity Catalog external locations will not work on it."
    fi
    # containers that are already there (management plane, so no storage keys / data-plane role needed)
    existing_containers="$(az storage container-rm list --storage-account "$sa" -g "$RG" --query '[].name' -o tsv | tr '\n' ' ')"
    log "   containers        already present: ${existing_containers:-none}"
  else
    if [[ "$(az storage account check-name --name "$sa" --query nameAvailable -o tsv)" != "true" ]]; then
      log "::error::Storage account name '$sa' is taken, but not in resource group '$RG' (storage names are global). If it is yours in another group, move it there or delete it; otherwise change the 'storageAccount' format in infra/naming.json."
      exit 1
    fi
    log "   storage account   $sa : will be created"
  fi

  # --- identity + access connector ---
  if resource_exists Microsoft.ManagedIdentity/userAssignedIdentities "$uami"; then
    uami_exists=true; log "   identity          $uami : exists -> will be used as is"
  else
    log "   identity          $uami : will be created"
  fi
  if resource_exists Microsoft.Databricks/accessConnectors "$ac"; then
    ac_exists=true; log "   access connector  $ac : exists -> will be used as is"
  else
    log "   access connector  $ac : will be created"
  fi

  # --- role: identity -> Blob Data Contributor on the storage account ---
  if [[ "$sa_exists" == true && "$uami_exists" == true ]]; then
    principal_id="$(az identity show -g "$RG" -n "$uami" --query principalId -o tsv)"
    sa_id="$(az storage account show -g "$RG" -n "$sa" --query id -o tsv)"
    n="$(az role assignment list --assignee-object-id "$principal_id" --scope "$sa_id" --role "$BLOB_DATA_CONTRIBUTOR" --query 'length(@)' -o tsv)"
    if [[ "$n" -gt 0 ]]; then
      role_exists=true; log "   role              Blob Data Contributor : exists -> not added again"
    else
      log "   role              Blob Data Contributor : will be added"
    fi
  fi

  result="$(jq -c \
    --arg stack "$stack" \
    --argjson sa "$sa_exists" --argjson uami "$uami_exists" \
    --argjson ac "$ac_exists" --argjson role "$role_exists" \
    --arg containers "$existing_containers" \
    '. + {($stack): {storageAccount: $sa, uami: $uami, accessConnector: $ac, blobRole: $role,
                     containers: ($containers | split(" ") | map(select(length > 0)))}}' <<< "$result")"
done <<< "$stacks"

jq . <<< "$result"
