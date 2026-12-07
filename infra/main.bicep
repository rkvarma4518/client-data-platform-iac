targetScope = 'resourceGroup'

@description('Prefix used in all resource names')
param namePrefix string

@description('Environment, e.g. dev | test | prod')
param env string

@description('List of client names. Each gets its own storage account, container and managed identity.')
param clients array

param location string = resourceGroup().location

var tags = {
  environment: env
  managedBy: 'bicep'
}

module clientResources 'modules/client.bicep' = [for client in clients: {
  name: 'client-${client}-${env}'
  params: {
    namePrefix: namePrefix
    clientName: client
    env: env
    location: location
    tags: tags
  }
}]

output clients array = [for (client, i) in clients: {
  client: client
  storageAccountName: clientResources[i].outputs.storageAccountName
  containerName: clientResources[i].outputs.containerName
//   identityName: clientResources[i].outputs.identityName
//   identityClientId: clientResources[i].outputs.identityClientId
}]
