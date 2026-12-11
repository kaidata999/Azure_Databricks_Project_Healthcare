<#
.SYNOPSIS
  Lab 3 - uploads the staged synthetic data to the lake's landing container
  using your Entra ID sign-in (shared keys are disabled on the account).
#>
[CmdletBinding()]
param(
    [string]$DataDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'data/landing'),
    [string[]]$Sources   # e.g. ehr_csv,claims,reference ; default = every folder
)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$outputs = Get-Content (Join-Path $root 'outputs.json') -Raw | ConvertFrom-Json
$account = $outputs.storageAccountName

foreach ($src in Get-ChildItem $DataDir -Directory | Where-Object { -not $Sources -or $_.Name -in $Sources }) {
    # az writes progress to stderr; under 'Stop' Windows PowerShell 5.1 treats that as fatal,
    # so judge each attempt by its exit code and retry on transient network errors.
    $ErrorActionPreference = 'Continue'
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        Write-Host "Uploading $($src.Name) (attempt $attempt)..."
        $msg = az storage blob upload-batch --account-name $account --auth-mode login `
            --destination landing --destination-path $src.Name --source $src.FullName `
            --overwrite true --max-connections 4 --only-show-errors 2>&1 | ForEach-Object { "$_" }
        if ($LASTEXITCODE -eq 0) { break }
        Write-Warning "Attempt $attempt failed: $(($msg | Where-Object { $_ }) -join ' ' | Select-Object -First 1)"
        if ($attempt -eq 3) { $ErrorActionPreference = 'Stop'; throw "Upload of $($src.Name) failed after 3 attempts" }
        Start-Sleep -Seconds 10
    }
    $ErrorActionPreference = 'Stop'
}
az storage fs file list --account-name $account --auth-mode login -f landing --recursive false -o table
Write-Host "`nUploaded to landing. Next: run pl_ingest_landing_to_bronze in ADF (Lab 4)." -ForegroundColor Green
