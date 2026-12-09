targetScope = 'resourceGroup'

@description('Environment short name, e.g. dev')
param environment string

param location string = resourceGroup().location

@description('Each client gets: storage account, UAMI, access connector, Databricks catalog')
param clients array

@description('Containers created in every client storage account; each also becomes a schema in the client catalog')
param containers array

param skuName string = 'Standard_LRS'

// Name formats (shared with scripts/names.sh)
var naming = loadJsonContent('naming.json')

// ---- Everything for one client lives in modules/client.bicep (isolated per client) ----
module client 'modules/client.bicep' = [for c in clients: {
  name: 'client-${c}'
  params: {
    client: c
    environment: environment
    location: location
    containers: containers
    skuName: skuName
    naming: naming
  }
}]

// Read by scripts/databricks_catalogs.py
output clients array = [for (c, i) in clients: client[i].outputs.info]
