locals {
  name_prefix = "employees-${var.environment}"
  common_labels = merge({
    application = "employees-api"
    environment = var.environment
    managed_by  = "terraform"
  }, var.labels)
}

resource "google_project_service" "required" {
  for_each = toset([
    "artifactregistry.googleapis.com",
    "cloudresourcemanager.googleapis.com",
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
  ])
  project            = var.project_id
  service            = each.key
  disable_on_destroy = false
}

module "network" {
  source        = "./modules/network"
  name_prefix   = local.name_prefix
  region        = var.region
  network_cidr  = var.network_cidr
  pods_cidr     = var.pods_cidr
  services_cidr = var.services_cidr
  depends_on    = [google_project_service.required]
}

# Wait after Cloud SQL is destroyed so GCP releases the Private Service Access peering lock
# before module.network deletes google_service_networking_connection.
resource "time_sleep" "wait_for_service_networking_release" {
  depends_on       = [module.network]
  destroy_duration = "180s"
}

module "registry" {
  source      = "./modules/registry"
  project_id  = var.project_id
  region      = var.region
  environment = var.environment
  labels      = local.common_labels
  depends_on  = [google_project_service.required]
}

module "database" {
  source              = "./modules/database"
  region              = var.region
  name_prefix         = local.name_prefix
  private_network_id  = module.network.network_id
  tier                = var.sql_tier
  disk_size_gb        = var.sql_disk_size_gb
  deletion_protection = var.deletion_protection
  labels              = local.common_labels
  depends_on          = [module.network, time_sleep.wait_for_service_networking_release]
}

module "gke" {
  source                                    = "./modules/gke"
  project_id                                = var.project_id
  region                                    = var.region
  name_prefix                               = local.name_prefix
  network_id                                = module.network.network_id
  subnet_id                                 = module.network.subnet_id
  pods_range_name                           = module.network.pods_range_name
  services_range_name                       = module.network.services_range_name
  master_cidr                               = var.master_cidr
  control_plane_authorized_cidr             = var.control_plane_authorized_cidr
  additional_control_plane_authorized_cidrs = var.additional_control_plane_authorized_cidrs
  node_count                                = var.node_count
  machine_type                              = var.machine_type
  deletion_protection                       = var.deletion_protection
  labels                                    = local.common_labels
  # Destroy the cluster before Cloud SQL to close workload database connections.
  depends_on = [google_project_service.required, module.database]
}

module "workload_identity" {
  source      = "./modules/workload-identity"
  project_id  = var.project_id
  environment = var.environment
  depends_on  = [google_project_service.required]
}

resource "google_secret_manager_secret_iam_member" "gke_secret_access" {
  secret_id = module.database.database_secret_resource
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${module.workload_identity.workload_service_account_email}"
}

resource "google_project_iam_member" "gke_cloudsql_client" {
  project = var.project_id
  role    = "roles/cloudsql.client"
  member  = "serviceAccount:${module.workload_identity.workload_service_account_email}"
}

resource "google_service_account_iam_member" "gke_workload_identity" {
  service_account_id = module.workload_identity.workload_service_account_id
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[employees/employees-api]"
  depends_on         = [module.gke]
}