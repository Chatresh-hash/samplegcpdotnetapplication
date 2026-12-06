module "github_identity" {
  source            = "../modules/github-identity"
  project_id        = var.project_id
  environment       = var.environment
  github_repository = var.github_repository
  github_branch     = var.github_branch
}
