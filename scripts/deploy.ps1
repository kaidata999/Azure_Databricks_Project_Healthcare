<#
.SYNOPSIS
  Lab 1 - deploys the Healthcare Data Platform landing zone into one resource group.

.EXAMPLE
  ./scripts/deploy.ps1 -Suffix rr -OwnerEmail you@example.com -Location eastus2
  ./scripts/deploy.ps1 -Suffix rr -OwnerEmail you@example.com -WhatIf   # preview only
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{2,6}$')][string]$Suffix,
    [Parameter(Mandatory)][string]$OwnerEmail,
    [string]$Location = 'eastus2',
    [string]$SynapseLocation,   # defaults to -Location; set when that region blocks SQL provisioning
    [ValidateSet('dev', 'test', 'prod')][string]$Env = 'dev',
    [int]$BudgetAmount = 20,
    [string]$SubscriptionId,
    [switch]$WhatIf
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$rg = "rg-hdp-$Env-$Suffix"

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw 'Azure CLI not found. Install with: winget install Microsoft.AzureCLI'
}

# 1. Sign in and select subscription
$account = az account show 2>$null | ConvertFrom-Json
if (-not $account) { az login | Out-Null; $account = az account show | ConvertFrom-Json }
if ($SubscriptionId) { az account set --subscription $SubscriptionId; $account = az account show | ConvertFrom-Json }
Write-Host "Subscription: $($account.name) ($($account.id))" -ForegroundColor Cyan

# 2. Register resource providers used by the platform (idempotent)
$providers = 'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.DataFactory', 'Microsoft.Databricks',
             'Microsoft.Synapse', 'Microsoft.OperationalInsights', 'Microsoft.Insights', 'Microsoft.Consumption'
foreach ($p in $providers) { az provider register --namespace $p --only-show-errors | Out-Null }

# 3. Gather deployer identity and client IP (for the Synapse firewall)
$deployerObjectId = az ad signed-in-user show --query id -o tsv
try { $clientIp = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10).Trim() } catch { $clientIp = '' }
Write-Host "Deployer object id: $deployerObjectId | Client IP: $clientIp"

# 4. Resource group with tags
az group create --name $rg --location $Location `
    --tags workload=hdp env=$Env owner=$OwnerEmail costCenter=training dataClass=phi-synthetic `
    --only-show-errors | Out-Null

# 5. Deploy (or preview) the Bicep template
$params = @(
    "suffix=$Suffix", "env=$Env", "ownerEmail=$OwnerEmail", "deployerObjectId=$deployerObjectId",
    "allowedClientIp=$clientIp", "budgetAmount=$BudgetAmount",
    "synapseLocation=$(if ($SynapseLocation) { $SynapseLocation } else { $Location })"
)
$template = Join-Path $root 'infra/main.bicep'

if ($WhatIf) {
    az deployment group what-if --resource-group $rg --template-file $template --parameters $params
    return
}

$deploymentName = "hdp-$(Get-Date -Format yyyyMMddHHmm)"
$out = az deployment group create --resource-group $rg --name $deploymentName `
    --template-file $template --parameters $params --query properties.outputs -o json | ConvertFrom-Json

# 6. Save outputs for later labs
$outputs = [ordered]@{ resourceGroup = $rg; location = $Location }
$out.PSObject.Properties | ForEach-Object { $outputs[$_.Name] = $_.Value.value }
$outputs | ConvertTo-Json | Set-Content -Path (Join-Path $root 'outputs.json') -Encoding utf8
Write-Host "`nDeployment complete. Outputs saved to outputs.json:" -ForegroundColor Green
$outputs | Format-Table -AutoSize | Out-String | Write-Host
