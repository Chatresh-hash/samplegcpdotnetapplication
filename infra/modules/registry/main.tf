resource "google_artifact_registry_repository" "docker" {
  project       = var.project_id
  location      = var.region
  repository_id = "employees-${var.environment}"
  description   = "Employee API container images for ${var.environment}"
  format        = "DOCKER"
  labels        = var.labels
}
