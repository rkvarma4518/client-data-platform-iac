targetScope = 'resourceGroup'

@description('Environment short name, e.g. dev')
param environment string

@description('Prefix for resource names (lowercase letters/numbers)')
param namePrefix string

param location string = resourceGroup().location

@description('One storage account + one container is created per client')
param clients array

param skuName string = 'Standard_LRS'

// ---- Shared identity + access connector (used by ALL storage accounts) ----
resource uami 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${namePrefix}-${environment}-dbx'
  location: location
}

resource accessConnector 'Microsoft.Databricks/accessConnectors@2024-05-01' = {
  name: 'dbac-${namePrefix}-${environment}'
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${uami.id}': {}
    }
  }
  properties: {}
}

// ---- Storage account + container per client ----
module storage 'modules/storage.bicep' = [for client in clients: {
  name: 'stg-${client}'
  params: {
    location: location
    // 3-24 chars, lowercase alphanumeric only
    storageAccountName: take(toLower('${namePrefix}${replace(client, '-', '')}${environment}'), 24)
    containerName: toLower(client)
    skuName: skuName
    identityPrincipalId: uami.properties.principalId
  }
}]

output identityId string = uami.id
output identityClientId string = uami.properties.clientId
output accessConnectorId string = accessConnector.id
output storageAccounts array = [for (client, i) in clients: {
  client: client
  storageAccount: storage[i].outputs.storageAccountName
  container: storage[i].outputs.containerName
}]
