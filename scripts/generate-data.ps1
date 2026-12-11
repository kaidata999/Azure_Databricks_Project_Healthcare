<#
.SYNOPSIS
  Lab 3 - generates synthetic patients with Synthea (CSV + FHIR R4) and stages them
  in the local folder layout that mirrors the lake's landing container.

.EXAMPLE
  ./scripts/generate-data.ps1 -Patients 1000 -Seed 42
#>
[CmdletBinding()]
param(
    [int]$Patients = 1000,
    [int]$Seed = 42,
    [string]$State = 'Massachusetts',
    [string]$MaxHeap = '768m',   # lower (e.g. 512m) on laptops with little free memory
    [string]$WorkDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'data')
)
$ErrorActionPreference = 'Stop'
if (-not (Get-Command java -ErrorAction SilentlyContinue)) {
    throw 'Java 17+ not found. Install with: winget install Microsoft.OpenJDK.17'
}

New-Item -ItemType Directory -Force -Path $WorkDir | Out-Null
$jar = Join-Path $WorkDir 'synthea-with-dependencies.jar'
if (-not (Test-Path $jar)) {
    Write-Host 'Downloading Synthea...'
    Invoke-WebRequest -Uri 'https://github.com/synthetichealth/synthea/releases/download/master-branch-latest/synthea-with-dependencies.jar' -OutFile $jar
}

Push-Location $WorkDir
# Java writes harmless warnings to stderr; in Windows PowerShell 5.1 with 'Stop' that aborts the
# script, so judge success by the exit code instead.
$ErrorActionPreference = 'Continue'
try {
    java "-Xmx$MaxHeap" -jar $jar -p $Patients -s $Seed `
        --exporter.csv.export true `
        --exporter.fhir.export true `
        --exporter.hospital.fhir.export false `
        --exporter.practitioner.fhir.export false `
        $State 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -notmatch '^SLF4J' } | Select-Object -Last 5
    $javaExit = $LASTEXITCODE
} finally { Pop-Location; $ErrorActionPreference = 'Stop' }
if ($javaExit -ne 0) { throw "Synthea exited with code $javaExit" }

# Stage into the landing layout: landing/<source>/...
$out = Join-Path $WorkDir 'output'
$landing = Join-Path $WorkDir 'landing'
Remove-Item -Recurse -Force $landing -ErrorAction SilentlyContinue
$dirs = 'ehr_csv', 'ehr_fhir', 'claims', 'reference'
$dirs | ForEach-Object { New-Item -ItemType Directory -Force -Path (Join-Path $landing $_) | Out-Null }

'patients', 'encounters', 'conditions', 'observations', 'medications', 'procedures' | ForEach-Object {
    Copy-Item (Join-Path $out "csv/$_.csv") (Join-Path $landing 'ehr_csv')
}
'claims', 'claims_transactions' | ForEach-Object {
    Copy-Item (Join-Path $out "csv/$_.csv") (Join-Path $landing 'claims')
}
'organizations', 'payers', 'providers' | ForEach-Object {
    Copy-Item (Join-Path $out "csv/$_.csv") (Join-Path $landing 'reference')
}
Copy-Item (Join-Path $out 'fhir/*.json') (Join-Path $landing 'ehr_fhir')

Get-ChildItem $landing -Directory | ForEach-Object {
    $files = Get-ChildItem $_.FullName -File
    '{0,-10} {1,6} files {2,10:N1} MB' -f $_.Name, $files.Count, (($files | Measure-Object Length -Sum).Sum / 1MB)
}
Write-Host "`nStaged under $landing. Next: ./scripts/upload-to-landing.ps1" -ForegroundColor Green
