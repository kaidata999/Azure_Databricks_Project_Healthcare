<#
.SYNOPSIS
  Live demo preflight. Run 30 minutes before presenting. Checks everything that can break a
  live demo and, with -Fix, repairs it:
    Azure sign-in | Synapse firewall vs your current IP | free memory | data in the lake |
    ADF trigger state | Databricks job + cluster | Synapse headline query
  -StartCluster also sets the demo cluster to auto-terminate after 60 min and starts it
  (it takes ~7 minutes to start, so do this before the session).

.EXAMPLE
  ./scripts/demo-preflight.ps1 -Fix -StartCluster
#>
[CmdletBinding()]
param([switch]$Fix, [switch]$StartCluster)
$ErrorActionPreference = 'Continue'
$root = Split-Path $PSScriptRoot -Parent
$o = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json
$sub = $null; $ok = 0; $bad = 0
function Pass($m) { Write-Host "  [ OK ] $m" -ForegroundColor Green; $script:ok++ }
function Fail($m) { Write-Host "  [FAIL] $m" -ForegroundColor Red; $script:bad++ }
function Warn($m) { Write-Host "  [WARN] $m" -ForegroundColor Yellow }
function Retry([scriptblock]$b) { for ($i = 0; $i -lt 3; $i++) { $r = & $b; if ($r) { return $r }; Start-Sleep 5 } }

Write-Host "`nLive demo preflight - $(Get-Date -Format 'yyyy-MM-dd HH:mm')`n"

# 1. Azure sign-in
$sub = Retry { az account show --query id -o tsv 2>$null }
$exp = Retry { az account get-access-token --query expiresOn -o tsv 2>$null }
if ($sub -and $exp) { Pass "Signed in to Azure (token valid until $exp)" } else { Fail 'Not signed in. Run: az login --use-device-code'; return }

# 2. Synapse firewall vs current IP
try { $ip = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10).Trim() } catch { $ip = $null }
$rule = Retry { az synapse workspace firewall-rule show -g $o.resourceGroup --workspace-name $o.synapseWorkspaceName -n AllowDeployerClientIp --query startIpAddress -o tsv 2>$null }
if ($ip -and $rule -eq $ip) { Pass "Synapse firewall allows your IP ($ip)" }
elseif ($Fix -and $ip) {
    az synapse workspace firewall-rule create -g $o.resourceGroup --workspace-name $o.synapseWorkspaceName -n AllowDeployerClientIp --start-ip-address $ip --end-ip-address $ip -o none 2>$null
    if ($LASTEXITCODE -eq 0) { Pass "Synapse firewall updated: $rule -> $ip" } else { Fail 'Could not update Synapse firewall rule' }
} else { Fail "Synapse firewall has $rule but your IP is $ip (rerun with -Fix)" }

# 3. Free memory (Java, az and Power BI all failed at ~0.1 GB free during the build)
$freeGb = (Get-CimInstance Win32_OperatingSystem).FreeVirtualMemory / 1MB
if ($freeGb -ge 2) { Pass ("Free virtual memory {0:N1} GB" -f $freeGb) }
else { Warn ("Only {0:N1} GB virtual memory free. Close OneDrive, spare browser tabs, Outlook before presenting." -f $freeGb) }

# 4. Data in the lake
foreach ($c in 'landing', 'bronze') {
    $n = Retry { az storage blob list --account-name $o.storageAccountName --auth-mode login -c $c --num-results 5000 --query "length([?properties.contentLength > ``0``])" -o tsv 2>$null }
    if ([int]$n -ge 110) { Pass "$c container has $n files" } else { Fail "$c container has only $n files (expected 110+)" }
}

# 5. ADF schedule should be off for a demo (we trigger runs by hand)
$base = "https://management.azure.com/subscriptions/$sub/resourceGroups/$($o.resourceGroup)/providers/Microsoft.DataFactory/factories/$($o.dataFactoryName)"
$trig = Retry { az rest --method get --url "$base/triggers/tr_daily_0200?api-version=2018-06-01" --query properties.runtimeState -o tsv 2>$null }
if ($trig -eq 'Stopped') { Pass 'ADF daily trigger is stopped (runs are started live)' } else { Warn "ADF daily trigger is $trig" }

# 6. Databricks job + cluster
$dbxToken = Retry { az account get-access-token --resource 2ff814a6-3304-4ab8-85cb-cd0e6f879c1d --query accessToken -o tsv 2>$null }
$H = @{ Authorization = "Bearer $dbxToken" }; $U = $o.databricksWorkspaceUrl
function Dbx($m, $p, $b) { try { if ($b) { Invoke-RestMethod -Method $m -Uri "$U$p" -Headers $H -Body ($b | ConvertTo-Json -Depth 8 -Compress) -ContentType 'application/json' } else { Invoke-RestMethod -Method $m -Uri "$U$p" -Headers $H } } catch { $null } }
$job = (Dbx GET '/api/2.1/jobs/list?name=hdp-medallion').jobs | Select-Object -First 1
if ($job) { Pass "Databricks job 'hdp-medallion' exists (id $($job.job_id))" } else { Fail "Databricks job 'hdp-medallion' missing" }
$cl = (Dbx GET '/api/2.1/clusters/list').clusters | Where-Object cluster_name -eq 'hdp-demo-single-node' | Select-Object -First 1
if (-not $cl) { Fail 'Demo cluster hdp-demo-single-node not found' }
else {
    if ($StartCluster) {
        if ($cl.autotermination_minutes -ne 60 -and $cl.state -eq 'TERMINATED') {
            $spec = Get-Content (Join-Path $root 'databricks/cluster-demo.json') -Raw | ConvertFrom-Json
            $spec.autotermination_minutes = 60
            $spec | Add-Member -NotePropertyName cluster_id -NotePropertyValue $cl.cluster_id
            $spec | Add-Member -NotePropertyName single_user_name -NotePropertyValue $cl.single_user_name
            [void](Dbx POST '/api/2.1/clusters/edit' $spec)
        }
        if ($cl.state -eq 'TERMINATED') { [void](Dbx POST '/api/2.1/clusters/start' @{ cluster_id = $cl.cluster_id }); Pass 'Demo cluster starting (ready in ~7 min, auto-terminates after 60 idle min)' }
        else { Pass "Demo cluster is $($cl.state)" }
    } elseif ($cl.state -eq 'RUNNING') { Pass 'Demo cluster is RUNNING' }
    else { Warn "Demo cluster is $($cl.state). Start it ~10 min before segment 4 (-StartCluster)." }
}

# 7. Synapse headline query
$sqlOut = & (Join-Path $PSScriptRoot 'run-synapse-sql.ps1') -SqlFile (Join-Path $root 'sql/demo_check.sql') -Database hdp_serving 6>&1 | Out-String
if ($sqlOut -match '853\s+108\s+12\.7') { Pass 'Synapse returns the headline numbers (853 | 108 | 12.7%)' }
else { Fail "Synapse headline query did not return the expected numbers:`n$sqlOut" }

Write-Host ("`n{0} checks passed, {1} failed." -f $ok, $bad) -ForegroundColor $(if ($bad) { 'Red' } else { 'Green' })
