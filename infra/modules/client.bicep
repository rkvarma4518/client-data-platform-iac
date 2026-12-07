@description('Prefix used in all resource names')
param namePrefix string

@description('Client identifier, e.g. acme')
param clientName string

@description('Environment, e.g. dev | test | prod')
param env string

@description('Name of the shared user-assigned managed identity (deployed in main.bicep)')
param identityName string

@description('Principal ID of the shared user-assigned managed identity')
param identityPrincipalId string

param location string = resourceGroup().location
param tags object = {}

// ---------- Naming ----------
// Storage accounts: 3-24 chars, lowercase letters + digits only
// Containers: lowercase letters, digits, hyphens only
var storageAccountName = take(toLower(replace(replace('${namePrefix}${clientName}st${env}', '_', ''), '-', '')), 24)
var containerName = toLower(replace('${namePrefix}_${clientName}_container_${env}', '_', '-'))

// Built-in role: Storage Blob Data Contributor
var storageBlobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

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

// ---------- RBAC: shared identity -> this client's container only ----------
// Name uses only deploy-time-known values (identityName, not principalId) so it is valid at deployment start.
resource containerRbac 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(container.id, identityName, storageBlobDataContributorRoleId)
  scope: container
  properties: {
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', storageBlobDataContributorRoleId)
  }
}

output clientName string = clientName
output storageAccountName string = storage.name
output containerName string = container.name
