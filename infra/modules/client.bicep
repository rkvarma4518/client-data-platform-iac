// Everything that belongs to ONE client. Nothing here is shared with other clients.
param client string
param environment string
param location string
param containers array
param skuName string
param naming object

// ---------------- names (must match scripts/names.sh) ----------------
var clientKey = toLower(client)

var storageAccountName = take(
  toLower(replace(replace(replace(replace(naming.storageAccount, '{client}', clientKey), '{env}', environment), '-', ''), '_', '')),
  24
)
var uamiName = replace(replace(naming.userAssignedIdentity, '{client}', clientKey), '{env}', environment)
var accessConnectorName = replace(replace(naming.accessConnector, '{client}', clientKey), '{env}', environment)

// Databricks object names: lowercase, '-' -> '_'
var storageCredentialName = toLower(replace(replace(replace(naming.storageCredential, '{client}', clientKey), '{env}', environment), '-', '_'))
var catalogName = toLower(replace(replace(replace(naming.catalog, '{client}', clientKey), '{env}', environment), '-', '_'))

var containerNames = [for c in containers: toLower(c)]

var containerInfo = [for c in containerNames: {
  container: c
  schema: toLower(replace(replace(replace(replace(naming.schema, '{client}', clientKey), '{env}', environment), '{container}', c), '-', '_'))
  externalLocation: toLower(replace(replace(replace(replace(naming.externalLocation, '{client}', clientKey), '{env}', environment), '{container}', c), '-', '_'))
}]

// ---------------- identity + access connector (per client) ----------------
resource uami 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: uamiName
  location: location
}

resource accessConnector 'Microsoft.Databricks/accessConnectors@2024-05-01' = {
  name: accessConnectorName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${uami.id}': {}
    }
  }
  properties: {}
}

// ---------------- storage account + containers + RBAC for THIS client's UAMI only ----------------
module storage 'storage.bicep' = {
  name: 'stg-${clientKey}'
  params: {
    location: location
    storageAccountName: storageAccountName
    containerNames: containerNames
    skuName: skuName
    identityPrincipalId: uami.properties.principalId
  }
}

output info object = {
  client: clientKey
  storageAccount: storage.outputs.storageAccountName
  uamiName: uami.name
  uamiId: uami.id
  uamiClientId: uami.properties.clientId
  accessConnectorName: accessConnector.name
  accessConnectorId: accessConnector.id
  storageCredential: storageCredentialName
  catalog: catalogName
  containers: containerInfo
}
