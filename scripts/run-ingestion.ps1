<#
.SYNOPSIS
  Lab 4 - starts pl_ingest_landing_to_bronze in Data Factory and waits for it to finish.

.EXAMPLE
  ./scripts/run-ingestion.ps1                                   # all sources
  ./scripts/run-ingestion.ps1 -Sources ehr_csv,claims,reference # CSV sources only
#>
[CmdletBinding()]
param(
    [string[]]$Sources = @('ehr_csv', 'ehr_fhir', 'claims', 'reference'),
    [string]$IngestDate = ''
)
# 'Continue' because az writes warnings to stderr, which Windows PowerShell 5.1 would treat as fatal
# under 'Stop'; failures are caught through $LASTEXITCODE and the run status instead.
$ErrorActionPreference = 'Continue'
$root = Split-Path $PSScriptRoot -Parent
$o = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json
$sub = az account show --query id -o tsv
$base = "https://management.azure.com/subscriptions/$sub/resourceGroups/$($o.resourceGroup)/providers/Microsoft.DataFactory/factories/$($o.dataFactoryName)"
$api = 'api-version=2018-06-01'

$body = @{ sources = $Sources; ingestDate = $IngestDate } | ConvertTo-Json -Compress
$bodyFile = New-TemporaryFile
Set-Content -Path $bodyFile -Value $body -Encoding ascii
$runId = az rest --method post --url "$base/pipelines/pl_ingest_landing_to_bronze/createRun?$api" --body "@$bodyFile" --query runId -o tsv
Remove-Item $bodyFile
if ($LASTEXITCODE -ne 0 -or -not $runId) { throw 'Could not start the pipeline run (check az login and outputs.json)' }
Write-Host "Started run $runId for sources: $($Sources -join ', ')"

do {
    Start-Sleep -Seconds 15
    $run = az rest --method get --url "$base/pipelineruns/$($runId)?$api" | ConvertFrom-Json
    Write-Host ("  {0:HH:mm:ss}  {1}" -f (Get-Date), $run.status)
} while ($run.status -in 'Queued', 'InProgress', 'Canceling')

if ($run.status -ne 'Succeeded') { throw "Pipeline run $runId ended as $($run.status): $($run.message)" }

# Show what each copy activity moved
$filter = @{ lastUpdatedAfter = (Get-Date).AddDays(-1).ToString('o'); lastUpdatedBefore = (Get-Date).AddDays(1).ToString('o') } | ConvertTo-Json -Compress
$filterFile = New-TemporaryFile
Set-Content -Path $filterFile -Value $filter -Encoding ascii
$acts = az rest --method post --url "$base/pipelineruns/$runId/queryActivityruns?$api" --body "@$filterFile" 2>$null | ConvertFrom-Json
Remove-Item $filterFile
if (-not $acts) { Write-Warning 'Run succeeded, but copy statistics could not be fetched (network). See ADF Studio > Monitor.' }
$acts.value | Where-Object activityType -eq 'Copy' | ForEach-Object {
    [pscustomobject]@{
        Activity = $_.activityName
        Status   = $_.status
        Files    = $_.output.filesWritten
        MB       = [math]::Round($_.output.dataWritten / 1MB, 1)
        Seconds  = $_.output.copyDuration
    }
} | Format-Table -AutoSize | Out-String | Write-Host
Write-Host "Run $runId succeeded. Check bronze/<source>/ingest_date=<today>/ in the lake." -ForegroundColor Green
