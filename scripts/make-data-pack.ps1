<#
.SYNOPSIS
  Instructor tool - builds a ready-to-use data pack from data/landing so trainees can
  skip Synthea. Trainees unzip it into the course folder and run upload-to-landing.ps1.

.EXAMPLE
  ./scripts/make-data-pack.ps1                     # CSVs + 100-patient FHIR sample
  ./scripts/make-data-pack.ps1 -FhirSample 0       # CSVs only
#>
[CmdletBinding()]
param(
    [int]$FhirSample = 100,
    [string[]]$Exclude = @('claims_transactions.csv'),   # large and unused in the labs
    [string]$OutFile = (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'HDP-Data-Pack.zip')
)
$ErrorActionPreference = 'Stop'
$landing = Join-Path (Split-Path $PSScriptRoot -Parent) 'data/landing'
if (-not (Test-Path $landing)) { throw "No data at $landing. Run ./scripts/generate-data.ps1 first." }

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
if (Test-Path $OutFile) { Remove-Item $OutFile }
$zip = [IO.Compression.ZipFile]::Open($OutFile, 'Create')
try {
    $files = foreach ($src in 'ehr_csv', 'claims', 'reference') {
        Get-ChildItem (Join-Path $landing $src) -File | Where-Object { $_.Name -notin $Exclude }
    }
    if ($FhirSample -gt 0) {
        $files += Get-ChildItem (Join-Path $landing 'ehr_fhir') -File -Filter *.json | Sort-Object Name | Select-Object -First $FhirSample
    }
    foreach ($f in $files) {
        # Entry paths mirror the course folder: data/landing/<source>/<file>
        $entry = "data/landing/$($f.Directory.Name)/$($f.Name)"
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $f.FullName, $entry, 'Optimal')
    }
    $readme = $zip.CreateEntry('data/README.txt')
    $w = New-Object IO.StreamWriter($readme.Open())
    $w.WriteLine('Healthcare Data Platform - synthetic data pack (Synthea, seed 42, Massachusetts).')
    $w.WriteLine('100% synthetic. Contains no real patient data.')
    $w.WriteLine('Unzip into the healthcare-data-platform folder, then run: ./scripts/upload-to-landing.ps1')
    $w.WriteLine("Files: $($files.Count). FHIR bundles: $FhirSample of 1125. Excluded: $($Exclude -join ', ').")
    $w.Close()
} finally { $zip.Dispose() }

$raw = ($files | Measure-Object Length -Sum).Sum
"{0} files, {1:N0} MB raw -> {2:N0} MB zipped: {3}" -f $files.Count, ($raw / 1MB), ((Get-Item $OutFile).Length / 1MB), $OutFile
