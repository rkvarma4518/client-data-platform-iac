#!/usr/bin/env bash
#
# Preview (and validate) the name of every resource this project creates.
# Nothing is deployed - it only reads:
#   infra/naming.json       -> the name formats      (edit THIS to change a convention)
#   environment variables   -> see scripts/build-params.sh
#
# Usage:
#   chmod +x scripts/names.sh
#   ./scripts/names.sh                 # use the environment variables
#   ./scripts/names.sh --env prod      # preview another environment
#   ./scripts/names.sh --tsv           # machine-readable (used by scripts/preflight.sh), no validation
#
# Exit code is 1 if any generated name breaks an Azure/Databricks naming rule,
# so the deploy workflow uses it as a pre-flight check.
#
# NOTE: the rendering rules below are the same ones used in infra/modules/client.bicep.
# If you change a rule, change it in both places.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMING="$HERE/../infra/naming.json"

ENV_OVERRIDE=""
TSV=0
while [[ $# -gt 0 ]]; do
  case $1 in
    --env) ENV_OVERRIDE=$2; shift 2 ;;
    --tsv) TSV=1; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

# ─── read inputs ──────────────────────────────────────────────────────────────
template() {   # template <key>  -> format string from naming.json
  jq -r --arg k "$1" '.[$k]' "$NAMING"
}

[[ -n "$ENV_OVERRIDE" ]] && export ENVIRONMENT="$ENV_OVERRIDE"
JSON="$(bash "$HERE/build-params.sh")"           # built from environment variables
param() { jq -r ".parameters.$1" <<< "$JSON"; }

ENV="$(param 'environment.value')"
COMMON="$(param 'commonName.value')"
CLIENTS="$(param 'clients.value[]')"
MAP="$(param 'containerSchemas.value | to_entries[] | "\(.key):\(.value)"')"
COMMON_MAP="$(param 'commonContainerSchemas.value | to_entries[] | "\(.key):\(.value)"')"
COMMON_NAMES="$(param 'commonNames.value | to_entries[] | "\(.key):\(.value)"')"

[[ -z "$CLIENTS" ]] && { echo "CLIENTS has no client names"; exit 1; }

# ─── rendering helpers (mirror client.bicep) ──────────────────────────────────
lower()  { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

render() {     # render <format> <client> [container]
  local t="$1"
  t="${t//\{client\}/$2}"
  t="${t//\{env\}/$ENV}"
  t="${t//\{container\}/${3:-}}"
  printf '%s' "$t"
}

to_storage_name() { lower "$1" | tr -d '_-'; }          # lowercase, no - or _
to_dbx_name()     { lower "$1" | tr '-' '_'; }          # lowercase, - -> _

# The common stack is rendered exactly like a client (its name fills {client}).
STACKS="$(lower "$COMMON")"$'\n'"$(printf '%s\n' $CLIENTS | tr '[:upper:]' '[:lower:]')"

COMMON_KEY="$(lower "$COMMON")"
is_common()  { [[ "$1" == "$COMMON_KEY" ]]; }
stack_map()  { if is_common "$1"; then printf '%s\n' "$COMMON_MAP"; else printf '%s\n' "$MAP"; fi; }
common_name() { printf '%s\n' "$COMMON_NAMES" | sed -n "s/^$1://p"; }   # explicit common name

# resource group of a client stack; "-" = common stack (stays in the deployment resource group)
rg_of()   { if is_common "$1"; then printf '%s' '-'; else render "$(template resourceGroup)" "$1"; fi; }

# names of one stack: the common stack uses its explicit names, clients use the naming.json formats
sa_of()   { if is_common "$1"; then common_name storageAccount; else to_storage_name "$(render "$(template storageAccount)" "$1")"; fi; }
uami_of() { if is_common "$1"; then common_name uami;            else render "$(template userAssignedIdentity)" "$1"; fi; }
ac_of()   { if is_common "$1"; then common_name accessConnector; else render "$(template accessConnector)" "$1"; fi; }

# ─── machine-readable mode:  stack <TAB> storage <TAB> uami <TAB> access connector <TAB> resource group <TAB> containers ──
if (( TSV )); then
  for c in $STACKS; do
    sa="$(sa_of "$c")"
    containers="$(stack_map "$c" | cut -d: -f1 | tr '[:upper:]' '[:lower:]' | tr '\n' ' ')"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$c" "${sa:0:24}" "$(uami_of "$c")" "$(ac_of "$c")" "$(rg_of "$c")" "${containers% }"
  done
  exit 0
fi

ERRORS=0
row() {        # row <label> <name> <regex> <max-length> [note]
  local label="$1" name="$2" regex="$3" max="$4" note="${5:-}" status="ok"
  if [[ ! "$name" =~ $regex ]] || (( ${#name} > max )); then
    status="INVALID (rule: $regex, max $max chars)"
    ERRORS=$((ERRORS + 1))
  fi
  printf '  %-22s %-34s %s%s\n' "$label" "$name" "$status" "${note:+  $note}"
}

# ─── print ────────────────────────────────────────────────────────────────────
echo
echo "Environment : $ENV"
echo "Common      : $(lower "$COMMON")"
echo "Clients     : $(echo $CLIENTS)"
echo "Clients' containers -> schemas : $(printf '%s\n' "$MAP" | sed 's/:/ -> /' | tr '\n' ' ')"
echo "Common containers -> schemas   : $(printf '%s\n' "$COMMON_MAP" | sed 's/:/ -> /' | tr '\n' ' ')"
echo "Formats     : $NAMING"

SA_NAMES=""
for c in $STACKS; do
  if is_common "$c"; then kind="common (shared)"; else kind="client"; fi

  sa_full="$(sa_of "$c")"
  sa="${sa_full:0:24}"
  uami="$(uami_of "$c")"
  ac="$(ac_of "$c")"
  cred="$(to_dbx_name "$(render "$(template storageCredential)" "$c")")"
  cat="$(to_dbx_name "$(render "$(template catalog)" "$c")")"

  echo
  echo "━━━ $kind: $c ━━━"
  echo "  [Azure]"
  if is_common "$c"; then
    echo "  Resource group         (the deployment resource group: AZURE_RESOURCE_GROUP)"
  else
    row "Resource group"     "$(rg_of "$c")" '^[A-Za-z0-9._()-]*[A-Za-z0-9_()-]$' 90
  fi
  if (( ${#sa_full} > 24 )); then
    row "Storage account"    "$sa_full" '^[a-z0-9]{3,24}$' 24 "(would be cut to 24 chars - shorten the client name or format)"
  else
    row "Storage account"    "$sa"      '^[a-z0-9]{3,24}$' 24
  fi
  row   "Managed identity"   "$uami"    '^[A-Za-z0-9][A-Za-z0-9_-]{2,127}$' 128
  row   "Access connector"   "$ac"      '^[A-Za-z0-9._()-]{3,64}$' 64
  echo "  [Databricks]"
  row   "Storage credential" "$cred"    '^[a-z][a-z0-9_]*$' 255
  row   "Catalog"            "$cat"     '^[a-z][a-z0-9_]*$' 255
  echo "  [Per container]   container -> schema | external location"
  while IFS=: read -r container schema; do
    k="$(lower "$container")"
    sch="$(to_dbx_name "$schema")"
    el="$(to_dbx_name "$(render "$(template externalLocation)" "$c" "$k")")"
    row "Container"          "$k"   '^[a-z0-9]([a-z0-9]|-[a-z0-9])*$' 63
    row "  Schema"           "$sch" '^[a-z][a-z0-9_]*$' 255 "-> $cat.$sch"
    row "  External location" "$el" '^[a-z][a-z0-9_]*$' 255 "-> abfss://$k@$sa.dfs.core.windows.net/"
  done <<< "$(stack_map "$c")"
  SA_NAMES="$SA_NAMES$sa"$'\n'
done

# two stacks must never produce the same storage account name
# (this also catches a client that is named like the common stack)
DUPES="$(printf '%s' "$SA_NAMES" | sort | uniq -d)"
if [[ -n "$DUPES" ]]; then
  echo; echo "DUPLICATE storage account name(s): $DUPES  (is a client named like commonName '$COMMON'?)"; ERRORS=$((ERRORS + 1))
fi

# two containers must not point at the same schema (checked for the client map and the common map)
for m in "$MAP" "$COMMON_MAP"; do
  SCHEMA_DUPES="$(printf '%s\n' "$m" | cut -d: -f2 | tr '[:upper:]' '[:lower:]' | tr '-' '_' | sort | uniq -d)"
  if [[ -n "$SCHEMA_DUPES" ]]; then
    echo; echo "DUPLICATE schema name(s) in a container->schema map: $SCHEMA_DUPES"; ERRORS=$((ERRORS + 1))
  fi
done

echo
echo "Note: storage account names are globally unique across Azure - a name already"
echo "      taken by someone else will only fail at deploy time."
echo
if (( ERRORS > 0 )); then
  echo "✗ $ERRORS naming problem(s) found."; exit 1
fi
echo "✓ All names are valid."
