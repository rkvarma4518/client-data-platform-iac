# Client Data Platform – Infrastructure as Code

Creates an **isolated data platform per client**, plus **one common (shared) platform**, on
Azure + Databricks (Unity Catalog).

All parameters come from GitHub environment variables. `scripts/build-params.sh` turns them into
the Bicep parameters file.

| Variable | Example / default |
|---|---|
| `CLIENTS` | `clienta,clientb` (required) |
| `CONTAINER_SCHEMAS` | `log:log,bronze:bronze,silver:silver,final:gold` (required) |
| `COMMON_CONTAINER_SCHEMAS` | same format (required) |
| `AZURE_LOCATION` | `centralus` (required) |
| `AZURE_RESOURCE_GROUP` | `rg-sandbox-dev` (required) |
| `COMMON_NAME`, `SKU_NAME` | `common`, `Standard_LRS` |
| `COMMON_STORAGE_ACCOUNT`, `COMMON_UAMI`, `COMMON_ACCESS_CONNECTOR` | `stpicommon<env>`, `common-uami-<env>`, `common-dbac-<env>` |

To run `names.sh` or the setup script locally, `export` the same variables first.

**Resources that already exist are reused, never re-created** (see section 6).

---

## 1. What you get

For **each client** and for the **common stack** (nothing is shared between stacks). Clients take
their names from `naming.json` and their containers/schemas from `containerSchemas`. The common stack
has its **own explicit names** (`commonNames`) and its **own list** (`commonContainerSchemas`), so it
can have more or different containers/schemas and never mixes with a client:

| Layer | Resource | Example (`clienta`, `dev`) |
|---|---|---|
| Azure | Storage account (ADLS Gen2) | `stpiclientadev` |
| Azure | User-assigned managed identity (UAMI) | `clienta-uami-dev` |
| Azure | Databricks access connector (uses that UAMI) | `clienta-dbac-dev` |
| Azure | One container per key in `containerSchemas` | `log`, `bronze`, `silver`, `final` |
| Azure | Role: *Storage Blob Data Contributor* for **that client's UAMI only**, on **that client's storage only** | – |
| Databricks | Storage credential (that client's access connector + UAMI) | `sc_clienta_dev` |
| Databricks | External location per container | `el_clienta_log_dev`, … |
| Databricks | Catalog | `clienta_dev` |
| Databricks | **One schema per container, named by the map value** | `clienta_dev.log`, `.bronze`, `.silver`, `.gold` (← container `final`) |

```
clienta                                             clientb
───────                                             ───────
UAMI  clienta-uami-dev                              UAMI  clientb-uami-dev
  │ (Blob Data Contributor, only here)                │
  ▼                                                   ▼
Storage stpiclientadev                              Storage stpiclientbdev
  ├─ container log    ◄── schema clienta_dev.log      ├─ container log    ◄── clientb_dev.log
  ├─ container bronze ◄── schema clienta_dev.bronze   ├─ container bronze ◄── clientb_dev.bronze
  ├─ container silver ◄── schema clienta_dev.silver   ├─ container silver ◄── clientb_dev.silver
  └─ container final  ◄── schema clienta_dev.gold     └─ container final  ◄── clientb_dev.gold
        ▲                                                   ▲
Access connector clienta-dbac-dev                   Access connector clientb-dbac-dev
Storage credential sc_clienta_dev                   Storage credential sc_clientb_dev
        └──────────── Databricks catalog clienta_dev        └─── catalog clientb_dev
```

**Isolation:** client A's identity has no role on client B's storage, and client A's storage
credential can only reach client A's storage. A mistake in one client cannot expose another.

The **common stack** has the same shape (storage, UAMI, access connector, storage credential,
catalog, one schema per container) but is configured separately: `commonNames` gives its storage
account, UAMI and access connector names; `commonName` (default `common`) only feeds its catalog,
storage credential and external location names (`common_dev`, `sc_common_dev`, `el_common_<container>_dev`).

Where schema data is stored: `abfss://<container>@<storage>.dfs.core.windows.net/<schema>/`
(e.g. schema `gold` → `abfss://final@stpiclientadev.dfs.core.windows.net/gold/`).
The catalog's own managed location is the root of the **alphabetically first** container
(`bronze` in the example); every schema has its own location in its own container anyway.

---

### Resource groups
Each client is deployed into its own resource group, named by `resourceGroup` in `naming.json`
(`rg-clienta-dev`). The common stack stays in `AZURE_RESOURCE_GROUP`. After adding a client, an
admin re-runs `scripts/setup-gh-federated-identity.sh` to create its group and grant the deploy
identity its roles there.
To skip that step for future clients, run the script once with `--subscription-scope`: the
identity gets its roles on the whole subscription and the workflow creates new groups itself.

---

## 2. Repository layout

```
infra/
  main.bicep               entry point: the common stack + a loop over clients
  naming.json              ← YOU EDIT (optionally): name format of every resource
  modules/
    client.bicep           everything for ONE stack (used for the common stack and each client)
    storage.bicep          storage account + containers + role assignment (creates only what is missing)
scripts/
  build-params.sh          builds Bicep parameters from environment variables
  names.sh                 preview + validate all resource names (no deploy)
  preflight.sh             finds which Azure resources already exist (so they are reused)
  databricks_catalogs.py   creates credential / external locations / catalog / schemas
  setup-gh-federated-identity.sh   one-time: GitHub → Azure OIDC login
  setup-demo-databricks.sh         optional: create a throw-away Databricks workspace
.github/workflows/
  deploy-bicep.yml         on push to `dev` (infra/**): validate names → check existing → deploy Azure
  databricks-catalog.yml   after the above succeeds: create Databricks objects
```

---

## 3. Day-to-day usage

### Add a client
1. Add the name to `clients` in the GitHub environment variables.
2. `./scripts/names.sh` – check the names look right.
3. Without `--subscription-scope`: re-run `scripts/setup-gh-federated-identity.sh`.
4. Commit and push, then run the workflows.

### Add a container / schema
1. Add `container: 'schema'` to `containerSchemas` (all clients) **or** to `commonContainerSchemas`
   (common stack only) in the GitHub environment variables. Quote a key that has a hyphen: `'raw-data': 'raw'`.
2. Push to `dev`. The affected storage accounts get the container if it is missing, and the
   catalogs get that schema, stored in that container.

Container rules: lowercase letters, numbers and single hyphens, 3–63 chars.
Schema rules: lowercase letters, numbers, underscores (a hyphen becomes `_`). Two containers
cannot map to the same schema (`names.sh` checks this).

### Removing a client or container
**Nothing is deleted automatically.** Removing an entry from a list only stops managing it.
Delete the old Azure/Databricks objects yourself if you really want them gone.

---

## 4. Naming conventions

All formats live in **`infra/naming.json`** – one place, used by Bicep *and* `names.sh`:

```json
"resourceGroup":       "rg-{client}-{env}",
"storageAccount":      "stpi{client}{env}",
"userAssignedIdentity":"{client}-uami-{env}",
"accessConnector":     "{client}-dbac-{env}",
"storageCredential":   "sc_{client}_{env}",
"catalog":             "{client}_{env}",
"externalLocation":    "el_{client}_{container}_{env}"
```

Tokens: `{client}` `{env}` `{container}`. For the common stack `{client}` = `commonName`, but its
storage account, UAMI and access connector names are NOT generated: they come from `commonNames`.
Keep **one key per line** (`names.sh` reads the file with plain bash).
Schema names are not here – they are the values of `containerSchemas`.

### Preview names before deploying
```bash
chmod +x scripts/names.sh
./scripts/names.sh              # uses the exported variables
./scripts/names.sh --env prod   # try another environment
```
It prints every name for the common stack and each client, and flags anything that breaks an
Azure/Databricks rule (storage account > 24 chars, invalid characters, two stacks producing the
same name, a client named like `commonName`, two containers mapped to one schema in either list…).
The deploy workflow runs it first, so a bad name fails fast, before anything is created.

### Automatic clean-up applied to names
| Resource | Rule |
|---|---|
| `{client}`, `{container}` | lowercased |
| Storage account | lowercase, `-` and `_` removed, max 24 chars |
| Databricks objects (credential, catalog, schema, external location) | lowercase, `-` → `_` |

### Changing the style
Default names are lowercase with hyphens (`clienta-uami-dev`, `clienta-dbac-dev`).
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
   `names.sh` validation → create resource group → `preflight.sh` → `az deployment group create`.
   Bicep creates one `common-<name>` deployment and one `client-<name>` deployment per client.
2. **Create Databricks Catalogs** (`databricks-catalog.yml`) – starts when step 1 succeeds
   (or manually via *Run workflow*). It reads the deployment outputs and runs
   `scripts/databricks_catalogs.py`, which for the common stack and each client creates the
   storage credential, external locations, catalog and schemas.

### Existing resources are reused
Before every deploy, `scripts/preflight.sh` looks in the resource group for each stack's
storage account, UAMI, access connector, containers and the *Blob Data Contributor* role.
The result goes to Bicep (`EXISTING_RESOURCES` → `existing` parameter):

| Already exists | What happens |
|---|---|
| Storage account, UAMI, access connector | **Not created and not modified** – the existing one is referenced |
| Container | Skipped; only missing containers are created (also in an existing storage account) |
| Role assignment | Not added again |
| Databricks credential / external location / catalog / schema | Skipped by the script, used as they are |

Things to know:
- "Exists" means *in that stack's resource group, with the exact name from `naming.json`*.
  If the name is taken elsewhere, preflight fails with a clear message.
- An existing storage account must have hierarchical namespace (ADLS Gen2) on – preflight warns if not.
- An existing access connector must already have the stack's UAMI attached, otherwise creating
  the Databricks storage credential fails.
- Because existing resources are not touched, changes to their settings (SKU, TLS…) in
  `storage.bicep` only apply to newly created accounts.
- Deploying locally without preflight (no `EXISTING_RESOURCES`) simply creates everything;
  Azure itself treats an identical re-deploy as a no-op.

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
| `names.sh` reports INVALID | Fix the format in `naming.json` or the client/container name in the GitHub variables. |
| `StorageAccountAlreadyTaken` / preflight says the name is taken | Name is globally taken outside the resource group; change the `storageAccount` format. |
| `names.sh` says DUPLICATE storage account | A client is named like `commonName`, or two clients render to the same name. |
| `AuthorizationFailed` on role assignment | Deploy identity lacks *User Access Administrator* on the resource group. |
| External location creation keeps retrying | Role assignment still propagating; wait or re-run the workflow. |
| `PERMISSION_DENIED … CREATE STORAGE CREDENTIAL` | Run the `GRANT` statements in section 5. |
| `Catalog … already exists` pointing at old storage | See section 7. |
