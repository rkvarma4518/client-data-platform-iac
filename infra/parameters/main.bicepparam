using '../main.bicep'

param namePrefix = 'myorg'
param env = 'dev'
param location = 'centralindia'

// Add / remove clients here; each one gets its own isolated set of resources
param clients = [
  'clienta'
  'clientb'
]
