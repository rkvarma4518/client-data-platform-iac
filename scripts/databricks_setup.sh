#!/usr/bin/env bash
# Idempotent Unity Catalog setup for client storage accounts.
#
# For every storage account in RESOURCE_GROUP tagged client=<name> and environment=<ENV_NAME>:
#   1. storage credential  (Databricks access connector, system-assigned identity)
#   2. one external location per blob container
#   3. one catalog per storage account   (MANAGED LOCATION on the first container)
#   4. one schema per container          (MANAGED LOCATION on that container)
# Every object is looked up first and only created when missing. Re-running is safe.
#
# Required env vars: RESOURCE_GROUP NAME_PREFIX ENV_NAME DATABRICKS_HOST
# Auth (Databricks): DATABRICKS_CLIENT_ID + DATABRICKS_CLIENT_SECRET (service principal), or az login
# Optional:          DRY_RUN=true   (print what would be created, change nothing)
#                    CLIENT_FILTER  (only process this client)
# Requires: az CLI (logged in), databricks CLI (>= 0.230)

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

ensure_storage_credential() { # name connector_id
  if exists databricks storage-credentials get "$1"; then
    log "  skip storage credential $1 (exists)"; SKIPPED=$((SKIPPED + 1))
    # Warn when an old credential points at a different connector (e.g. created before the identity change)
    if ! databricks storage-credentials get "$1" 2>/dev/null | grep -qiF "$2"; then
      log "  WARNING: credential $1 does not reference access connector $2"
      log "           delete it and re-run:  databricks storage-credentials delete $1 --force"
    fi
  else
    create "storage credential $1" databricks storage-credentials create --json \
      "{\"name\":\"$1\",\"azure_managed_identity\":{\"access_connector_id\":\"$2\"}}"
  fi
}

ensure_external_location() { # name url credential
  if exists databricks external-locations get "$1"; then
    log "  skip external location $1 (exists)"; SKIPPED=$((SKIPPED + 1))
    return 0
  fi
  if [[ "$DRY_RUN" == "true" ]]; then
    log "  [dry-run] would create external location $1 -> $2"; CREATED=$((CREATED + 1)); return 0
  fi
  # A role assignment made moments ago can take a few minutes to take effect in Azure,
  # so retry on permission errors before giving up.
  local attempt out max=10
  for ((attempt = 1; attempt <= max; attempt++)); do
    if out="$(databricks external-locations create --json \
        "{\"name\":\"$1\",\"url\":\"$2\",\"credential_name\":\"$3\"}" 2>&1)"; then
      log "  created external location $1 -> $2"; CREATED=$((CREATED + 1)); return 0
    fi
    if grep -qiE 'authorization|permission|forbidden|403|not authorized|AuthorizationFailure' <<<"$out" && (( attempt < max )); then
      log "  access to $2 not ready yet (role assignment still propagating), retry $attempt/$((max - 1)) in ${RETRY_WAIT:-30}s"
      sleep "${RETRY_WAIT:-30}"
      continue
    fi
    echo "ERROR creating external location $1:" >&2
    echo "$out" >&2
    exit 2
  done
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

while IFS=$'\t' read -r STORAGE CLIENT; do
  [[ -z "$STORAGE" ]] && continue
  if [[ -n "$CLIENT_FILTER" && "$CLIENT" != "$CLIENT_FILTER" ]]; then continue; fi

  log "=== client: $CLIENT  storage: $STORAGE"

  # same naming rules as the Bicep module (ACCESS_CONNECTOR_NAME, ...)
  # shellcheck disable=SC1091
  source "$SCRIPT_DIR/names.sh" "$NAME_PREFIX" "$CLIENT" "$ENV_NAME"

  CONNECTOR_ID="$(az resource show -g "$RESOURCE_GROUP" \
    --resource-type Microsoft.Databricks/accessConnectors -n "$ACCESS_CONNECTOR_NAME" --query id -o tsv)"

  CATALOG="$(sanitize "${NAME_PREFIX}_${CLIENT}_${ENV_NAME}")"
  CREDENTIAL="$(sanitize "${NAME_PREFIX}_${CLIENT}_cred_${ENV_NAME}")"

  # management-plane listing, so no blob data-plane permission is needed
  CONTAINERS="$(az storage container-rm list --storage-account "$STORAGE" -g "$RESOURCE_GROUP" \
    --query "[].name" -o tsv | sort)"
  if [[ -z "$CONTAINERS" ]]; then
    log "  no containers in $STORAGE, skipping"; continue
  fi

  # 1. storage credential
  ensure_storage_credential "$CREDENTIAL" "$CONNECTOR_ID"

  # 2. external location per container
  while read -r CONTAINER; do
    SCHEMA="$(sanitize "$CONTAINER")"
    ensure_external_location "${SCHEMA}_loc" "abfss://${CONTAINER}@${STORAGE}.dfs.core.windows.net/" "$CREDENTIAL"
  done <<<"$CONTAINERS"

  # 3. catalog (managed location on the first container)
  ROOT_CONTAINER="$(head -n1 <<<"$CONTAINERS")"
  ensure_catalog "$CATALOG" "abfss://${ROOT_CONTAINER}@${STORAGE}.dfs.core.windows.net/__catalog__"

  # 4. schema per container
  while read -r CONTAINER; do
    SCHEMA="$(sanitize "$CONTAINER")"
    ensure_schema "$CATALOG" "$SCHEMA" "abfss://${CONTAINER}@${STORAGE}.dfs.core.windows.net/schemas/${SCHEMA}"
  done <<<"$CONTAINERS"
done <<<"$ACCOUNTS"

log "Done. created=$CREATED skipped=$SKIPPED dry_run=$DRY_RUN"
