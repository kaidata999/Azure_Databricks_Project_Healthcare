// =============================================================================
// Healthcare Data Platform (HDP) - landing zone for the training batch
// Deploys: ADLS Gen2 lake, Key Vault, Log Analytics, Data Factory (+ pipeline),
//          Databricks (+ Unity Catalog access connector), Synapse (serverless),
//          RBAC for managed identities, diagnostics, ADF failure alert, budget.
// Scope:   resource group
// =============================================================================
targetScope = 'resourceGroup'

@description('Azure region. Defaults to the resource group region.')
param location string = resourceGroup().location

@description('Region for Synapse. Some subscriptions cannot create SQL servers in every region (SqlServerRegionDoesNotAllowProvisioning); pick an allowed one.')
param synapseLocation string = location

@description('Region for Databricks. Must have a Unity Catalog metastore in the account.')
param databricksLocation string = location

@allowed(['dev', 'test', 'prod'])
param env string = 'dev'

@description('Participant initials or short id, 2-6 lowercase letters/digits. Keeps names unique per participant.')
@minLength(2)
@maxLength(6)
param suffix string

@description('Email that receives budget and pipeline-failure alerts.')
param ownerEmail string

@description('Object id of the person deploying (az ad signed-in-user show --query id -o tsv). Gets data + Key Vault access and Synapse admin.')
param deployerObjectId string

@description('Public IP allowed to reach the Synapse SQL endpoints. Empty = no client firewall rule.')
param allowedClientIp string = ''

/*
@description('Monthly budget for the resource group in the billing currency.')
param budgetAmount int = 20
*/

@allowed(['trial', 'premium'])
@description('trial = Premium features with free DBUs for 14 days (you still pay for VMs). Use premium after that.')
param databricksSku string = 'trial'

@description('Databricks secure cluster connectivity. false = no NAT gateway (cheapest, demo only).')
param enableNoPublicIp bool = false

/*
@description('First day of the current month; used as the budget start date.')
param budgetStartDate string = utcNow('yyyy-MM-01')
*/

@secure()
@description('Synapse SQL admin password. Not used for login (Entra-only auth), but required at creation. Stored in Key Vault.')
param synapseSqlAdminPassword string = '${newGuid()}Aa1!'

// ----------------------------------------------------------------------------
// Naming and tags
// ----------------------------------------------------------------------------
var workload = 'hdp'
var base = '${workload}-${env}-${suffix}'
var u = take(uniqueString(resourceGroup().id), 6)

var names = {
  law: 'log-${base}'
  storage: take('st${workload}${env}${suffix}${u}', 24)
  keyVault: take('kv-${base}-${u}', 24)
  adf: 'adf-${base}-${u}'
  dbx: 'dbw-${base}'
  dbxConnector: 'dbac-${base}'
  dbxManagedRg: 'rg-${base}-dbx-managed'
  synapse: 'syn-${base}-${u}'
  actionGroup: 'ag-${base}'
}

var tags = {
  workload: workload
  env: env
  owner: ownerEmail
  costCenter: 'training'
  dataClass: 'phi-synthetic'
}

var lakeContainers = ['landing', 'bronze', 'silver', 'gold', 'synapse']

// Built-in role definition ids
var roles = {
  storageBlobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
  keyVaultSecretsOfficer: 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
  keyVaultSecretsUser: '4633458b-17de-408a-b874-0445c86b69e6'
}

// ----------------------------------------------------------------------------
// Monitoring
// ----------------------------------------------------------------------------
resource law 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: names.law
  location: location
  tags: tags
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30 // first 31 days of retention are free
    workspaceCapping: { dailyQuotaGb: json('0.1') } // demo cost cap: stops ingestion after 100 MB/day
  }
}

// ----------------------------------------------------------------------------
// Data lake (ADLS Gen2)
// ----------------------------------------------------------------------------
resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: names.storage
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: { name: 'Standard_LRS' }
  properties: {
    isHnsEnabled: true
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false // Entra ID only - no account keys or SAS
    defaultToOAuthAuthentication: true
    accessTier: 'Hot'
    publicNetworkAccess: 'Enabled' // Lab 2 discusses private endpoints for production
  }
}

resource blobSvc 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
  properties: {
    deleteRetentionPolicy: { enabled: true, days: 7 }
    containerDeleteRetentionPolicy: { enabled: true, days: 7 }
  }
}

resource containers 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = [
  for c in lakeContainers: {
    parent: blobSvc
    name: c
    properties: { publicAccess: 'None' }
  }
]

resource storageDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-to-law'
  scope: blobSvc
  properties: {
    workspaceId: law.id
    logs: [{ categoryGroup: 'allLogs', enabled: true }] // StorageRead/Write/Delete -> StorageBlobLogs
    metrics: [{ category: 'Transaction', enabled: true }]
  }
}

// ----------------------------------------------------------------------------
// Key Vault (RBAC mode)
// ----------------------------------------------------------------------------
resource kv 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: names.keyVault
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: 7 // short for training; use 90 + purge protection in prod
    publicNetworkAccess: 'Enabled'
  }
}

resource kvSynapseSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: kv
  name: 'synapse-sql-admin-password'
  properties: { value: synapseSqlAdminPassword }
}

resource kvLakeSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: kv
  name: 'lake-storage-account-name'
  properties: { value: storage.name }
}

resource kvDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-to-law'
  scope: kv
  properties: {
    workspaceId: law.id
    logs: [{ categoryGroup: 'audit', enabled: true }]
  }
}

// ----------------------------------------------------------------------------
// Azure Data Factory + ingestion pipeline (landing -> bronze)
// ----------------------------------------------------------------------------
resource adf 'Microsoft.DataFactory/factories@2018-06-01' = {
  name: names.adf
  location: location
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {}
}

resource adfLsLake 'Microsoft.DataFactory/factories/linkedservices@2018-06-01' = {
  parent: adf
  name: 'ls_adls_lake'
  properties: {
    type: 'AzureBlobFS'
    description: 'Data lake via ADF system-assigned managed identity'
    typeProperties: {
      url: 'https://${storage.name}.dfs.${environment().suffixes.storage}'
    }
  }
}

resource adfDsBinary 'Microsoft.DataFactory/factories/datasets@2018-06-01' = {
  parent: adf
  name: 'ds_adls_binary'
  properties: {
    type: 'Binary'
    linkedServiceName: { referenceName: adfLsLake.name, type: 'LinkedServiceReference' }
    parameters: {
      container: { type: 'String' }
      folder: { type: 'String' }
    }
    typeProperties: {
      location: {
        type: 'AzureBlobFSLocation'
        fileSystem: { value: '@dataset().container', type: 'Expression' }
        folderPath: { value: '@dataset().folder', type: 'Expression' }
      }
    }
  }
}

resource adfPipeline 'Microsoft.DataFactory/factories/pipelines@2018-06-01' = {
  parent: adf
  name: 'pl_ingest_landing_to_bronze'
  properties: {
    description: 'Copies each source folder in landing to bronze/<source>/ingest_date=<yyyy-MM-dd>/ unchanged.'
    parameters: {
      sources: { type: 'Array', defaultValue: ['ehr_csv', 'ehr_fhir', 'claims', 'reference'] }
      ingestDate: { type: 'String', defaultValue: '' }
    }
    variables: {}
    activities: [
      {
        name: 'ForEachSource'
        type: 'ForEach'
        typeProperties: {
          items: { value: '@pipeline().parameters.sources', type: 'Expression' }
          isSequential: false
          batchCount: 4
          activities: [
            {
              name: 'CopyLandingToBronze'
              type: 'Copy'
              policy: { timeout: '0.02:00:00', retry: 2, retryIntervalInSeconds: 60 }
              inputs: [
                {
                  referenceName: adfDsBinary.name
                  type: 'DatasetReference'
                  parameters: { container: 'landing', folder: { value: '@item()', type: 'Expression' } }
                }
              ]
              outputs: [
                {
                  referenceName: adfDsBinary.name
                  type: 'DatasetReference'
                  parameters: {
                    container: 'bronze'
                    folder: {
                      value: '@concat(item(), \'/ingest_date=\', if(empty(pipeline().parameters.ingestDate), formatDateTime(pipeline().TriggerTime, \'yyyy-MM-dd\'), pipeline().parameters.ingestDate))'
                      type: 'Expression'
                    }
                  }
                }
              ]
              typeProperties: {
                source: {
                  type: 'BinarySource'
                  storeSettings: { type: 'AzureBlobFSReadSettings', recursive: true }
                }
                sink: {
                  type: 'BinarySink'
                  storeSettings: { type: 'AzureBlobFSWriteSettings', copyBehavior: 'PreserveHierarchy' }
                }
              }
            }
          ]
        }
      }
    ]
  }
}

// Created in the Stopped state; Lab 4 starts it.
resource adfTrigger 'Microsoft.DataFactory/factories/triggers@2018-06-01' = {
  parent: adf
  name: 'tr_daily_0200'
  properties: {
    type: 'ScheduleTrigger'
    typeProperties: {
      recurrence: {
        frequency: 'Day'
        interval: 1
        startTime: '2026-01-01T02:00:00Z'
        timeZone: 'UTC'
      }
    }
    pipelines: [
      { pipelineReference: { referenceName: adfPipeline.name, type: 'PipelineReference' }, parameters: {} }
    ]
  }
}

resource adfDiag 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-to-law'
  scope: adf
  properties: {
    workspaceId: law.id
    logAnalyticsDestinationType: 'Dedicated'
    logs: [{ categoryGroup: 'allLogs', enabled: true }]
    metrics: [{ category: 'AllMetrics', enabled: true }]
  }
}

// ----------------------------------------------------------------------------
// Azure Databricks + Unity Catalog access connector
// ----------------------------------------------------------------------------
resource dbxConnector 'Microsoft.Databricks/accessConnectors@2024-05-01' = {
  name: names.dbxConnector
  location: databricksLocation
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {}
}

resource dbx 'Microsoft.Databricks/workspaces@2024-05-01' = {
  name: names.dbx
  location: databricksLocation
  tags: tags
  sku: { name: databricksSku } // Unity Catalog needs Premium (trial = Premium with free DBUs)
  properties: {
    managedResourceGroupId: subscriptionResourceId('Microsoft.Resources/resourceGroups', names.dbxManagedRg)
    parameters: {
      // Demo cost saving: with secure cluster connectivity (No Public IP) on the default VNet,
      // Azure creates an always-on NAT gateway (~USD 1/day even when no cluster runs).
      // Set to true for production, ideally with VNet injection.
      enableNoPublicIp: { value: enableNoPublicIp }
    }
  }
}

// ----------------------------------------------------------------------------
// Azure Synapse Analytics (serverless SQL only - no dedicated pool)
// ----------------------------------------------------------------------------

/* ---------------Synapse service is reached limit in my subscription group, wont use it in this lab----------
resource synapse 'Microsoft.Synapse/workspaces@2021-06-01' = {
  name: names.synapse
  location: synapseLocation
  tags: tags
  identity: { type: 'SystemAssigned' }
  properties: {
    defaultDataLakeStorage: {
      accountUrl: 'https://${storage.name}.dfs.${environment().suffixes.storage}'
      filesystem: 'synapse'
      resourceId: storage.id
      createManagedPrivateEndpoint: false
    }
    sqlAdministratorLogin: 'sqladminhdp'
    sqlAdministratorLoginPassword: synapseSqlAdminPassword
    azureADOnlyAuthentication: true
    cspWorkspaceAdminProperties: {
      initialWorkspaceAdminObjectId: deployerObjectId
    }
    publicNetworkAccess: 'Enabled'
  }
  dependsOn: [containers]
}

resource synFwAzure 'Microsoft.Synapse/workspaces/firewallRules@2021-06-01' = {
  parent: synapse
  name: 'AllowAllWindowsAzureIps'
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

resource synFwClient 'Microsoft.Synapse/workspaces/firewallRules@2021-06-01' = if (!empty(allowedClientIp)) {
  parent: synapse
  name: 'AllowDeployerClientIp'
  properties: { startIpAddress: allowedClientIp, endIpAddress: allowedClientIp }
}
*/

// ----------------------------------------------------------------------------
// RBAC - least privilege, identities only
// ----------------------------------------------------------------------------
var blobContributorRoleId = subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.storageBlobDataContributor)

resource lakeRbacAdf 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, 'adf', roles.storageBlobDataContributor)
  scope: storage
  properties: { roleDefinitionId: blobContributorRoleId, principalId: adf.identity.principalId, principalType: 'ServicePrincipal' }
}
/*
resource lakeRbacSynapse 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, 'syn', roles.storageBlobDataContributor)
  scope: storage
  properties: { roleDefinitionId: blobContributorRoleId, principalId: synapse.identity.principalId, principalType: 'ServicePrincipal' }
}
*/

resource lakeRbacDbx 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, 'dbx', roles.storageBlobDataContributor)
  scope: storage
  properties: { roleDefinitionId: blobContributorRoleId, principalId: dbxConnector.identity.principalId, principalType: 'ServicePrincipal' }
}

resource lakeRbacDeployer 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, 'deployer', roles.storageBlobDataContributor)
  scope: storage
  properties: { roleDefinitionId: blobContributorRoleId, principalId: deployerObjectId, principalType: 'User' }
}

resource kvRbacDeployer 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kv.id, 'deployer', roles.keyVaultSecretsOfficer)
  scope: kv
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.keyVaultSecretsOfficer)
    principalId: deployerObjectId
    principalType: 'User'
  }
}

resource kvRbacAdf 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(kv.id, 'adf', roles.keyVaultSecretsUser)
  scope: kv
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.keyVaultSecretsUser)
    principalId: adf.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

// ----------------------------------------------------------------------------
// Alerting + cost guardrail
// ----------------------------------------------------------------------------
resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: names.actionGroup
  location: 'global'
  tags: tags
  properties: {
    groupShortName: 'hdpalerts'
    enabled: true
    emailReceivers: [{ name: 'owner', emailAddress: ownerEmail, useCommonAlertSchema: true }]
  }
}

resource adfFailedAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: 'alert-adf-failed-runs-${base}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Any failed ADF pipeline run in the last 15 minutes'
    severity: 2
    enabled: true
    scopes: [adf.id]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'FailedRuns'
          criterionType: 'StaticThresholdCriterion'
          metricName: 'PipelineFailedRuns'
          operator: 'GreaterThan'
          threshold: 0
          timeAggregation: 'Total'
        }
      ]
    }
    actions: [{ actionGroupId: actionGroup.id }]
  }
}
/*
resource budget 'Microsoft.Consumption/budgets@2023-11-01' = {
  name: 'budget-${base}'
  properties: {
    category: 'Cost'
    amount: budgetAmount
    timeGrain: 'Monthly'
    timePeriod: { startDate: budgetStartDate }
    notifications: {
      actual50: { enabled: true, operator: 'GreaterThanOrEqualTo', threshold: 50, thresholdType: 'Actual', contactEmails: [ownerEmail] }
      actual80: { enabled: true, operator: 'GreaterThanOrEqualTo', threshold: 80, thresholdType: 'Actual', contactEmails: [ownerEmail] }
      forecast100: { enabled: true, operator: 'GreaterThanOrEqualTo', threshold: 100, thresholdType: 'Forecasted', contactEmails: [ownerEmail] }
    }
  }
}
*/


// ----------------------------------------------------------------------------
// Outputs used by later labs
// ----------------------------------------------------------------------------
output storageAccountName string = storage.name
output keyVaultName string = kv.name
output dataFactoryName string = adf.name
output databricksWorkspaceUrl string = 'https://${dbx.properties.workspaceUrl}'
output databricksAccessConnectorId string = dbxConnector.id
//output synapseWorkspaceName string = synapse.name
//output synapseServerlessEndpoint string = '${synapse.name}-ondemand.sql.azuresynapse.net'
output logAnalyticsWorkspaceName string = law.name
