# client-data-platform-iac

Per-client storage account + container + Databricks access connector (system-assigned identity with Storage Blob Data Contributor on the container), deployed with Bicep via GitHub Actions (OIDC). A second workflow registers each client's storage in Databricks Unity Catalog.

## Structure
- `.github/workflows/deploy-bicep.yml` – deploys the infrastructure
- `.github/workflows/databricks-catalog.yml` – creates Databricks catalogs/schemas (runs after the deploy)
- `infra/main.bicep` – entry point, loops over clients
- `infra/modules/client.bicep` – per-client resources
- `infra/parameters/main.bicepparam` – prefix, env, client list
- `scripts/names.sh` – naming rules (mirrors the Bicep)
- `scripts/databricks_setup.sh` – idempotent Unity Catalog setup
- `scripts/setup-gh-federated-identity.sh` – one-time Entra app + OIDC + roles
- `scripts/create-databricks-workspace.sh` – optional temporary workspace

## Add a client
Add the name to `clients` in `infra/parameters/main.bicepparam` and push to `dev`.

## What gets created per client
| Azure | Databricks |
|---|---|
| Storage account `{prefix}{client}st{env}` (HNS enabled) | Catalog `{prefix}_{client}_{env}` (managed location: first container, `/__catalog__`) |
| Container `{prefix}-{client}-container-{env}` | External location + schema per container (`/schemas/<schema>`) |
| Access connector `{prefix}_{client}_dbac_{env}` | Storage credential `{prefix}_{client}_cred_{env}` |
| Role: Storage Blob Data Contributor, connector identity -> container | |

## One-time prerequisites
**Azure OIDC app** (run once per environment with the same `--app-name`): `scripts/setup-gh-federated-identity.sh` gives it Contributor and a restricted Role Based Access Control Administrator on the resource group.

**Databricks** (Azure login is used, no Databricks secret needed):
1. Add the same Entra app to the workspace as a service principal and make it a workspace admin (Settings > Identity and access).
2. Set the GitHub environment variable `DATABRICKS_HOST` (workspace URL, no trailing slash).

**GitHub environment variables** (per environment): `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `RESOURCE_GROUP`, `DATABRICKS_HOST`.

## Troubleshooting
- *Credential created with an old connector*: `databricks storage-credentials delete <name> --force`, then re-run the Databricks workflow.
- *External location permission errors right after a deploy*: the role assignment can take a few minutes; the script retries automatically.




GRANT CREATE STORAGE CREDENTIAL ON METASTORE TO `<AZURE_CLIENT_ID>`;
GRANT CREATE EXTERNAL LOCATION  ON METASTORE TO `<AZURE_CLIENT_ID>`;
GRANT CREATE CATALOG            ON METASTORE TO `<AZURE_CLIENT_ID>`;