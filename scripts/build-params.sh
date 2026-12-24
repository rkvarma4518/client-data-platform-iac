#!/usr/bin/env bash
#
# Build the Bicep parameters file from environment variables (GitHub environment variables in CI).
#
# Usage:   scripts/build-params.sh [output-file]      (default: stdout; needs: jq)
#
# Required:
#   ENVIRONMENT               dev | prod ...
#   CLIENTS                   clienta,clientb
#   CONTAINER_SCHEMAS         log:log,bronze:bronze,silver:silver,final:gold   (container:schema)
#   COMMON_CONTAINER_SCHEMAS  same format, for the common stack
#   AZURE_LOCATION            e.g. centralus
# Optional (default):
#   COMMON_NAME (common)      SKU_NAME (Standard_LRS)
#   COMMON_STORAGE_ACCOUNT (stpicommon<env>)   COMMON_UAMI (common-uami-<env>)
#   COMMON_ACCESS_CONNECTOR (common-dbac-<env>)
#   EXISTING_RESOURCES ({})   written by scripts/preflight.sh

set -euo pipefail

missing=()
for v in ENVIRONMENT CLIENTS CONTAINER_SCHEMAS COMMON_CONTAINER_SCHEMAS AZURE_LOCATION; do
  [[ -n "${!v:-}" ]] || missing+=("$v")
done
if (( ${#missing[@]} )); then echo "Missing variable(s): ${missing[*]}" >&2; exit 1; fi

existing="${EXISTING_RESOURCES:-}"
[[ -n "$existing" ]] || existing='{}'

json="$(jq -n \
  --arg environment "$ENVIRONMENT" \
  --arg location "$AZURE_LOCATION" \
  --arg clients "$CLIENTS" \
  --arg containers "$CONTAINER_SCHEMAS" \
  --arg commonContainers "$COMMON_CONTAINER_SCHEMAS" \
  --arg commonName "${COMMON_NAME:-common}" \
  --arg sa "${COMMON_STORAGE_ACCOUNT:-stpicommon$ENVIRONMENT}" \
  --arg uami "${COMMON_UAMI:-common-uami-$ENVIRONMENT}" \
  --arg ac "${COMMON_ACCESS_CONNECTOR:-common-dbac-$ENVIRONMENT}" \
  --arg sku "${SKU_NAME:-Standard_LRS}" \
  --argjson existing "$existing" '
  def list: gsub("\\s"; "") | split(",") | map(select(length > 0));
  def pairs(name):
    list
    | map(split(":")
          | if length == 2 and all(.[]; length > 0) then {key: .[0], value: .[1]}
            else error("\(name): expected container:schema,container:schema") end)
    | if length == 0 then error("\(name) is empty") else from_entries end;
  {
    "$schema": "https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#",
    contentVersion: "1.0.0.0",
    parameters: ({
      environment: $environment,
      location: $location,
      clients: ($clients | list),
      containerSchemas: ($containers | pairs("CONTAINER_SCHEMAS")),
      commonName: $commonName,
      commonNames: {storageAccount: $sa, uami: $uami, accessConnector: $ac},
      commonContainerSchemas: ($commonContainers | pairs("COMMON_CONTAINER_SCHEMAS")),
      skuName: $sku,
      existing: $existing
    } | map_values({value: .}))
  }')"

if [[ -n "${1:-}" ]]; then printf '%s\n' "$json" > "$1"; else printf '%s\n' "$json"; fi
