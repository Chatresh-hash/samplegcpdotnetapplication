resource "google_sql_database_instance" "postgres" {
  name                = "${var.name_prefix}-postgres"
  region              = var.region
  database_version    = "POSTGRES_16"
  deletion_protection = var.deletion_protection
  settings {
    edition           = "ENTERPRISE"
    tier              = var.tier
    availability_type = var.name_prefix == "employees-prod" ? "REGIONAL" : "ZONAL"
    disk_type         = "PD_SSD"
    disk_size         = var.disk_size_gb
    disk_autoresize   = true
    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
      transaction_log_retention_days = 7
      backup_retention_settings {
        retained_backups = var.name_prefix == "employees-prod" ? 30 : 7
        retention_unit   = "COUNT"
      }
    }
    ip_configuration {
      ipv4_enabled    = false
      private_network = var.private_network_id
    }
    user_labels = var.labels
  }
}

resource "google_sql_database" "employees" {
  name     = "employees"
  instance = google_sql_database_instance.postgres.name
  # Drop the database first so objects created by this role cannot block role deletion.
  depends_on = [google_sql_user.application]
}

resource "random_password" "database" {
  length  = 32
  special = false
}

resource "google_sql_user" "application" {
  name     = "employees_app"
  instance = google_sql_database_instance.postgres.name
  password = random_password.database.result
}

resource "google_secret_manager_secret" "database_connection" {
  secret_id = "${var.name_prefix}-database-connection"
  replication {
    auto {}
  }
  labels = var.labels
}

resource "google_secret_manager_secret_version" "database_connection" {
  secret      = google_secret_manager_secret.database_connection.id
  secret_data = "Host=127.0.0.1;Port=5432;Database=employees;Username=${google_sql_user.application.name};Password=${random_password.database.result};SSL Mode=Disable"
}

