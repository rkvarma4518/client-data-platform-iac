"""Idempotently create, for the COMMON stack and for EACH client (all names come from the Bicep
outputs / infra/naming.json / containerSchemas in infra/main.bicepparam):

   - a storage credential   (that stack's own access connector + user-assigned identity)
   - one external location  per container
   - a catalog              (managed location = root of the alphabetically first container)
   - one schema per container, named by containerSchemas (container -> schema), with its
     managed location in that container:  abfss://<container>@<storage>.dfs.core.windows.net/<schema>/

Re-running is safe: anything that already exists is USED as it is, never re-created or changed.
All catalogs live in the single Databricks workspace/metastore you point DATABRICKS_HOST at.
"""
import json
import sys
import time

from databricks.sdk import WorkspaceClient
from databricks.sdk.errors import NotFound, ResourceAlreadyExists
from databricks.sdk.service.catalog import AzureManagedIdentityRequest

with open(sys.argv[1]) as f:
    outputs = json.load(f)

# the shared "common" stack first, then every client - they are all handled identically
stacks = [outputs["common"]["value"]] + outputs["clients"]["value"]

w = WorkspaceClient()

me = w.current_user.me()
print("running as:", me.user_name, "| display:", me.display_name)


def retry(fn, attempts=6, delay=30):
    """RBAC role assignments can take a few minutes to propagate."""
    for i in range(attempts):
        try:
            return fn()
        except ResourceAlreadyExists:
            raise
        except Exception as e:
            if i == attempts - 1:
                raise
            print(f"  retrying in {delay}s: {e}")
            time.sleep(delay)


for item in stacks:
    client = item["client"]
    storage = item["storageAccount"]
    cred_name = item["storageCredential"]
    catalog = item["catalog"]
    # container -> schema pairs; sorted so the choice of catalog root never depends on output order
    containers = sorted(item["containers"], key=lambda c: c["container"])

    def url_of(container):
        return f"abfss://{container}@{storage}.dfs.core.windows.net/"

    print(f"\n=== stack: {client} | storage: {storage} | catalog: {catalog} ===")

    # 1. Storage credential - one per client (isolation)
    try:
        w.storage_credentials.get(cred_name)
        print(f"storage credential exists: {cred_name}")
    except NotFound:
        retry(lambda: w.storage_credentials.create(
            name=cred_name,
            azure_managed_identity=AzureManagedIdentityRequest(
                access_connector_id=item["accessConnectorId"],
                managed_identity_id=item["uamiId"],
            ),
            comment=f"{client}: dedicated access connector + user-assigned identity",
        ))
        print(f"created storage credential: {cred_name}")

    # 2. External location - one per container
    for c in containers:
        loc_name, url = c["externalLocation"], url_of(c["container"])
        try:
            w.external_locations.get(loc_name)
            print(f"external location exists: {loc_name}")
        except NotFound:
            retry(lambda: w.external_locations.create(name=loc_name, url=url, credential_name=cred_name))
            print(f"created external location: {loc_name} -> {url}")

    # 3. Catalog - managed location = root of the first container (alphabetical) of this stack's storage account
    catalog_root = url_of(containers[0]["container"])
    try:
        w.catalogs.get(catalog)
        print(f"catalog exists: {catalog}")
    except NotFound:
        retry(lambda: w.catalogs.create(
            name=catalog, storage_root=catalog_root, comment=f"Catalog for {client}"))
        print(f"created catalog: {catalog} -> {catalog_root}")

    # 4. Schema per container - name from containerSchemas, stored inside that container
    for c in containers:
        schema = c["schema"]
        full_schema = f"{catalog}.{schema}"
        schema_root = f"{url_of(c['container'])}{schema}/"
        try:
            w.schemas.get(full_schema)
            print(f"schema exists: {full_schema}")
        except NotFound:
            retry(lambda: w.schemas.create(name=schema, catalog_name=catalog, storage_root=schema_root))
            print(f"created schema: {full_schema} -> {schema_root}")


print("\nworkspace host:", w.config.host)
print("metastore id:", w.metastores.current().metastore_id)
print("running as:", w.current_user.me().user_name)

print("\n")

print("--- catalogs and schemas visible to the service principal ---")
for c in w.catalogs.list():
    print(f"{c.name} | owner: {c.owner} | storage_root: {c.storage_root}")
    try:
        for s in w.schemas.list(catalog_name=c.name):
            if s.name == "information_schema":
                continue
            print(f"    {c.name}.{s.name} | owner: {s.owner} | storage_root: {s.storage_root}")
    except Exception as e:
        print(f"    could not list schemas: {e}")
    print("\n")

print("\n")
print("--- storage credentials ---")
for sc in w.storage_credentials.list():
    print(sc.name, "| owner:", sc.owner)

print("\n")
print("--- external locations ---")
for e in w.external_locations.list():
    print(e.name, "|", e.url, "| credential:", e.credential_name, "| owner:", e.owner)

        # Rana8781
