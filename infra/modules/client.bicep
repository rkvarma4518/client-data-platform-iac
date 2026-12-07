@description('Prefix used in all resource names')
param namePrefix string

@description('Client identifier, e.g. acme')
param clientName string

@description('Environment, e.g. dev | test | prod')
param env string

param location string = resourceGroup().location
param tags object = {}

// ---------- Naming ----------
// Target pattern: {name_prefix}_resourcename_{env}
// Storage accounts: 3-24 chars, lowercase letters + digits only (no "_" or "-")
// Containers: lowercase letters, digits, hyphens only (no "_")
// Managed identity: "_" is allowed, so the exact pattern is used
// var identityName = '${namePrefix}_${clientName}_uami_${env}'
var storageAccountName = take(toLower(replace(replace('${namePrefix}${clientName}st${env}', '_', ''), '-', '')), 24)
var accessConnectorName = '${namePrefix}_${clientName}_dbac_${env}'
var containerName = toLower(replace('${namePrefix}_${clientName}_container_${env}', '_', '-'))

// Built-in role: Storage Blob Data Contributor
// var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// ---------- User-assigned managed identity ----------
// resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
//   name: identityName
//   location: location
//   tags: tags
// }

// ---------- Databricks access connector (uses the identity above; referenced by the Unity Catalog storage credential) ----------
resource accessConnector 'Microsoft.Databricks/accessConnectors@2024-05-01' = {
  name: accessConnectorName
  location: location
  tags: tags
  identity: {
    type: 'SystemAssigned'
  }
  properties: {}
}

// ---------- Storage account ----------
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: storageAccountName
  location: location
  tags: union(tags, { client: clientName }) // 'client' tag is used by scripts/databricks_setup.sh for discovery
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    isHnsEnabled: true // ADLS Gen2, required by Databricks Unity Catalog
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    allowSharedKeyAccess: false // force Entra ID (RBAC) auth
  }
}

resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
}

// ---------- Container ----------
resource container 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blobService
  name: containerName
  properties: {
    publicAccess: 'None'
  }
}

// ---------- RBAC: identity -> container (scoped to the container only) ----------
// resource containerRbac 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
//   name: guid(container.id, identity.id, storageBlobDataContributorRoleId)
//   scope: container
//   properties: {
//     principalId: identity.properties.principalId
//     principalType: 'ServicePrincipal'
//     roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
//   }
// }

output clientName string = clientName
output storageAccountName string = storage.name
output containerName string = container.name
// output identityName string = identity.name
output accessConnectorId string = accessConnector.id
// output identityClientId string = identity.properties.clientId
// output identityPrincipalId string = identity.properties.principalId
