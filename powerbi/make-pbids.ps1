<#
.SYNOPSIS
  Lab 6 - writes hdp-serving.pbids: double-click it and Power BI Desktop opens with the
  Synapse serverless connection (server, database hdp_serving, DirectQuery) pre-filled.
#>
$root = Split-Path $PSScriptRoot -Parent
$o = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json
$pbids = @{
    version     = '0.1'
    connections = @(@{
        details = @{ protocol = 'tds'; address = @{ server = $o.synapseServerlessEndpoint; database = 'hdp_serving' } }
        options = @{}
        mode    = 'DirectQuery'
    })
} | ConvertTo-Json -Depth 6
$out = Join-Path $PSScriptRoot 'hdp-serving.pbids'
[IO.File]::WriteAllText($out, $pbids, (New-Object Text.UTF8Encoding $false))   # no BOM: Power BI rejects it
"Written $out -> double-click to open Power BI Desktop"
