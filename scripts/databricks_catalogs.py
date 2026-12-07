"""Idempotently create, per client storage account:
   - one shared storage credential (access connector + user-assigned identity)
   - an external location
   - a catalog (managed location = that container)
   - schemas inside the catalog
"""
import json
import os
import sys
import time

from databricks.sdk import WorkspaceClient
from databricks.sdk.errors import NotFound, ResourceAlreadyExists
from databricks.sdk.service.catalog import AzureManagedIdentityRequest

env = os.environ.get("ENVIRONMENT", "dev")
schemas = [s.strip() for s in (os.environ.get("DATABRICKS_SCHEMAS") or "bronze,silver,gold").split(",") if s.strip()]

with open(sys.argv[1]) as f:
    outputs = json.load(f)

access_connector_id = outputs["accessConnectorId"]["value"]
identity_id = outputs["identityId"]["value"]
accounts = outputs["storageAccounts"]["value"]

w = WorkspaceClient()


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

    for schema in schemas:
        try:
            w.schemas.get(f"{catalog}.{schema}")
            print(f"  schema exists: {catalog}.{schema}")
        except NotFound:
            w.schemas.create(name=schema, catalog_name=catalog)
            print(f"  created schema: {catalog}.{schema}")
