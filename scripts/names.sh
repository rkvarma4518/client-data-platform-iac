#!/usr/bin/env bash
# Builds resource names using the same rules as infra/main.bicep and infra/modules/client.bicep
#
# Usage:
#   ./scripts/names.sh <name_prefix> <client_name> <env>
#   source ./scripts/names.sh myorg clienta dev   # exports the variables below
#
# Variables set: IDENTITY_NAME, ACCESS_CONNECTOR_NAME, STORAGE_ACCOUNT_NAME, CONTAINER_NAME

set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: $0 <name_prefix> <client_name> <env>" >&2
  return 1 2>/dev/null || exit 1
fi

NAME_PREFIX="$1"
CLIENT_NAME="$2"
ENV_NAME="$3"

# var identityName = '${namePrefix}_uami_${env}'   (ONE shared identity, see infra/main.bicep)
IDENTITY_NAME="${NAME_PREFIX}_uami_${ENV_NAME}"

# var accessConnectorName = '${namePrefix}_dbac_${env}'   (ONE shared connector, see infra/main.bicep)
ACCESS_CONNECTOR_NAME="${NAME_PREFIX}_dbac_${ENV_NAME}"

# var storageAccountName = take(toLower(replace(replace('${namePrefix}${clientName}st${env}', '_', ''), '-', '')), 24)
STORAGE_ACCOUNT_NAME="$(printf '%s' "${NAME_PREFIX}${CLIENT_NAME}st${ENV_NAME}" \
  | tr -d '_-' | tr '[:upper:]' '[:lower:]' | cut -c1-24)"

# var containerName = toLower(replace('${namePrefix}_${clientName}_container_${env}', '_', '-'))
CONTAINER_NAME="$(printf '%s' "${NAME_PREFIX}_${CLIENT_NAME}_container_${ENV_NAME}" \
  | tr '_' '-' | tr '[:upper:]' '[:lower:]')"

export IDENTITY_NAME ACCESS_CONNECTOR_NAME STORAGE_ACCOUNT_NAME CONTAINER_NAME

# When executed (not sourced), print the values; also write to GitHub step outputs if available
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  echo "IDENTITY_NAME=${IDENTITY_NAME}"
  echo "ACCESS_CONNECTOR_NAME=${ACCESS_CONNECTOR_NAME}"
  echo "STORAGE_ACCOUNT_NAME=${STORAGE_ACCOUNT_NAME}"
  echo "CONTAINER_NAME=${CONTAINER_NAME}"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
      echo "identity_name=${IDENTITY_NAME}"
      echo "access_connector_name=${ACCESS_CONNECTOR_NAME}"
      echo "storage_account_name=${STORAGE_ACCOUNT_NAME}"
      echo "container_name=${CONTAINER_NAME}"
    } >> "$GITHUB_OUTPUT"
  fi
fi
