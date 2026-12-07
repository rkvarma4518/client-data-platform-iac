#!/usr/bin/env bash
# Idempotent Unity Catalog setup for client storage accounts.
#
# For every storage account in RESOURCE_GROUP tagged client=<name> and environment=<ENV_NAME>:
#   1. ONE shared storage credential (single access connector + single user-assigned managed identity)
#   2. one external location per blob container
#   3. one catalog per storage account   (MANAGED LOCATION on the first container)
#   4. one schema per container          (MANAGED LOCATION on that container)
# Every object is looked up first and only created when missing. Re-running is safe.
#
# Required env vars: RESOURCE_GROUP NAME_PREFIX ENV_NAME DATABRICKS_HOST
# Auth (Databricks): DATABRICKS_CLIENT_ID + DATABRICKS_CLIENT_SECRET (service principal), or az login
# Optional:          DRY_RUN=true   (print what would be created, change nothing)
#                    CLIENT_FILTER  (only process this client)
# Requires: az CLI (logged in), databricks CLI (>= 0.230), jq

set -euo pipefail

: "${RESOURCE_GROUP:?}" "${NAME_PREFIX:?}" "${ENV_NAME:?}" "${DATABRICKS_HOST:?}"
DRY_RUN="${DRY_RUN:-false}"
CLIENT_FILTER="${CLIENT_FILTER:-}"
export DATABRICKS_HOST
# Auth: Databricks service principal (OAuth M2M) when DATABRICKS_CLIENT_ID/SECRET are set, else az login
if [[ -n "${DATABRICKS_CLIENT_ID:-}" && -n "${DATABRICKS_CLIENT_SECRET:-}" ]]; then
  export DATABRICKS_AUTH_TYPE="${DATABRICKS_AUTH_TYPE:-oauth-m2m}"
else
  export DATABRICKS_AUTH_TYPE="${DATABRICKS_AUTH_TYPE:-azure-cli}"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CREATED=0
SKIPPED=0

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

# Unity Catalog identifiers: lowercase letters, digits, underscores
sanitize() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' '_'; }

# exists <command...>  -> 0 = exists, 1 = not found, anything else aborts the script
exists() {
  local out
  if out="$("$@" 2>&1)"; then return 0; fi
  if grep -qiE 'does not exist|not_found|not found|RESOURCE_DOES_NOT_EXIST' <<<"$out"; then return 1; fi
  echo "ERROR running: $*" >&2
  echo "$out" >&2
  exit 2
}

# create <description> <command...>
create() {
  local what="$1"; shift
  if [[ "$DRY_RUN" == "true" ]]; then
    log "  [dry-run] would create $what"
  else
    "$@" >/dev/null
    log "  created $what"
  fi
  CREATED=$((CREATED + 1))
}

ensure_storage_credential() { # name connector_id identity_id
  if exists databricks storage-credentials get "$1"; then
    log "  skip storage credential $1 (exists)"; SKIPPED=$((SKIPPED + 1))
  else
    create "storage credential $1" databricks storage-credentials create --json \
      "{\"name\":\"$1\",\"azure_managed_identity\":{\"access_connector_id\":\"$2\",\"managed_identity_id\":\"$3\"}}"
  fi
}

ensure_external_location() { # name url credential
  if exists databricks external-locations get "$1"; then
    local current
    current="$(databricks external-locations get "$1" -o json | jq -r '.credential_name // ""')"
    if [[ "$current" != "$3" ]]; then
      # migrate locations created earlier with a per-client credential to the shared one
      if [[ "$DRY_RUN" == "true" ]]; then
        log "  [dry-run] would repoint external location $1 from '$current' to '$3'"
      elif databricks external-locations update "$1" --json "{\"credential_name\":\"$3\"}" >/dev/null; then
        log "  repointed external location $1 to credential $3"
      else
        log "  WARNING: could not repoint external location $1 to $3 (left unchanged)"
      fi
    else
      log "  skip external location $1 (exists)"
    fi
    SKIPPED=$((SKIPPED + 1))
  else
    create "external location $1 -> $2" databricks external-locations create --json \
      "{\"name\":\"$1\",\"url\":\"$2\",\"credential_name\":\"$3\"}"
  fi
}

ensure_catalog() { # name storage_root
  if exists databricks catalogs get "$1"; then
    log "  skip catalog $1 (exists)"; SKIPPED=$((SKIPPED + 1))
  else
    create "catalog $1 (managed location $2)" databricks catalogs create --json \
      "{\"name\":\"$1\",\"storage_root\":\"$2\"}"
  fi
}

ensure_schema() { # catalog schema storage_root
  if exists databricks schemas get "$1.$2"; then
    log "  skip schema $1.$2 (exists)"; SKIPPED=$((SKIPPED + 1))
  else
    create "schema $1.$2 (managed location $3)" databricks schemas create --json \
      "{\"name\":\"$2\",\"catalog_name\":\"$1\",\"storage_root\":\"$3\"}"
  fi
}

# ---------------------------------------------------------------- discovery
log "Discovering storage accounts in $RESOURCE_GROUP (environment=$ENV_NAME)"
ACCOUNTS="$(az storage account list -g "$RESOURCE_GROUP" \
  --query "[?tags.client!=null && tags.environment=='$ENV_NAME'].[name,tags.client]" -o tsv)"

if [[ -z "$ACCOUNTS" ]]; then
  log "No tagged storage accounts found. Nothing to do."
  exit 0
fi

# ---- shared identity / connector / credential (created once for all clients)
# shellcheck disable=SC1091
source "$SCRIPT_DIR/names.sh" "$NAME_PREFIX" "shared" "$ENV_NAME"
CONNECTOR_ID="$(az resource show -g "$RESOURCE_GROUP" \
  --resource-type Microsoft.Databricks/accessConnectors -n "$ACCESS_CONNECTOR_NAME" --query id -o tsv)"
IDENTITY_ID="$(az identity show -g "$RESOURCE_GROUP" -n "$IDENTITY_NAME" --query id -o tsv)"
CREDENTIAL="$(sanitize "${NAME_PREFIX}_cred_${ENV_NAME}")"
log "Shared identity: $IDENTITY_NAME  connector: $ACCESS_CONNECTOR_NAME  credential: $CREDENTIAL"
ensure_storage_credential "$CREDENTIAL" "$CONNECTOR_ID" "$IDENTITY_ID"

while IFS=$'\t' read -r STORAGE CLIENT; do
  [[ -z "$STORAGE" ]] && continue
  if [[ -n "$CLIENT_FILTER" && "$CLIENT" != "$CLIENT_FILTER" ]]; then continue; fi

  log "=== client: $CLIENT  storage: $STORAGE"

  CATALOG="$(sanitize "${NAME_PREFIX}_${CLIENT}_${ENV_NAME}")"

  # management-plane listing, so no blob data-plane permission is needed
  CONTAINERS="$(az storage container-rm list --storage-account "$STORAGE" -g "$RESOURCE_GROUP" \
    --query "[].name" -o tsv | sort)"
  if [[ -z "$CONTAINERS" ]]; then
    log "  no containers in $STORAGE, skipping"; continue
  fi

  # external location per container
  while read -r CONTAINER; do
    SCHEMA="$(sanitize "$CONTAINER")"
    ensure_external_location "${SCHEMA}_loc" "abfss://${CONTAINER}@${STORAGE}.dfs.core.windows.net/" "$CREDENTIAL"
  done <<<"$CONTAINERS"

  # catalog (managed location on the first container)
  ROOT_CONTAINER="$(head -n1 <<<"$CONTAINERS")"
  ensure_catalog "$CATALOG" "abfss://${ROOT_CONTAINER}@${STORAGE}.dfs.core.windows.net/__catalog__"

  # schema per container
  while read -r CONTAINER; do
    SCHEMA="$(sanitize "$CONTAINER")"
    ensure_schema "$CATALOG" "$SCHEMA" "abfss://${CONTAINER}@${STORAGE}.dfs.core.windows.net/schemas/${SCHEMA}"
  done <<<"$CONTAINERS"
done <<<"$ACCOUNTS"

log "Done. created=$CREATED skipped=$SKIPPED dry_run=$DRY_RUN"
