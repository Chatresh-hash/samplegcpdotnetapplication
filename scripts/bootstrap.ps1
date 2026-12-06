param(
    [Parameter(Mandatory = $true)][string]$Repository,
    [Parameter(Mandatory = $true)][string]$StateBucket,
    [Parameter(Mandatory = $true)][string]$StateProjectId,
    [Parameter(Mandatory = $true)][string]$DevProjectId,
    [Parameter(Mandatory = $true)][string]$StagingProjectId,
    [Parameter(Mandatory = $true)][string]$ProductionProjectId,
    [Parameter(Mandatory = $true)][string[]]$ProductionReviewerLogins,
    [string]$Region = "us-central1"
)

$ErrorActionPreference = "Stop"

foreach ($command in @("gcloud", "terraform", "gh")) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Required command '$command' was not found on PATH."
    }
}

if ($Repository -notmatch "^[^/]+/[^/]+$") {
    throw "Repository must be in owner/name format."
}
if (-not $ProductionReviewerLogins -or $ProductionReviewerLogins.Count -eq 0) {
    throw "At least one GitHub reviewer login is required."
}

gcloud auth application-default print-access-token *> $null
if ($LASTEXITCODE -ne 0) {
    throw "Run 'gcloud auth application-default login' before bootstrapping."
}
gh auth status *> $null
if ($LASTEXITCODE -ne 0) {
    throw "Authenticate GitHub CLI with 'gh auth login' before bootstrapping."
}

$services = @(
    "artifactregistry.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "logging.googleapis.com",
    "monitoring.googleapis.com",
    "secretmanager.googleapis.com",
    "servicenetworking.googleapis.com",
    "serviceusage.googleapis.com",
    "sqladmin.googleapis.com",
    "sts.googleapis.com",
    "storage.googleapis.com"
)

function Set-GitHubEnvironmentVariable {
    param([string]$EnvironmentName, [string]$VariableName, [string]$Value)
    gh variable set $VariableName --body $Value --repo $Repository --env $EnvironmentName
    if ($LASTEXITCODE -ne 0) {
        throw "Could not set '$VariableName' for GitHub environment '$EnvironmentName'."
    }
}

gcloud services enable ($services -join ",") --project $StateProjectId
if ($LASTEXITCODE -ne 0) { throw "Could not enable Google Cloud services in the state project." }

$bucketUri = "gs://$StateBucket"
gcloud storage buckets describe $bucketUri *> $null
if ($LASTEXITCODE -ne 0) {
    gcloud storage buckets create $bucketUri `
        --project $StateProjectId `
        --location $Region `
        --uniform-bucket-level-access `
        --public-access-prevention
    if ($LASTEXITCODE -ne 0) { throw "Could not create the Terraform state bucket." }
}
gcloud storage buckets update $bucketUri --versioning
if ($LASTEXITCODE -ne 0) { throw "Could not enable state object versioning." }

$environmentMappings = @(
    @{ Name = "dev"; Project = $DevProjectId; GitHubEnvironments = @("development", "development-destroy") },
    @{ Name = "staging"; Project = $StagingProjectId; GitHubEnvironments = @("staging", "staging-destroy") },
    @{ Name = "prod"; Project = $ProductionProjectId; GitHubEnvironments = @("production-plan", "production-infrastructure", "production-deployment", "production-destroy") }
)

$identityPath = Join-Path $PSScriptRoot "..\infra\identity"
Push-Location $identityPath
try {
    foreach ($environment in $environmentMappings) {
        Write-Host "Bootstrapping WIF for $($environment.Name) in project $($environment.Project)..."
        gcloud services enable ($services -join ",") --project $environment.Project
        if ($LASTEXITCODE -ne 0) { throw "Could not enable APIs in project $($environment.Project)." }

        $statePrefix = "identity/$Repository/$($environment.Name)"
        terraform init -input=false -reconfigure `
            "-backend-config=bucket=$StateBucket" `
            "-backend-config=prefix=$statePrefix"
        if ($LASTEXITCODE -ne 0) { throw "Terraform init failed for $($environment.Name)." }

        terraform apply -input=false -auto-approve `
            "-var=project_id=$($environment.Project)" `
            "-var=environment=$($environment.Name)" `
            "-var=github_repository=$Repository"
        if ($LASTEXITCODE -ne 0) { throw "Terraform identity bootstrap failed for $($environment.Name)." }

        $terraformOutputs = terraform output -json | ConvertFrom-Json
        if ($LASTEXITCODE -ne 0) { throw "Could not read Terraform outputs for $($environment.Name)." }
        $provider = $terraformOutputs.wif_provider_name.value
        $deployer = $terraformOutputs.github_deployer_service_account_email.value
        if (-not $provider -or -not $deployer) {
            throw "Required WIF outputs are missing for $($environment.Name)."
        }

        gcloud storage buckets add-iam-policy-binding $bucketUri `
            --member "serviceAccount:$deployer" `
            --role roles/storage.objectAdmin
        if ($LASTEXITCODE -ne 0) { throw "Could not grant state bucket access to $deployer." }

        foreach ($githubEnvironment in $environment.GitHubEnvironments) {
            gh api --method PUT "repos/$Repository/environments/$githubEnvironment" *> $null
            if ($LASTEXITCODE -ne 0) { throw "Could not create GitHub environment '$githubEnvironment'." }
            Set-GitHubEnvironmentVariable $githubEnvironment "GCP_PROJECT_ID" $environment.Project
            Set-GitHubEnvironmentVariable $githubEnvironment "WIF_PROVIDER" $provider
            Set-GitHubEnvironmentVariable $githubEnvironment "DEPLOYER_SERVICE_ACCOUNT" $deployer
            Set-GitHubEnvironmentVariable $githubEnvironment "TF_STATE_BUCKET" $StateBucket
        }
    }
}
finally {
    Pop-Location
}

$reviewers = @()
foreach ($login in $ProductionReviewerLogins) {
    $reviewerId = gh api "users/$login" --jq .id
    if ($LASTEXITCODE -ne 0 -or -not $reviewerId) {
        throw "Could not resolve GitHub reviewer '$login'."
    }
    $reviewers += @{ type = "User"; id = [int]$reviewerId }
}

$protection = @{
    reviewers = $reviewers
    prevent_self_review = $true
    can_admins_bypass = $false
    deployment_branch_policy = @{
        protected_branches = $true
        custom_branch_policies = $false
    }
} | ConvertTo-Json -Depth 8 -Compress

foreach ($environmentName in @(
    "development-destroy",
    "staging-destroy",
    "production-infrastructure",
    "production-deployment",
    "production-destroy"
)) {
    $protection | gh api --method PUT "repos/$Repository/environments/$environmentName" --input -
    if ($LASTEXITCODE -ne 0) {
        throw "Could not configure required reviewers for '$environmentName'."
    }
}

Write-Host "Bootstrap complete. Verify protected branch rules and GitHub Environment reviewers before dispatching workflows."
