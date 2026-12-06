output "workload_service_account_email" {
  value = google_service_account.workload.email
}

output "workload_service_account_id" {
  value = google_service_account.workload.name
}
