output "project_id" {
  value = var.project_id
}

output "environment" {
  value = var.environment
}

output "gke_cluster_name" {
  value = module.gke.cluster_name
}

output "gke_cluster_location" {
  value = module.gke.cluster_location
}

output "artifact_registry_url" {
  value = module.registry.repository_url
}

output "artifact_registry_repository" {
  value = module.registry.repository_id
}

output "kubernetes_namespace" {
  value = "employees"
}

output "workload_service_account_email" {
  value = module.workload_identity.workload_service_account_email
}

output "sql_instance_connection_name" {
  value = module.database.instance_connection_name
}

output "sql_private_ip" {
  value = module.database.private_ip_address
}

output "database_secret_id" {
  value = module.database.database_secret_id
}
