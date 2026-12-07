using './main.bicep'

param environment = 'dev'
param namePrefix = 'acme'      // lowercase letters/numbers, keep short (storage names max 24 chars)
param location = 'eastus'

// Client list: add/remove entries and push -> workflows create/update everything
param clients = [
  'clienta'
  'clientb'
]
