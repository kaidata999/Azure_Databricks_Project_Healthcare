<#
.SYNOPSIS
  Lab 7 - runs every query in monitoring/queries.kql against the platform's Log Analytics
  workspace and prints the results. Uses your az login; no portal needed.
#>
[CmdletBinding()]
param([string]$KqlFile = (Join-Path $PSScriptRoot 'queries.kql'), [int]$MaxRows = 10)
$ErrorActionPreference = 'Continue'   # az writes warnings to stderr (Windows PowerShell 5.1)
$root = Split-Path $PSScriptRoot -Parent
$o = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json
$wsId = az monitor log-analytics workspace show -g $o.resourceGroup -n $o.logAnalyticsWorkspaceName --query customerId -o tsv 2>$null
if (-not $wsId) { throw 'Log Analytics workspace not found (check az login and outputs.json)' }

# Each query starts with a '// N. title' line
$blocks = [regex]::Split((Get-Content $KqlFile -Raw), '(?m)^(?=// \d+\.)') | Where-Object { $_ -match '^// \d+\.' }
foreach ($b in $blocks) {
    $title = ($b -split "`n")[0].TrimStart('/', ' ').Trim()
    $query = (($b -split "`n") | Where-Object { $_ -notmatch '^\s*//' }) -join "`n"
    $bodyFile = New-TemporaryFile
    [IO.File]::WriteAllText($bodyFile, (@{ query = $query; timespan = 'P7D' } | ConvertTo-Json -Compress))
    $raw = $null
    for ($i = 1; $i -le 3 -and -not $raw; $i++) {
        $raw = az rest --method post --url "https://api.loganalytics.io/v1/workspaces/$wsId/query" `
            --resource 'https://api.loganalytics.io' --body "@$bodyFile" 2>$null
        if (-not $raw) { Start-Sleep 5 }
    }
    Remove-Item $bodyFile
    Write-Host "`n== $title" -ForegroundColor Cyan
    if (-not $raw) { Write-Host '  (query failed - network or table not created yet)'; continue }
    $t = ($raw | ConvertFrom-Json).tables[0]
    if ($t.rows.Count -eq 0) { Write-Host '  0 rows'; continue }
    $cols = $t.columns.name
    $t.rows | Select-Object -First $MaxRows | ForEach-Object {
        $r = $_; $obj = [ordered]@{}; for ($c = 0; $c -lt $cols.Count; $c++) {
            $v = "$($r[$c])"; $obj[$cols[$c]] = if ($v.Length -gt 60) { $v.Substring(0, 57) + '...' } else { $v } }
        [pscustomobject]$obj
    } | Format-Table -AutoSize | Out-String -Width 220 | Write-Host
    if ($t.rows.Count -gt $MaxRows) { Write-Host "  ($($t.rows.Count) rows, first $MaxRows shown)" }
}
