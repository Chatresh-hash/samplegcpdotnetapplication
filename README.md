# Employees API on Google Cloud

A .NET 8 Employee CRUD API deployed to private GKE with Cloud SQL for PostgreSQL, Artifact Registry, GCS remote Terraform state, GitHub Actions OIDC federation, and separate Dev, Staging, and Production state.

> **Security boundary:** GKE nodes and workloads use private IPs. The Kubernetes control-plane endpoint is public but restricted to the current GitHub Actions runner's IPv4 `/32` egress address; the Production deployment temporarily adds its runner address and restores the Terraform-managed address after smoke tests. The API itself is a `ClusterIP` service with no public ingress or authentication provider configured. Before connecting end users or other networks, add an approved OIDC/IAP/API-gateway authentication and TLS design; do not make this service public as-is.

## Architecture

```mermaid
flowchart LR
  GH[GitHub Actions] -->|OIDC token| WIF[Workload Identity Federation]
  WIF --> CI[Environment-scoped deployer service account]
  CI --> TF[Terraform]
  TF --> STATE[(Versioned private GCS state bucket)]
  TF --> VPC[VPC, subnet, firewall, Cloud NAT]
  TF --> GKE[Regional GKE: private nodes, runner-IP control-plane allowlist]
  TF --> SQL[(Private Cloud SQL PostgreSQL)]
  TF --> AR[Artifact Registry]
  TF --> SM[Secret Manager]
  GH -->|Build and push SHA image| AR
  GH -->|Ephemeral /32 allowlist, kubectl| GKE
  GKE -->|GKE Workload Identity| GSA[Employee API service account]
  GSA --> SM
  GSA -->|Cloud SQL Client| SQL
  GKE -->|Cloud SQL Auth Proxy over private IP| SQL
  GKE -->|OTLP| OTEL[OpenTelemetry sidecar]
  OTEL --> LOGS[Cloud Logging container logs]
```

## Repository layout

```text
.
├── .github/
│   ├── actions/gcp-terraform-setup/      # Shared OIDC, gcloud, Terraform setup
│   └── workflows/
│       ├── deploy-nonprod.yml            # PR validation; main deploys Dev/Staging
│       ├── deploy-production.yml         # Manually dispatched, two approval gates
│       └── destroy-production.yml        # Separate, manually approved destroy
├── deploy/k8s/                           # GKE manifests and one-shot DB migration job
├── infra/
│   ├── environments/{dev,staging,prod}.tfvars
│   ├── identity/                         # Persistent WIF identity state per project
│   └── modules/{network,gke,database,registry,github-identity,workload-identity}
├── scripts/bootstrap.ps1                 # Creates GCS backend and WIF/GitHub variables
├── src/Employees.Api/                    # .NET 8 Web API and EF Core migration
├── src/Employees.Api.Tests/              # CRUD integration test
└── docker-compose.yml                    # Local PostgreSQL + API + migration
```

## Prerequisites

- Three GCP projects (Dev, Staging, Production), with billing enabled. A fourth, dedicated state project is strongly recommended.
- A globally unique GCS bucket name for Terraform state. The bootstrap enables uniform bucket-level access, public access prevention, and object versioning.
- GKE regional node pools use `pd-standard` boot disks. Regional `node_count` values are per zone, so ensure the project's standard-disk quota covers the total nodes across all zones.
- `gcloud`, Terraform 1.9.8 or later, GitHub CLI (`gh`), and PowerShell 7 or Windows PowerShell.
- A GitHub repository admin who can configure Actions environments and protected branches.
- GitHub-hosted Ubuntu runners with outbound access to `api.ipify.org` and Google APIs. Workflows resolve each runner's IPv4 egress address and temporarily allow only that `/32` to reach the GKE control plane. The runners need Docker, `curl`, and Python 3; workflows install `envsubst` if missing, and the shared action installs Terraform, `kubectl`, and `gke-gcloud-auth-plugin`.

The WIF deployer service account is intentionally capable of managing project infrastructure. Limit who can change the protected `main` branch and workflow files. The Terraform execution identity needs IAM-policy permissions to bind the runtime service account; review project IAM and organization policies before use.

## Bootstrap: backend, WIF, and GitHub variables

Authenticate locally with an administrator identity permitted to enable APIs, create service accounts and IAM bindings, and create the state bucket:

```powershell
gcloud auth login
gcloud auth application-default login
gh auth login

.\scripts\bootstrap.ps1 `
  -Repository "OWNER/REPOSITORY" `
  -StateBucket "globally-unique-terraform-state-name" `
  -StateProjectId "YOUR-STATE-PROJECT" `
  -DevProjectId "YOUR-DEV-PROJECT" `
  -StagingProjectId "YOUR-STAGING-PROJECT" `
  -ProductionProjectId "YOUR-PROD-PROJECT" `
  -ProductionReviewerLogins @("reviewer-one", "reviewer-two")
```

The script enables only Cloud Storage in the state project and the Cloud Resource Manager, IAM, IAM Credentials, Service Usage, and Security Token Service APIs needed for WIF in the environment projects. The deployment APIs are enabled later by the infrastructure Terraform root. It creates/version-enables the GCS state bucket and applies **only** the WIF/IAM identity root into separate persistent `identity/OWNER/REPOSITORY/{dev,staging,prod}` remote-state prefixes. It does **not** create Production VPC/GKE/SQL resources. The active `gcloud` account must be able to view each project and have `roles/serviceusage.serviceUsageAdmin` to enable APIs that are not already enabled. Cloud billing must be linked to each workload project before enabling billing-required deployment APIs. It then writes the following environment-scoped GitHub Actions variables automatically:

The Dev, Staging, Production project IDs and reviewer default to the values configured in `scripts/bootstrap.ps1`, so they can be omitted when using those defaults. Production reviewers must be specified by GitHub login, not email.

- `GCP_PROJECT_ID`
- `WIF_PROVIDER`
- `DEPLOYER_SERVICE_ACCOUNT`
- `TF_STATE_BUCKET`

The script creates `development`, `staging`, `production-plan`, `production-infrastructure`, `production-deployment`, `development-destroy`, `staging-destroy`, and `production-destroy` GitHub Environments. It configures required reviewers, self-review prevention, and protected-branch deployment policy for both non-production destroy environments and the three Production apply/deploy/destroy environments. The same reviewer logins are applied to all gated environments. Verify administrator-bypass settings manually in GitHub because the environment API used by the bootstrap does not configure that setting.

WIF is scoped to the exact repository and `refs/heads/main`. No service-account key is stored in GitHub. Terraform outputs supply the cluster, registry, GSA, Secret Manager secret, and Cloud SQL connection name to each workflow at runtime.

## GitHub setup and delivery flow

1. Protect `main` with required review and status checks. The bootstrap enables protected-branch-only deployment policy for gated Environments; configure the branch protection rule itself in GitHub.
2. Push a commit to `main`. The workflow runs tests, validates Terraform, applies Dev, builds/pushes a SHA-tagged image, applies the DB migration job, deploys, and smoke-tests the private API. It repeats in Staging.
3. After Staging smoke tests pass, `staging-destroy` and then `development-destroy` pause for their configured Environment reviewers. Once approved, each job runs `terraform destroy`. Terraform removes the GKE cluster before Cloud SQL, then drops the application database before its database role so workload connections and owned objects do not block teardown. This deliberately leaves Dev/Staging empty after approval; remove or change those jobs if persistent non-production environments are preferred.
4. To release Production, dispatch **Approved Production deployment** from `main`. It tests and displays a Terraform plan, then waits for approval in `production-infrastructure` before apply. It subsequently waits for a separate approval in `production-deployment` before pushing the image and deploying.
5. Production is never destroyed by either delivery workflow. Destruction requires separately dispatching **Approved Production destroy**, entering the exact Production project ID, reviewing the plan, and approving the `production-destroy` Environment.

All Terraform backend prefixes are repository- and environment-specific (`github/OWNER/REPOSITORY/{dev,staging,prod}`). The GCS bucket remains outside the environment Terraform destroy and must be retained for state recovery.

## Local API development

```powershell
dotnet test src\Employees.Api.Tests\Employees.Api.Tests.csproj
docker compose up --build
```

The compose stack starts PostgreSQL, runs the EF migration as a one-shot job, and then serves the API at `http://localhost:8080`. Swagger is at `/swagger`. The local database credentials are disposable development-only values.

CRUD endpoints:

| Method     | Endpoint                | Behavior                    |
| ---------- | ----------------------- | --------------------------- |
| `GET`    | `/api/employees`      | List employees              |
| `GET`    | `/api/employees/{id}` | Read employee               |
| `POST`   | `/api/employees`      | Create employee             |
| `PUT`    | `/api/employees/{id}` | Update employee             |
| `DELETE` | `/api/employees/{id}` | Delete employee             |
| `GET`    | `/health/live`        | Liveness                    |
| `GET`    | `/health/ready`       | PostgreSQL-backed readiness |

Example:

```json
{
  "name": "Alex Smith",
  "email": "alex@example.com",
  "department": "Engineering",
  "hireDate": "2024-01-15"
}
```

## Infrastructure and operations notes

- Each environment uses its own GCP project, VPC, regional GKE cluster with private nodes, Artifact Registry repository, Cloud SQL instance, and Terraform state prefix.
- GKE control-plane access is restricted to the current Terraform caller `/32` and any explicitly configured `additional_control_plane_authorized_cidrs`. See [Use GKE from Cloud Shell](#use-gke-from-cloud-shell) to authorize Cloud Shell without opening the endpoint to the internet.
- Cloud SQL has private IP only, backups/PITR, and a Secret Manager connection string. Terraform state contains sensitive values and must stay access-restricted; bucket object versioning supports recovery.
- The GKE workload service account uses Workload Identity Federation for GKE to read only its database secret and connect to Cloud SQL through the Cloud SQL Auth Proxy sidecar.
- The API has no public ingress. Smoke tests use `kubectl port-forward`. The public control-plane endpoint is authorized only for the ephemeral Terraform caller `/32` plus any explicitly configured additional client CIDRs; the Production deployment briefly allows both its own IP and the Terraform-applied runner IP, then restores the latter. Terraform updates this allowlist on each run.
- The OpenTelemetry Collector sidecar accepts OTLP and emits trace/metric records through its debug exporter to container logs. Configure a production exporter/backend and retention policy before relying on telemetry.
- Dev and Staging defaults are cost-conscious, not highly available. Production defaults use regional Cloud SQL, larger nodes, autoscaling, and deletion protection. Review quotas, region availability, backup retention, and estimated costs before applying.
- The password is generated by Terraform and stored as a Secret Manager version. Terraform state access is therefore equivalent to secret access.
- Cleanup intentionally does not delete the state bucket, state project, API enablement, or WIF setup. Retain the state bucket until all state is backed up and no environment needs it.

### Use GKE from Cloud Shell

Cloud Shell uses an internet-reachable GKE control-plane endpoint, so its current egress IP must be included in the cluster's master authorized networks. In Cloud Shell, get the egress IP and add it as a `/32` to the selected environment's `infra/environments/{dev,staging,prod}.tfvars` file:

```hcl
additional_control_plane_authorized_cidrs = ["YOUR_CLOUD_SHELL_EGRESS_IP/32"]
```

Then apply Terraform using the same GCS state bucket and environment prefix configured for GitHub Actions. Terraform still requires the caller CIDR; pass Cloud Shell's current IP for this apply:

```bash
CLOUD_SHELL_CIDR="$(curl -4fsS https://api.ipify.org)/32"
terraform -chdir=infra init -reconfigure \
  -backend-config="bucket=STATE_BUCKET" \
  -backend-config="prefix=github/OWNER/REPOSITORY/dev"
terraform -chdir=infra apply \
  -var-file="environments/dev.tfvars" \
  -var="project_id=DEV_PROJECT_ID" \
  -var="control_plane_authorized_cidr=${CLOUD_SHELL_CIDR}"
```

Use the matching environment tfvars file, project ID, and backend prefix for Staging or Production. After apply, get credentials and verify access:

```bash
gcloud container clusters get-credentials "$(terraform -chdir=infra output -raw gke_cluster_name)" \
  --region "$(terraform -chdir=infra output -raw gke_cluster_location)" \
  --project "DEV_PROJECT_ID"
kubectl get nodes
```

The additional CIDR stays in the environment tfvars, so later GitHub Actions applies preserve it while adding their own ephemeral runner IP. Cloud Shell egress IPs can change; update the configured CIDR and re-apply if connectivity times out. Never use `0.0.0.0/0`.
