output "database_secret_resource" {
  value = google_secret_manager_secret.database_connection.id
}

output "database_secret_id" {
  value = google_secret_manager_secret.database_connection.secret_id
}

output "instance_connection_name" {
  value = google_sql_database_instance.postgres.connection_name
}

output "private_ip_address" {
  value = google_sql_database_instance.postgres.private_ip_address
}
