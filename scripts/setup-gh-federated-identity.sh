#!/usr/bin/env bash

# chmod +x scripts/setup-gh-federated-identity.sh
# ./scripts/setup-gh-federated-identity.sh \
#   --app-name        sandbox-sp4 \
#   --resource-group  azure-devops \
#   --gh-org          rkvarma4518 \
#   --gh-repo         client-data-platform-iac \
#   --gh-env          dev \
#   --github-org-id   "84662844" \
#   --github-repo-id  "1485939588"

set -euo pipefail

# ─── Input ────────────────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 --app-name <name> --resource-group <rg> \\"
  echo "          --gh-org <org> --gh-repo <repo> --gh-env <env> \\"
  echo "          [--github-org-id <id>] [--github-repo-id <id>]"
  exit 1
}

GITHUB_ORG_ID=""
GITHUB_REPO_ID=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --app-name)            APP_NAME=$2;           shift 2 ;;
    --resource-group)      RESOURCE_GROUP=$2;     shift 2 ;;
    --gh-org)              GH_ORG=$2;             shift 2 ;;
    --gh-repo)             GH_REPO=$2;            shift 2 ;;
    --gh-env)              GH_ENV=$2;             shift 2 ;;
    --github-org-id)       GITHUB_ORG_ID=$2;      shift 2 ;;
    --github-repo-id)      GITHUB_REPO_ID=$2;     shift 2 ;;
    *) echo "Unknown argument: $1"; usage ;;
  esac
done

[[ -z "${APP_NAME:-}"           ]] && { echo "Missing --app-name";           usage; }
[[ -z "${RESOURCE_GROUP:-}"     ]] && { echo "Missing --resource-group";     usage; }
[[ -z "${GH_ORG:-}"             ]] && { echo "Missing --gh-org";             usage; }
[[ -z "${GH_REPO:-}"            ]] && { echo "Missing --gh-repo";            usage; }
[[ -z "${GH_ENV:-}"             ]] && { echo "Missing --gh-env";             usage; }


# ─── Resolve subscription ─────────────────────────────────────────────────────
SUBSCRIPTION_ID=$(az account show --query id -o tsv)
SUBSCRIPTION_NAME=$(az account show --query name -o tsv)

echo ""
echo "Subscription  : $SUBSCRIPTION_NAME ($SUBSCRIPTION_ID)"
echo "Resource group: $RESOURCE_GROUP"
echo ""

# ─── App Registration ─────────────────────────────────────────────────────────
echo "▶ Checking app registration..."

EXISTING_APP=$(az ad app list --display-name "$APP_NAME" --query "[0].appId" -o tsv 2>/dev/null || true)

if [[ -n "$EXISTING_APP" ]]; then
  echo "  Already exists, skipping create."
  APP_ID="$EXISTING_APP"
  OBJECT_ID=$(az ad app show --id "$APP_ID" --query id -o tsv)
else
  SP=$(az ad app create --display-name "$APP_NAME" -o json)
  APP_ID=$(echo "$SP" | jq -r '.appId')
  OBJECT_ID=$(echo "$SP" | jq -r '.id')
  echo "  Created: $APP_ID"
fi

# ─── Service Principal ────────────────────────────────────────────────────────
echo ""
echo "▶ Checking service principal..."

EXISTING_SP=$(az ad sp show --id "$APP_ID" --query id -o tsv 2>/dev/null || true)

if [[ -n "$EXISTING_SP" ]]; then
  echo "  Already exists, skipping create."
  SP_OBJECT_ID="$EXISTING_SP"
else
  az ad sp create --id "$APP_ID" -o none
  SP_OBJECT_ID=$(az ad sp show --id "$APP_ID" --query id -o tsv)
  echo "  Created: $SP_OBJECT_ID"
fi

TENANT_ID=$(az account show --query tenantId -o tsv)

echo "  App ID       : $APP_ID"
echo "  Tenant ID    : $TENANT_ID"
echo "  SP Object ID : $SP_OBJECT_ID"

# ─── Federated Identity Credential ───────────────────────────────────────────
echo ""
echo "▶ Checking federated identity credential..."

ISSUER="https://token.actions.githubusercontent.com"
AUDIENCE="api://AzureADTokenExchange"
REPO_FULL="${GH_ORG}/${GH_REPO}"

# Immutable form: <owner>@<owner_id>/<repo>@<repo_id>  (only when both IDs are passed)
REPO_FULL_IMMUT=""
if [[ -n "$GITHUB_ORG_ID" && -n "$GITHUB_REPO_ID" ]]; then
  REPO_FULL_IMMUT="${GH_ORG}@${GITHUB_ORG_ID}/${GH_REPO}@${GITHUB_REPO_ID}"
fi

# Helper: idempotently create a single federated identity credential by name.
# Skips creation if a FIC with the same name already exists.
add_federated_credential() {
  local name="$1"
  local subject="$2"
  local issuer="$3"
  local audience="$4"

  local existing
  existing=$(az ad app federated-credential list \
    --id "$OBJECT_ID" \
    --query "[?name=='${name}'].name" \
    -o tsv 2>/dev/null || true)

  if [[ -n "$existing" ]]; then
    echo "  Already exists, skipping: ${name}"
  else
    az ad app federated-credential create \
      --id "$OBJECT_ID" \
      --parameters "{
        \"name\": \"${name}\",
        \"issuer\": \"${issuer}\",
        \"subject\": \"${subject}\",
        \"audiences\": [\"${audience}\"]
      }" -o none
    echo "  ✓ Created: ${name} (subject: ${subject})"
  fi
}


# Helper: create BOTH name-based and (if we have IDs) ID-suffixed FIC
# for a single (subject-suffix, cred-suffix) pair. Idempotent — the
# inner add_federated_credential skips FICs that already exist by name.
add_github_fic_pair() {
  local cred_suffix="$1"   # e.g. "env-main" or "branch-master"
  local subject_tail="$2"  # e.g. "environment:main" or "ref:refs/heads/master"

  add_federated_credential \
    "github-${GH_ORG}-${GH_REPO}-${cred_suffix}" \
    "repo:${REPO_FULL}:${subject_tail}" \
    "$ISSUER" "$AUDIENCE"

  if [[ -n "$REPO_FULL_IMMUT" ]]; then
    add_federated_credential \
      "github-${GH_ORG}-${GH_REPO}-${cred_suffix}-immut" \
      "repo:${REPO_FULL_IMMUT}:${subject_tail}" \
      "$ISSUER" "$AUDIENCE"
  fi
}

# Both workflows (deploy-bicep.yml and databricks-catalog.yml) run in the same
# GitHub environment, so this one credential covers both of them.
add_github_fic_pair "env-${GH_ENV}" "environment:${GH_ENV}"

# ─── Role Assignments over Resource Group ────────────────────────────────────
echo ""
echo "▶ Checking role assignments..."

RG_SCOPE="/subscriptions/${SUBSCRIPTION_ID}/resourceGroups/${RESOURCE_GROUP}"

# Contributor                              -> deploy resources, and read them for the Databricks lookups
# Role Based Access Control Administrator  -> create the container role assignment (limited to
#                                             Storage Blob Data Contributor, so it can't grant anything else)
STORAGE_BLOB_DATA_CONTRIBUTOR_ID="ba92f5b4-2d11-453d-a403-e96b0029c9fe"
RBAC_ADMIN_CONDITION="((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${STORAGE_BLOB_DATA_CONTRIBUTOR_ID}})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${STORAGE_BLOB_DATA_CONTRIBUTOR_ID}}))"

for ROLE in "Contributor" "Role Based Access Control Administrator"; do
  EXISTING_ROLE=$(az role assignment list \
    --assignee "$APP_ID" \
    --role     "$ROLE"   \
    --scope    "$RG_SCOPE" \
    --query    "[0].id" -o tsv 2>/dev/null || true)

  if [[ -n "$EXISTING_ROLE" ]]; then
    echo "  Already assigned, skipping: $ROLE"
  else
    CONDITION_ARGS=()
    if [[ "$ROLE" == "Role Based Access Control Administrator" ]]; then
      CONDITION_ARGS=(--condition "$RBAC_ADMIN_CONDITION" --condition-version "2.0")
    fi

    az role assignment create \
      --assignee "$APP_ID" \
      --role     "$ROLE"   \
      --scope    "$RG_SCOPE" \
      ${CONDITION_ARGS[@]+"${CONDITION_ARGS[@]}"} -o none
    echo "  ✓ $ROLE"
  fi
done

# ─── Summary ─────────────────────────────────────────────────────────────────
echo ""
echo "═══════════════════════════════════════════════"
echo " Done! Add these to GitHub Actions secrets:"
echo "═══════════════════════════════════════════════"
echo " SP Name               = $APP_NAME"
echo " SP Principal ID       = $SP_OBJECT_ID"
echo " AZURE_CLIENT_ID       = $APP_ID"
echo " AZURE_TENANT_ID       = $TENANT_ID"
echo " AZURE_SUBSCRIPTION_ID = $SUBSCRIPTION_ID"
echo "═══════════════════════════════════════════════"