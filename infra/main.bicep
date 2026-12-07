targetScope = 'resourceGroup'

@description('Prefix used in all resource names')
param namePrefix string

@description('Environment, e.g. dev | test | prod')
param env string

@description('List of client names. Each gets its own storage account and container.')
param clients array

param location string = resourceGroup().location

var tags = {
  environment: env
  managedBy: 'bicep'
}

// ---------- Naming (must match scripts/names.sh) ----------
var identityName = '${namePrefix}_uami_${env}'
var accessConnectorName = '${namePrefix}_dbac_${env}'

// ---------- ONE shared user-assigned managed identity for all storage accounts ----------
resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: identityName
  location: location
  tags: tags
}

// ---------- ONE shared Databricks access connector (uses the identity above) ----------
resource accessConnector 'Microsoft.Databricks/accessConnectors@2024-05-01' = {
  name: accessConnectorName
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identity.id}': {}
    }
  }
  properties: {}
}

// ---------- Per-client storage ----------
module clientResources 'modules/client.bicep' = [for client in clients: {
  name: 'client-${client}-${env}'
  params: {
    namePrefix: namePrefix
    clientName: client
    env: env
    location: location
    tags: tags
    identityName: identity.name
    identityPrincipalId: identity.properties.principalId
  }
}]

output identityName string = identity.name
output identityClientId string = identity.properties.clientId
output accessConnectorId string = accessConnector.id
output clients array = [for (client, i) in clients: {
  client: client
  storageAccountName: clientResources[i].outputs.storageAccountName
  containerName: clientResources[i].outputs.containerName
}]
