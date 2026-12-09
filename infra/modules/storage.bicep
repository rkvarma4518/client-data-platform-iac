param location string
param storageAccountName string
param containerNames array
param skuName string
param identityPrincipalId string

@description('true = the storage account is already there: use it as it is (not created, not modified)')
param storageExists bool = false

@description('Containers that already exist in the storage account (only the missing ones are created)')
param existingContainers array = []

@description('true = the identity already has Blob Data Contributor on the account: do not add it again')
param blobRoleExists bool = false

// Storage Blob Data Contributor
var blobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// Created only if missing
resource saNew 'Microsoft.Storage/storageAccounts@2023-05-01' = if (!storageExists) {
  name: storageAccountName
  location: location
  kind: 'StorageV2'
  sku: { name: skuName }
  properties: {
    isHnsEnabled: true               // ADLS Gen2, required for Unity Catalog
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    allowSharedKeyAccess: false
  }
}

// Handle to the account whether it was just created or already existed
resource sa 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: storageAccountName
}

// Not deployed: the 'default' blob service already exists on every account, and re-PUTting it
// could reset settings (e.g. soft-delete) of an account we are only reusing.
resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' existing = {
  parent: sa
  name: 'default'
}

var containersToCreate = filter(containerNames, name => !contains(existingContainers, name))

resource container 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [for name in containersToCreate: {
  parent: blobService
  name: name
  dependsOn: [
    saNew
  ]
}]

resource roleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!blobRoleExists) {
  name: guid(sa.id, identityPrincipalId, blobDataContributorRoleId)
  scope: sa
  dependsOn: [
    saNew
  ]
  properties: {
    principalId: identityPrincipalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributorRoleId)
  }
}

output storageAccountName string = storageAccountName
