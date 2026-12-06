param(
    [Parameter(Mandatory = $true)][string]$Repository,
    [Parameter(Mandatory = $true)][string]$StateBucket,
    [Parameter(Mandatory = $true)][string]$StateProjectId,
    [string]$DevProjectId = "webapp-dev-project-001-516904",
    [string]$StagingProjectId = "webapp-staging-project-001",
    [string]$ProductionProjectId = "webapp-prod-project-001",
    [string[]]$ProductionReviewerLogins = @("Chatresh-hash"),
    [string]$Region = "us-central1"
)

$ErrorActionPreference = "Stop"

foreach ($command in @("gcloud", "terraform", "gh")) {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Required command '$command' was not found on PATH."
    }
}

function Invoke-NativeCommand {
    param(
        [Parameter(Mandatory = $true)][scriptblock]$Command,
        [Parameter(Mandatory = $true)][ref]$ExitCode
    )

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        & $Command
        $ExitCode.Value = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
}

if ($Repository -notmatch "^[^/]+/[^/]+$") {
    throw "Repository must be in owner/name format."
}
if (-not $ProductionReviewerLogins -or $ProductionReviewerLogins.Count -eq 0) {
    throw "At least one GitHub reviewer login is required."
}

$nativeExitCode = 0
Invoke-NativeCommand -Command { gcloud auth application-default print-access-token } `
    -ExitCode ([ref]$nativeExitCode) *> $null
if ($nativeExitCode -ne 0) {
    throw "Run 'gcloud auth application-default login' before bootstrapping."
}
Invoke-NativeCommand -Command { gh auth status } -ExitCode ([ref]$nativeExitCode) *> $null
if ($nativeExitCode -ne 0) {
    throw "Authenticate GitHub CLI with 'gh auth login' before bootstrapping."
}

$identityServices = @(
    "cloudresourcemanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "serviceusage.googleapis.com",
    "sts.googleapis.com"
)

function Enable-GcpServices {
    param(
        [Parameter(Mandatory = $true)][string]$ProjectId,
        [Parameter(Mandatory = $true)][string[]]$Services
    )

    $nativeExitCode = 0
    $enabledOutput = Invoke-NativeCommand -Command {
        gcloud services list --enabled "--project=$ProjectId" --format="value(config.name)"
    } -ExitCode ([ref]$nativeExitCode) 2>&1
    if ($nativeExitCode -ne 0) {
        throw "Could not inspect enabled APIs in project '$ProjectId'. Check that the project ID is correct and that the active gcloud account can view it. Output: $($enabledOutput -join ' ')"
    }

    $enabledServices = @($enabledOutput | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    $missingServices = @($Services | Where-Object { $_ -notin $enabledServices })
    if ($missingServices.Count -eq 0) {
        return
    }

    $enableOutput = Invoke-NativeCommand -Command {
        gcloud services enable @missingServices "--project=$ProjectId"
    } -ExitCode ([ref]$nativeExitCode) 2>&1
    if ($nativeExitCode -ne 0) {
        throw "Could not enable APIs in project '$ProjectId': $($missingServices -join ', '). Ensure the active gcloud account has the Service Usage Admin role (roles/serviceusage.serviceUsageAdmin) and that the APIs are allowed by organization policy. The project may also be incorrect or inaccessible. Output: $($enableOutput -join ' ')"
    }
}

function Set-GitHubEnvironmentVariable {
    param([string]$EnvironmentName, [string]$VariableName, [string]$Value)
    $nativeExitCode = 0
    Invoke-NativeCommand -Command {
        gh variable set $VariableName --body $Value --repo $Repository --env $EnvironmentName
    } -ExitCode ([ref]$nativeExitCode) *> $null
    if ($nativeExitCode -ne 0) {
        throw "Could not set '$VariableName' for GitHub environment '$EnvironmentName'."
    }
}

function Resolve-GitHubReviewerId {
    param([Parameter(Mandatory = $true)][string]$Reviewer)

    if ($Reviewer -match "@") {
        throw "Production reviewers must be specified by GitHub login, not email. Use the script default 'Chatresh-hash' if that is the intended reviewer."
    }

    $nativeExitCode = 0
    $reviewerId = Invoke-NativeCommand -Command {
        gh api "users/$Reviewer" --jq .id
    } -ExitCode ([ref]$nativeExitCode) 2>$null
    if ($nativeExitCode -ne 0 -or -not $reviewerId) {
        throw "Could not resolve GitHub reviewer '$Reviewer'. Use the reviewer's GitHub login."
    }
    return [int]$reviewerId
}

Enable-GcpServices -ProjectId $StateProjectId -Services @("storage.googleapis.com")

$bucketUri = "gs://$StateBucket"
$bucketDescribeExitCode = 0
$bucketDescription = Invoke-NativeCommand -Command {
    gcloud storage buckets describe $bucketUri
} -ExitCode ([ref]$bucketDescribeExitCode) 2>&1

if ($bucketDescribeExitCode -ne 0) {
    $bucketDescribeError = $bucketDescription -join " "
    if ($bucketDescribeError -notmatch "(?i)(not found.*404|404.*not found)") {
        throw "Could not check whether state bucket '$bucketUri' exists. gcloud exited with code $bucketDescribeExitCode. Output: $bucketDescribeError"
    }

    Invoke-NativeCommand -Command {
        gcloud storage buckets create $bucketUri `
            --project $StateProjectId `
            --location $Region `
            --uniform-bucket-level-access `
            --public-access-prevention
    } -ExitCode ([ref]$nativeExitCode) 2>$null
    if ($nativeExitCode -ne 0) { throw "Could not create the Terraform state bucket." }
}
Invoke-NativeCommand -Command {
    gcloud storage buckets update $bucketUri --versioning
} -ExitCode ([ref]$nativeExitCode) 2>$null
if ($nativeExitCode -ne 0) { throw "Could not enable state object versioning." }

$reviewers = @()
foreach ($login in $ProductionReviewerLogins) {
    $reviewerId = Resolve-GitHubReviewerId -Reviewer $login
    $reviewers += @{ type = "User"; id = $reviewerId }
}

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
        Enable-GcpServices -ProjectId $environment.Project -Services $identityServices

        $statePrefix = "identity/$Repository/$($environment.Name)"
        Invoke-NativeCommand -Command {
            terraform init -input=false -reconfigure `
                "-backend-config=bucket=$StateBucket" `
                "-backend-config=prefix=$statePrefix"
        } -ExitCode ([ref]$nativeExitCode)
        if ($nativeExitCode -ne 0) { throw "Terraform init failed for $($environment.Name)." }

        Invoke-NativeCommand -Command {
            terraform apply -input=false -auto-approve `
                "-var=project_id=$($environment.Project)" `
                "-var=environment=$($environment.Name)" `
                "-var=github_repository=$Repository"
        } -ExitCode ([ref]$nativeExitCode)
        if ($nativeExitCode -ne 0) { throw "Terraform identity bootstrap failed for $($environment.Name)." }

        $terraformOutput = Invoke-NativeCommand -Command {
            terraform output -json
        } -ExitCode ([ref]$nativeExitCode) 2>$null
        if ($nativeExitCode -ne 0) { throw "Could not read Terraform outputs for $($environment.Name)." }
        $terraformOutputs = $terraformOutput | ConvertFrom-Json
        $provider = $terraformOutputs.wif_provider_name.value
        $deployer = $terraformOutputs.github_deployer_service_account_email.value
        if (-not $provider -or -not $deployer) {
            throw "Required WIF outputs are missing for $($environment.Name)."
        }

        Invoke-NativeCommand -Command {
            gcloud storage buckets add-iam-policy-binding $bucketUri `
                --member "serviceAccount:$deployer" `
                --role roles/storage.objectAdmin
        } -ExitCode ([ref]$nativeExitCode) 2>$null
        if ($nativeExitCode -ne 0) { throw "Could not grant state bucket access to $deployer." }

        foreach ($githubEnvironment in $environment.GitHubEnvironments) {
            Invoke-NativeCommand -Command {
                gh api --method PUT "repos/$Repository/environments/$githubEnvironment"
            } -ExitCode ([ref]$nativeExitCode) *> $null
            if ($nativeExitCode -ne 0) { throw "Could not create GitHub environment '$githubEnvironment'." }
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

$protection = @{
    reviewers = $reviewers
    prevent_self_review = $true
    deployment_branch_policy = @{
        protected_branches = $true
        custom_branch_policies = $false
    }
} | ConvertTo-Json -Depth 8 -Compress

$requestFile = New-TemporaryFile
try {
    [System.IO.File]::WriteAllText($requestFile.FullName, $protection, [System.Text.Encoding]::ASCII)

    foreach ($environmentName in @(
        "development-destroy",
        "staging-destroy",
        "production-infrastructure",
        "production-deployment",
        "production-destroy"
    )) {
        $environmentResponse = Invoke-NativeCommand -Command {
            gh api --method PUT "repos/$Repository/environments/$environmentName" `
                --input $requestFile.FullName
        } -ExitCode ([ref]$nativeExitCode) 2>&1
        if ($nativeExitCode -ne 0) {
            throw "Could not configure required reviewers for '$environmentName'. GitHub response: $($environmentResponse -join ' ')"
        }
    }
}
finally {
    if (Test-Path -LiteralPath $requestFile.FullName) {
        Remove-Item -LiteralPath $requestFile.FullName -ErrorAction Stop
    }
}

Write-Host "Bootstrap complete. Verify protected branch rules, GitHub Environment reviewers, and administrator-bypass settings before dispatching workflows."
