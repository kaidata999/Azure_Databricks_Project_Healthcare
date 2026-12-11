<#
.SYNOPSIS
  Lab 6 - runs a .sql file against the Synapse serverless SQL endpoint using your
  Entra ID sign-in (az login). No SQL tools, passwords or keys needed.
  Replaces <storage_account> with the value from outputs.json and splits on GO.

.EXAMPLE
  ./scripts/run-synapse-sql.ps1                                    # creates views + smoke tests
  ./scripts/run-synapse-sql.ps1 -SqlFile sql/my_query.sql -Database hdp_serving
#>
[CmdletBinding()]
param(
    [string]$SqlFile = (Join-Path (Split-Path $PSScriptRoot -Parent) 'sql/synapse_serverless_gold_views.sql'),
    [string]$Database = 'master'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$o = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json

$ErrorActionPreference = 'Continue'   # az writes warnings to stderr (Windows PowerShell 5.1)
for ($i = 1; $i -le 3 -and -not $token; $i++) {   # retry: flaky networks drop the token call
    $token = az account get-access-token --resource https://database.windows.net/ --query accessToken -o tsv 2>$null
    if (-not $token) { Start-Sleep -Seconds 5 }
}
$ErrorActionPreference = 'Stop'
if (-not $token) { throw 'Could not get a SQL access token. Run az login first.' }

$sql = (Get-Content $SqlFile -Raw).Replace('<storage_account>', $o.storageAccountName)
$batches = [regex]::Split($sql, '(?im)^\s*GO\s*$') | Where-Object { $_ -match '\S' -and ($_ -replace '(?m)^\s*--.*$', '') -match '\S' }

$conn = New-Object System.Data.SqlClient.SqlConnection
$conn.ConnectionString = "Server=tcp:$($o.synapseServerlessEndpoint),1433;Database=$Database;Encrypt=True;TrustServerCertificate=False;Connection Timeout=60"
$conn.AccessToken = $token
$conn.Open()
Write-Host "Connected to $($o.synapseServerlessEndpoint) as your Entra identity. Running $($batches.Count) batches..."
try {
    $n = 0
    foreach ($b in $batches) {
        $n++
        $cmd = $conn.CreateCommand(); $cmd.CommandText = $b; $cmd.CommandTimeout = 300
        $first = (($b -split "`n") | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*--' } | Select-Object -First 1).Trim()
        if ($b -match '(?is)^\s*(--[^\n]*\n|\s)*SELECT') {
            $ds = New-Object System.Data.DataSet
            [void](New-Object System.Data.SqlClient.SqlDataAdapter $cmd).Fill($ds)
            Write-Host "`n[$n] $first" -ForegroundColor Cyan
            foreach ($t in $ds.Tables) { $t | Format-Table -AutoSize | Out-String -Width 200 | Write-Host }
        } else {
            [void]$cmd.ExecuteNonQuery()
            Write-Host ("[{0}] OK  {1}" -f $n, $first.Substring(0, [Math]::Min(90, $first.Length)))
        }
    }
} finally { $conn.Close() }
Write-Host "`nDone." -ForegroundColor Green
