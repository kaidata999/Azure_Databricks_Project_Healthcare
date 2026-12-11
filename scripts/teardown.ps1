<#
.SYNOPSIS
  Deletes the participant's resource group (and with it the Databricks managed RG).
#>
[CmdletBinding(SupportsShouldProcess)]
param([string]$ResourceGroup)
$root = Split-Path $PSScriptRoot -Parent
if (-not $ResourceGroup) {
    $ResourceGroup = (Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json).resourceGroup
}
if ($PSCmdlet.ShouldProcess($ResourceGroup, 'Delete resource group and everything in it')) {
    az group delete --name $ResourceGroup --yes --no-wait
    Write-Host "Deletion of $ResourceGroup started. Check: az group show -n $ResourceGroup" -ForegroundColor Yellow
}
