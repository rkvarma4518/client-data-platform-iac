using './main.bicep'

param environment = 'dev'
param location = 'eastus'

// One storage account + one UAMI + one access connector + one Databricks catalog per client.
// Add/remove entries and push -> workflows create/update everything.
param clients = [
  'clienta'
  'clientb'
]

// Created in EVERY client storage account, and each becomes a schema (same name)
// in that client's Databricks catalog. Lowercase letters, numbers, hyphens only.
param containers = [
  'log'
  'bronze'
  'silver'
]

// Resource name formats live in infra/naming.json  (preview them: ./scripts/names.sh)
