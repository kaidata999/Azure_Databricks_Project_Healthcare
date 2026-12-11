<#
.SYNOPSIS
  Lab 7 - creates the identity GitHub Actions uses to deploy, with NO client secret (OIDC).
  Run it yourself after creating the GitHub repo. It:
    1. creates resource groups rg-hdp-dev-ci and rg-hdp-test-ci
    2. creates an Entra app + service principal 'gh-hdp-cicd-<repo>'
    3. adds federated credentials for: main branch, pull requests, environments dev and test
    4. grants Contributor + User Access Administrator on THOSE TWO resource groups only
       (least privilege; the template creates role assignments, hence UAA)
    5. prints the five GitHub repository variables to add

.EXAMPLE
  ./scripts/setup-cicd-identity.ps1 -GitHubRepo myorg/hdp-training -OwnerEmail you@org.com
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidatePattern('^[\w.-]+/[\w.-]+$')][string]$GitHubRepo,
    [Parameter(Mandatory)][string]$OwnerEmail,
    [string]$Location = 'eastus2',
    [string[]]$Environments = @('dev', 'test'),
    # Optional: the repository part of the OIDC subject exactly as GitHub sends it, if it uses immutable IDs,
    # e.g. 'myorg@123456/my-repo@987654' (copy it from an AADSTS700213 error in the workflow log)
    [string]$SubjectRepo
)
$ErrorActionPreference = 'Continue'   # az writes warnings to stderr (Windows PowerShell 5.1)
function Invoke-Az { $out = az @args 2>&1; if ($LASTEXITCODE -ne 0) { throw "az $($args -join ' ') failed: $out" }; $out }

$sub = Invoke-Az account show --query id -o tsv
$tenant = Invoke-Az account show --query tenantId -o tsv
$me = Invoke-Az ad signed-in-user show --query id -o tsv
$name = 'gh-hdp-cicd-' + ($GitHubRepo -split '/')[1]
if (-not $PSCmdlet.ShouldProcess("$GitHubRepo in subscription $sub", "Create app '$name' and grant it rights on rg-hdp-{$($Environments -join ',')}-ci")) { return }

# 1. Resource groups the pipeline may deploy into
$scopes = foreach ($e in $Environments) {
    $rg = "rg-hdp-$e-ci"
    Invoke-Az group create -n $rg -l $Location --tags workload=hdp env=$e costCenter=training -o none | Out-Null
    "/subscriptions/$sub/resourceGroups/$rg"
}

# 2. App registration + service principal (reuse if it exists)
$appId = Invoke-Az ad app list --display-name $name --query '[0].appId' -o tsv
if (-not $appId) { $appId = Invoke-Az ad app create --display-name $name --query appId -o tsv }
$spId = Invoke-Az ad sp list --filter "appId eq '$appId'" --query '[0].id' -o tsv
if (-not $spId) { $spId = Invoke-Az ad sp create --id $appId --query id -o tsv }

# 3. Federated credentials (GitHub OIDC -> Entra, no secrets)
if (-not $SubjectRepo) { $SubjectRepo = $GitHubRepo }
$p = if ($SubjectRepo -ne $GitHubRepo) { 'id-' } else { '' }   # separate names for ID-based subjects
$subjects = @{ "${p}main" = "repo:${SubjectRepo}:ref:refs/heads/main"; "${p}pull-request" = "repo:${SubjectRepo}:pull_request" }
foreach ($e in $Environments) { $subjects["${p}env-$e"] = "repo:${SubjectRepo}:environment:$e" }
$existing = Invoke-Az ad app federated-credential list --id $appId --query '[].name' -o tsv
foreach ($k in $subjects.Keys) {
    if ($existing -contains $k) { continue }
    $f = New-TemporaryFile
    [IO.File]::WriteAllText($f, (@{ name = $k; issuer = 'https://token.actions.githubusercontent.com'; subject = $subjects[$k]; audiences = @('api://AzureADTokenExchange') } | ConvertTo-Json -Compress))
    Invoke-Az ad app federated-credential create --id $appId --parameters "@$f" -o none | Out-Null
    Remove-Item $f
}

# 4. Least-privilege role assignments, per CI resource group
foreach ($s in $scopes) {
    foreach ($role in 'Contributor', 'User Access Administrator') {
        Invoke-Az role assignment create --assignee-object-id $spId --assignee-principal-type ServicePrincipal --role $role --scope $s -o none | Out-Null
    }
}

# 5. What to paste into GitHub: Settings > Secrets and variables > Actions > Variables
Write-Host "`nDone. Add these repository VARIABLES in GitHub ($GitHubRepo):" -ForegroundColor Green
([ordered]@{
    AZURE_CLIENT_ID       = $appId
    AZURE_TENANT_ID       = $tenant
    AZURE_SUBSCRIPTION_ID = $sub
    OWNER_EMAIL           = $OwnerEmail
    DEPLOYER_OBJECT_ID    = $me
}).GetEnumerator() | ForEach-Object { '  {0,-22} {1}' -f $_.Key, $_.Value }
Write-Host "`nThen create GitHub environments: $($Environments -join ', ') (add a required reviewer on 'test')."
Write-Host "To remove later: az ad app delete --id $appId; az group delete -n rg-hdp-<env>-ci"
