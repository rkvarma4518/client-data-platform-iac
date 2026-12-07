"""Idempotently create, per client storage account:
   - one shared storage credential (access connector + user-assigned identity)
   - an external location
   - a catalog (managed location = that container)
   - ONE schema inside the catalog, with its managed location in that container
All catalogs live in the single Databricks workspace/metastore you point DATABRICKS_HOST at.
"""
import json
import os
import sys
import time

from databricks.sdk import WorkspaceClient
from databricks.sdk.errors import NotFound, ResourceAlreadyExists
from databricks.sdk.service.catalog import AzureManagedIdentityRequest

env = os.environ.get("ENVIRONMENT", "dev")
schema = (os.environ.get("DATABRICKS_SCHEMA") or "data").strip()

with open(sys.argv[1]) as f:
    outputs = json.load(f)

access_connector_id = outputs["accessConnectorId"]["value"]
identity_id = outputs["identityId"]["value"]
accounts = outputs["storageAccounts"]["value"]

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


# 1. One storage credential shared by all storage accounts
cred_name = f"sc-{env}-shared"
try:
    w.storage_credentials.get(cred_name)
    print(f"storage credential exists: {cred_name}")
except NotFound:
    w.storage_credentials.create(
        name=cred_name,
        azure_managed_identity=AzureManagedIdentityRequest(
            access_connector_id=access_connector_id,
            managed_identity_id=identity_id,
        ),
        comment="Shared credential: one access connector + one user-assigned identity",
    )
    print(f"created storage credential: {cred_name}")

# 2. Per client: external location, catalog, schemas
for item in accounts:
    client = item["client"]
    url = f"abfss://{item['container']}@{item['storageAccount']}.dfs.core.windows.net/"
    loc_name = f"el_{client.replace('-', '_')}_{env}"
    catalog = f"{client.replace('-', '_')}_{env}"

    try:
        w.external_locations.get(loc_name)
        print(f"external location exists: {loc_name}")
    except NotFound:
        retry(lambda: w.external_locations.create(name=loc_name, url=url, credential_name=cred_name))
        print(f"created external location: {loc_name} -> {url}")

    try:
        w.catalogs.get(catalog)
        print(f"catalog exists: {catalog}")
    except NotFound:
        w.catalogs.create(name=catalog, storage_root=url, comment=f"Catalog for {client} ({env})")
        print(f"created catalog: {catalog}")

    full_schema = f"{catalog}.{client}"
    try:
        w.schemas.get(full_schema)
        print(f"schema exists: {full_schema}")
    except NotFound:
        # schema storage = folder inside the same client container
        w.schemas.create(name=client, catalog_name=catalog, storage_root=f"{url}{client}/")
        print(f"created schema: {full_schema} -> {url}{client}/")


print("workspace host:", w.config.host)
print("metastore id:", w.metastores.current().metastore_id)
print("running as:", w.current_user.me().user_name)

print("")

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
    print("")

print("")
print("--- external locations ---")
for e in w.external_locations.list():
    print(e.name, "|", e.url, "| owner:", e.owner)

        # Nago728213
