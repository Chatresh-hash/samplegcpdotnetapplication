resource "google_service_account" "workload" {
  project      = var.project_id
  account_id   = "employees-api-${var.environment}"
  display_name = "Employee API workload (${var.environment})"
}
