#!/usr/bin/env bash
#
# Preview (and validate) the name of every resource this project creates.
# Nothing is deployed - it only reads:
#   infra/naming.json       -> the name formats      (edit THIS to change a convention)
#   infra/main.bicepparam   -> environment, clients, containers
#
# Usage:
#   chmod +x scripts/names.sh
#   ./scripts/names.sh                 # use values from main.bicepparam
#   ./scripts/names.sh --env prod      # preview another environment
#
# Exit code is 1 if any generated name breaks an Azure/Databricks naming rule,
# so the deploy workflow uses it as a pre-flight check.
#
# NOTE: the rendering rules below are the same ones used in infra/modules/client.bicep.
# If you change a rule, change it in both places.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMING="$HERE/../infra/naming.json"
PARAMS="$HERE/../infra/main.bicepparam"

ENV_OVERRIDE=""
while [[ $# -gt 0 ]]; do
  case $1 in
    --env) ENV_OVERRIDE=$2; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

# ─── read inputs ──────────────────────────────────────────────────────────────
template() {   # template <key>  -> format string from naming.json
  sed -n "s/^[[:space:]]*\"$1\"[[:space:]]*:[[:space:]]*\"\(.*\)\"[[:space:]]*,\{0,1\}[[:space:]]*\$/\1/p" "$NAMING"
}

read_list() {  # read_list <param>  -> one value per line
  awk -v name="$1" '
    $0 ~ "^[[:space:]]*param[[:space:]]+" name "[[:space:]]*=[[:space:]]*\\[" { inlist=1; next }
    inlist && /\]/ { inlist=0 }
    inlist { print }
  ' "$PARAMS" | sed -e 's#//.*##' -e "s/['\"[:space:]]//g" | grep -v '^$' || true
}

ENV="${ENV_OVERRIDE:-$(sed -n "s/^param environment[[:space:]]*=[[:space:]]*'\([^']*\)'.*/\1/p" "$PARAMS")}"
CLIENTS="$(read_list clients)"
CONTAINERS="$(read_list containers)"

[[ -z "$ENV"        ]] && { echo "Could not read 'environment' from $PARAMS"; exit 1; }
[[ -z "$CLIENTS"    ]] && { echo "Could not read 'clients' from $PARAMS";     exit 1; }
[[ -z "$CONTAINERS" ]] && { echo "Could not read 'containers' from $PARAMS";  exit 1; }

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
echo "Clients     : $(echo $CLIENTS)"
echo "Containers  : $(echo $CONTAINERS)"
echo "Formats     : $NAMING"

SA_NAMES=""
for client in $CLIENTS; do
  c="$(lower "$client")"

  sa_full="$(to_storage_name "$(render "$(template storageAccount)" "$c")")"
  sa="${sa_full:0:24}"
  uami="$(render "$(template userAssignedIdentity)" "$c")"
  ac="$(render "$(template accessConnector)" "$c")"
  cred="$(to_dbx_name "$(render "$(template storageCredential)" "$c")")"
  cat="$(to_dbx_name "$(render "$(template catalog)" "$c")")"

  echo
  echo "━━━ client: $c ━━━"
  echo "  [Azure]"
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
  for container in $CONTAINERS; do
    k="$(lower "$container")"
    sch="$(to_dbx_name "$(render "$(template schema)" "$c" "$k")")"
    el="$(to_dbx_name "$(render "$(template externalLocation)" "$c" "$k")")"
    row "Container"          "$k"   '^[a-z0-9]([a-z0-9]|-[a-z0-9])*$' 63
    row "  Schema"           "$sch" '^[a-z][a-z0-9_]*$' 255 "-> $cat.$sch"
    row "  External location" "$el" '^[a-z][a-z0-9_]*$' 255 "-> abfss://$k@$sa.dfs.core.windows.net/"
  done
  SA_NAMES="$SA_NAMES$sa"$'\n'
done

# two clients must never produce the same storage account name
DUPES="$(printf '%s' "$SA_NAMES" | sort | uniq -d)"
if [[ -n "$DUPES" ]]; then
  echo; echo "DUPLICATE storage account name(s): $DUPES"; ERRORS=$((ERRORS + 1))
fi

echo
echo "Note: storage account names are globally unique across Azure - a name already"
echo "      taken by someone else will only fail at deploy time."
echo
if (( ERRORS > 0 )); then
  echo "✗ $ERRORS naming problem(s) found."; exit 1
fi
echo "✓ All names are valid."
