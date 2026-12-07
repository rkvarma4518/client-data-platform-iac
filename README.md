# client-storage-iac

Per-client storage account + container, all accessed through ONE shared user-assigned managed identity (Storage Blob Data Contributor on each container) and ONE shared Databricks access connector, deployed with Bicep via GitHub Actions (OIDC).

## Structure
- `.github/workflows/deploy-bicep.yml` – CI/CD pipeline
- `infra/main.bicep` – entry point: shared identity + shared access connector, loops over clients
- `infra/modules/client.bicep` – per-client storage account, container and RBAC for the shared identity
- `infra/parameters/<env>.bicepparam` – prefix, env, client list

## Add a client
Add the name to `clients` in `infra/parameters/<env>.bicepparam` and push to `main`.

## Databricks Unity Catalog (`scripts/databricks_setup.sh`)
Idempotent: every object is looked up first and only created if missing.

| Per client | Object |
|---|---|
| storage account | catalog `{prefix}_{client}_{env}` (managed location = first container, `/__catalog__`) |
| shared (once) | storage credential `{prefix}_cred_{env}` (the single access connector + single managed identity: `{prefix}_dbac_{env}`, `{prefix}_uami_{env}`) |
| each container | external location + schema (managed location = `/schemas/<schema>` in that container) |

Workflow: `.github/workflows/databricks-catalog.yml` (runs after `Deploy Bicep`, or manually; supports `dry_run` and a single `client`).

One-time Databricks prerequisites
1. Create a Databricks service principal, generate an OAuth secret, and store `DATABRICKS_CLIENT_ID` / `DATABRICKS_CLIENT_SECRET` as GitHub environment secrets.
2. Grant it on the metastore: `CREATE STORAGE CREDENTIAL`, `CREATE EXTERNAL LOCATION`, `CREATE CATALOG`.
3. Set the GitHub environment variable `DATABRICKS_HOST` (workspace URL).

Migration note: old per-client identities/connectors (`{prefix}_{client}_uami_{env}`, `{prefix}_{client}_dbac_{env}`) are not deleted by the incremental deployment; existing external locations are repointed to the shared credential automatically. Delete the old resources/credentials manually once verified.




GRANT CREATE STORAGE CREDENTIAL ON METASTORE TO `<AZURE_CLIENT_ID>`;
GRANT CREATE EXTERNAL LOCATION  ON METASTORE TO `<AZURE_CLIENT_ID>`;
GRANT CREATE CATALOG            ON METASTORE TO `<AZURE_CLIENT_ID>`;