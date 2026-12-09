# Client Data Platform – Infrastructure as Code

Creates an **isolated data platform per client** on Azure + Databricks (Unity Catalog).

You edit two lists in one file, push to `dev`, and GitHub Actions builds everything:

```bicep
// infra/main.bicepparam
param clients = [ 'clienta', 'clientb' ]      // one isolated stack per client
param containers = [ 'log', 'bronze', 'silver' ]   // created for EVERY client, each also becomes a schema
```

---

## 1. What you get

For **each client** (nothing is shared between clients):

| Layer | Resource | Example (`clienta`, `dev`) |
|---|---|---|
| Azure | Storage account (ADLS Gen2) | `stpiclientadev` |
| Azure | User-assigned managed identity (UAMI) | `clienta-id-dev` |
| Azure | Databricks access connector (uses that UAMI) | `clienta-dbac-dev` |
| Azure | One container per entry in `containers` | `log`, `bronze`, `silver` |
| Azure | Role: *Storage Blob Data Contributor* for **that client's UAMI only**, on **that client's storage only** | – |
| Databricks | Storage credential (that client's access connector + UAMI) | `sc_clienta_dev` |
| Databricks | External location per container | `el_clienta_log_dev`, … |
| Databricks | Catalog | `clienta_dev` |
| Databricks | **One schema per container, same name as the container** | `clienta_dev.log`, `.bronze`, `.silver` |

```
clienta                                             clientb
───────                                             ───────
UAMI  id-clienta-dev                                UAMI  id-clientb-dev
  │ (Blob Data Contributor, only here)                │
  ▼                                                   ▼
Storage stpiclientadev                              Storage stpiclientbdev
  ├─ container log    ◄── schema clienta_dev.log      ├─ container log    ◄── clientb_dev.log
  ├─ container bronze ◄── schema clienta_dev.bronze   ├─ container bronze ◄── clientb_dev.bronze
  └─ container silver ◄── schema clienta_dev.silver   └─ container silver ◄── clientb_dev.silver
        ▲                                                   ▲
Access connector dbac-clienta-dev                   Access connector dbac-clientb-dev
Storage credential sc_clienta_dev                   Storage credential sc_clientb_dev
        └──────────── Databricks catalog clienta_dev        └─── catalog clientb_dev
```

**Isolation:** client A's identity has no role on client B's storage, and client A's storage
credential can only reach client A's storage. A mistake in one client cannot expose another.

Where schema data is stored: `abfss://<container>@<storage>.dfs.core.windows.net/<schema>/`
(e.g. schema `bronze` → `abfss://bronze@stpiclientadev.dfs.core.windows.net/bronze/`).
The catalog's own managed location is the root of the **first** container in the list.

---

## 2. Repository layout

```
infra/
  main.bicep               entry point: loops over clients
  main.bicepparam          ← YOU EDIT: environment, location, clients, containers
  naming.json              ← YOU EDIT (optionally): name format of every resource
  modules/
    client.bicep           everything for ONE client (UAMI, access connector, storage)
    storage.bicep          storage account + containers + role assignment
scripts/
  names.sh                 preview + validate all resource names (no deploy)
  databricks_catalogs.py   creates credential / external locations / catalog / schemas
  setup-gh-federated-identity.sh   one-time: GitHub → Azure OIDC login
  setup-demo-databricks.sh         optional: create a throw-away Databricks workspace
.github/workflows/
  deploy-bicep.yml         on push to `dev` (infra/**): validate names → deploy Azure
  databricks-catalog.yml   after the above succeeds: create Databricks objects
```

---

## 3. Day-to-day usage

### Add a client
1. Add the name to `clients` in `infra/main.bicepparam`.
2. `./scripts/names.sh` – check the names look right.
3. Commit and push to `dev`. Both workflows run automatically.

### Add a container / schema (for all clients)
1. Add the name to `containers` in `infra/main.bicepparam`.
2. Push to `dev`. Every client storage account gets the container, and every client
   catalog gets a schema with the same name.

Container rules: lowercase letters, numbers and single hyphens, 3–63 chars.
A hyphen becomes `_` in the schema name (`raw-data` → schema `raw_data`).

### Removing a client or container
**Nothing is deleted automatically.** Removing an entry from a list only stops managing it.
Delete the old Azure/Databricks objects yourself if you really want them gone.

---

## 4. Naming conventions

All formats live in **`infra/naming.json`** – one place, used by Bicep *and* `names.sh`:

```json
"storageAccount":      "stpi{client}{env}",
"userAssignedIdentity":"id-{client}-{env}",
"accessConnector":     "dbac-{client}-{env}",
"storageCredential":   "sc_{client}_{env}",
"catalog":             "{client}_{env}",
"externalLocation":    "el_{client}_{container}_{env}",
"schema":              "{container}"
```

Tokens: `{client}` `{env}` `{container}`. Keep **one key per line** (`names.sh` reads the file with plain bash).

### Preview names before deploying
```bash
chmod +x scripts/names.sh
./scripts/names.sh              # uses main.bicepparam
./scripts/names.sh --env prod   # try another environment
```
It prints every name per client and flags anything that breaks an Azure/Databricks rule
(storage account > 24 chars, invalid characters, two clients producing the same name…).
The deploy workflow runs it first, so a bad name fails fast, before anything is created.

### Automatic clean-up applied to names
| Resource | Rule |
|---|---|
| `{client}`, `{container}` | lowercased |
| Storage account | lowercase, `-` and `_` removed, max 24 chars |
| Databricks objects (credential, catalog, schema, external location) | lowercase, `-` → `_` |

### Why these defaults (and how to use your original style)
Default names follow the Azure Cloud Adoption Framework style (`id-`, `dbac-` prefixes,
lowercase, hyphens), which keeps every Azure resource consistent and easy to filter.
If you prefer the underscore style, change two lines in `naming.json`:

```json
"userAssignedIdentity": "{client}_UAMI_{env}",
"accessConnector":      "{client}_accessconnector_{env}",
```
Run `./scripts/names.sh` to confirm. (Storage accounts can't contain `_` or uppercase, so they keep `stpi{client}{env}`.)

> ⚠️ Storage account names are **globally unique** across Azure. If `stpiclientadev` is already taken
> by someone else, the deploy fails – change the format (e.g. add a short org code).
>
> ⚠️ **Changing a format after the first deploy creates NEW resources** (a rename is not possible
> in Azure). Decide the conventions before the first real deployment.

---

## 5. One-time setup

1. **GitHub → Azure login (OIDC).** Run `scripts/setup-gh-federated-identity.sh` (usage is at the top of the file).
   Then set these in the GitHub *environment* `dev` (Settings → Environments → dev → Variables):
   `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `AZURE_RESOURCE_GROUP`,
   `AZURE_LOCATION`, `DATABRICKS_HOST`.
2. **Azure permissions** for that identity on the resource group: *Contributor* **and**
   *User Access Administrator* (the template creates role assignments).
3. **Databricks workspace** (Premium, Unity Catalog enabled). No workspace yet?
   `scripts/setup-demo-databricks.sh` creates a temporary one.
4. **Databricks permissions.** Add the same Entra app as a service principal in the
   [account console](https://accounts.azuredatabricks.net), assign it to the workspace, then run
   this once as a metastore admin (SQL):

```sql
GRANT CREATE CATALOG ON METASTORE TO `c4c831c2-6045-4efb-938e-aafd933fbac4`;
GRANT CREATE EXTERNAL LOCATION ON METASTORE TO `c4c831c2-6045-4efb-938e-aafd933fbac4`;
GRANT CREATE STORAGE CREDENTIAL ON METASTORE TO `c4c831c2-6045-4efb-938e-aafd933fbac4`;
```

Because every client now has its own storage credential, `CREATE STORAGE CREDENTIAL` is needed
(it was already in the list above).

---

## 6. How the pipeline works

1. **Deploy Storage** (`deploy-bicep.yml`) – push to `dev` touching `infra/**`:
   `names.sh` validation → create resource group → `az deployment group create`.
   Bicep creates one `client-<name>` deployment per client.
2. **Create Databricks Catalogs** (`databricks-catalog.yml`) – starts when step 1 succeeds
   (or manually via *Run workflow*). It reads the deployment outputs and runs
   `scripts/databricks_catalogs.py`, which for each client creates the storage credential,
   external locations, catalog and schemas.

Everything is **idempotent** – re-running only creates what is missing.

Role assignments can take a few minutes to propagate, so the script retries external-location
creation (6 × 30 s) before failing.

---

## 7. Moving from the previous version (shared identity, one container per client)

The earlier layout used one shared UAMI/access connector (`id-<prefix>-<env>-dbx`, `dbac-<prefix>-<env>`),
storage accounts named `<prefix><client><env>`, a container named after the client, and a
single schema per catalog. The new layout creates **new** resources; the old ones are left alone.

- `namePrefix` was removed – the prefix is now part of the format in `naming.json` (`stpi`).
- Old and new catalogs share the names `clienta_dev` / `clientb_dev`. The script skips a catalog
  that already exists, so on a workspace that still has the old catalogs, **drop the old catalogs
  and external locations first** (or change the catalog format) – otherwise the old catalog
  stays and new schemas would point at the new storage inside an old catalog.
- After migrating data, delete the old storage accounts, shared UAMI, access connector,
  `sc-<env>-shared` credential and old external locations.
- The `DATABRICKS_SCHEMA` GitHub variable is no longer used.

---

## 8. Troubleshooting

| Symptom | Likely cause / fix |
|---|---|
| `names.sh` reports INVALID | Fix the format in `naming.json` or the client/container name in `main.bicepparam`. |
| `StorageAccountAlreadyTaken` | Name is globally taken; change the `storageAccount` format. |
| `AuthorizationFailed` on role assignment | Deploy identity lacks *User Access Administrator* on the resource group. |
| External location creation keeps retrying | Role assignment still propagating; wait or re-run the workflow. |
| `PERMISSION_DENIED … CREATE STORAGE CREDENTIAL` | Run the `GRANT` statements in section 5. |
| `Catalog … already exists` pointing at old storage | See section 7. |
