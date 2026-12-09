// One complete stack: used for EACH client and, once, for the shared "common" stack.
// Nothing here is shared between stacks.
//
// Reuse of existing resources: `existing` (written by scripts/preflight.sh) says what is already
// in the resource group. Those resources are only REFERENCED - never re-created or modified.
param client string
param environment string
param location string
param containerSchemas object
param skuName string
param naming object

@description('Optional explicit names { storageAccount, uami, accessConnector } instead of the naming.json formats (used by the common stack)')
param nameOverrides object = {}

@description('{ storageAccount, uami, accessConnector, blobRole: bool, containers: string[] } - what already exists for this stack')
param existing object = {}

// ---------------- what already exists ----------------
var storageExists = existing.?storageAccount ?? false
var uamiExists = existing.?uami ?? false
var accessConnectorExists = existing.?accessConnector ?? false
var blobRoleExists = existing.?blobRole ?? false
var existingContainers = existing.?containers ?? []

// ---------------- names (must match scripts/names.sh) ----------------
var clientKey = toLower(client)

var storageAccountName = nameOverrides.?storageAccount ?? take(
  toLower(replace(replace(replace(replace(naming.storageAccount, '{client}', clientKey), '{env}', environment), '-', ''), '_', '')),
  24
)
var uamiName = nameOverrides.?uami ?? replace(replace(naming.userAssignedIdentity, '{client}', clientKey), '{env}', environment)
var accessConnectorName = nameOverrides.?accessConnector ?? replace(replace(naming.accessConnector, '{client}', clientKey), '{env}', environment)

// Databricks object names: lowercase, '-' -> '_'
var storageCredentialName = toLower(replace(replace(replace(naming.storageCredential, '{client}', clientKey), '{env}', environment), '-', '_'))
var catalogName = toLower(replace(replace(replace(naming.catalog, '{client}', clientKey), '{env}', environment), '-', '_'))

// container -> schema pairs from the containerSchemas object
var containerInfo = [for item in items(containerSchemas): {
  container: toLower(item.key)
  schema: toLower(replace(string(item.value), '-', '_'))
  externalLocation: toLower(replace(replace(replace(replace(naming.externalLocation, '{client}', clientKey), '{env}', environment), '{container}', toLower(item.key)), '-', '_'))
}]

var containerNames = [for item in containerInfo: item.container]

// ---------------- identity (create only if missing) ----------------
resource uamiNew 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = if (!uamiExists) {
  name: uamiName
  location: location
}

resource uamiOld 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: uamiName
}

var uamiId = uamiExists ? uamiOld.id : uamiNew.id
var uamiPrincipalId = uamiExists ? uamiOld.properties.principalId : uamiNew!.properties.principalId
var uamiClientId = uamiExists ? uamiOld.properties.clientId : uamiNew!.properties.clientId

// ---------------- access connector (create only if missing) ----------------
resource accessConnectorNew 'Microsoft.Databricks/accessConnectors@2024-05-01' = if (!accessConnectorExists) {
  name: accessConnectorName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${uamiId}': {}
    }
  }
  properties: {}
}

resource accessConnectorOld 'Microsoft.Databricks/accessConnectors@2024-05-01' existing = {
  name: accessConnectorName
}

var accessConnectorId = accessConnectorExists ? accessConnectorOld.id : accessConnectorNew.id

// ---------------- storage account + containers + RBAC for THIS stack's UAMI only ----------------
module storage 'storage.bicep' = {
  name: 'stg-${clientKey}'
  params: {
    location: location
    storageAccountName: storageAccountName
    containerNames: containerNames
    skuName: skuName
    identityPrincipalId: uamiPrincipalId
    storageExists: storageExists
    existingContainers: existingContainers
    blobRoleExists: blobRoleExists
  }
}

output info object = {
  client: clientKey
  storageAccount: storage.outputs.storageAccountName
  uamiName: uamiName
  uamiId: uamiId
  uamiClientId: uamiClientId
  accessConnectorName: accessConnectorName
  accessConnectorId: accessConnectorId
  storageCredential: storageCredentialName
  catalog: catalogName
  containers: containerInfo
}
