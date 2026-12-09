using './main.bicep'

// param environment = 'dev'
// param location = 'eastus'
param environment = readEnvironmentVariable('ENVIRONMENT', 'dev')
param location    = readEnvironmentVariable('LOCATION', 'eastus')

// Client-specific: one storage account + one UAMI + one access connector + one Databricks catalog per client.
// Add/remove entries and push -> workflows create/update everything.
param clients = [
  'clienta'
  'clientb'
]

// container name -> schema name for the CLIENT stacks (every client gets all of these).
// Container: lowercase letters, numbers, hyphens (quote keys that contain a hyphen: 'raw-data': 'raw').
// Schema: lowercase letters, numbers, underscores.
param containerSchemas = {
  log: 'log'
  bronze: 'bronze'
  silver: 'silver'
  final: 'gold'
}

// ---------------- COMMON (shared) stack: completely separate from the clients ----------------
// One storage account + UAMI + access connector + Databricks catalog, with its OWN containers/schemas.
// commonName only feeds the catalog / storage credential / external location names (naming.json).
param commonName = 'common'

// Explicit names (not taken from naming.json) so they can never mix with client names.
// storageAccount: 3-24 lowercase letters/numbers, globally unique.
param commonNames = {
  storageAccount: 'stpicommon${environment}'
  uami: 'common-uami-${environment}'
  accessConnector: 'common-dbac-${environment}'
}

// container name -> schema name for the COMMON stack (its own list; add as many as you need).
param commonContainerSchemas = {
  log: 'log'
  bronze: 'bronze'
  silver: 'silver'
  final: 'gold'
}

// Which resources already exist. CI fills this in (scripts/preflight.sh -> EXISTING_RESOURCES);
// existing resources are used as they are, only missing ones are created. Empty = create everything.
param existing = json(readEnvironmentVariable('EXISTING_RESOURCES', '{}'))

// Resource name formats live in infra/naming.json  (preview them: ./scripts/names.sh)
