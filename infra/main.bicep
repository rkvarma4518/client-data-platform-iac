targetScope = 'resourceGroup'

@description('Environment short name, e.g. dev')
param environment string

param location string = resourceGroup().location

@description('Client-specific stacks. Each client gets: storage account, UAMI, access connector, Databricks catalog')
param clients array

@description('Key of the ONE shared (common) stack. Used for its catalog / storage credential / external location names (naming.json) and as its key in `existing`.')
param commonName string = 'common'

@description('Explicit names of the common stack, so they never mix with client names: { storageAccount, uami, accessConnector }')
param commonNames object

@description('Common stack: container name -> schema name (its own list, independent of the clients)')
param commonContainerSchemas object

@description('Client stacks: container name -> schema name. Created in EVERY client storage account; each container is connected to its schema in that client catalog')
param containerSchemas object

param skuName string = 'Standard_LRS'

@description('What already exists, written by scripts/preflight.sh (env var EXISTING_RESOURCES). Existing resources are referenced, never re-created. {} = create everything.')
param existing object = {}

// Name formats (shared with scripts/names.sh)
var naming = loadJsonContent('naming.json')

// ---- Common stack (shared, not tied to a client) ----
module common 'modules/client.bicep' = {
  name: 'common-${toLower(commonName)}'
  params: {
    client: commonName
    environment: environment
    location: location
    containerSchemas: commonContainerSchemas
    nameOverrides: commonNames
    skuName: skuName
    naming: naming
    existing: existing[?toLower(commonName)] ?? {}
  }
}

// ---- Everything for one client lives in modules/client.bicep (isolated per client) ----
// Each client is deployed into its OWN resource group (must already exist - see the deploy workflow).
// The common stack stays in the deployment's resource group.
module client 'modules/client.bicep' = [for c in clients: {
  name: 'client-${c}'
  scope: resourceGroup(replace(replace(naming.resourceGroup, '{client}', toLower(c)), '{env}', environment))
  params: {
    client: c
    environment: environment
    location: location
    containerSchemas: containerSchemas
    skuName: skuName
    naming: naming
    existing: existing[?toLower(c)] ?? {}
  }
}]

// Read by scripts/databricks_catalogs.py
output common object = common.outputs.info
output clients array = [for (c, i) in clients: client[i].outputs.info]
