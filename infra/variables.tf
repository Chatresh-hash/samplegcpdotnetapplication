variable "project_id" {
  description = "Google Cloud project ID."
  type        = string
}

variable "region" {
  description = "Primary Google Cloud region."
  type        = string
}

variable "environment" {
  description = "Deployment environment: dev, staging, or prod."
  type        = string

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be dev, staging, or prod."
  }
}

variable "network_cidr" {
  description = "Primary VPC subnet CIDR."
  type        = string
  default     = "10.10.0.0/20"
}

variable "pods_cidr" {
  description = "GKE pod secondary range CIDR."
  type        = string
  default     = "10.20.0.0/16"
}

variable "services_cidr" {
  description = "GKE service secondary range CIDR."
  type        = string
  default     = "10.30.0.0/20"
}

variable "master_cidr" {
  description = "Private GKE control plane CIDR."
  type        = string
  default     = "172.16.0.0/28"
}

variable "control_plane_authorized_cidr" {
  description = "Ephemeral /32 egress CIDR of the GitHub Actions runner authorized to reach the GKE control plane."
  type        = string
}

variable "additional_control_plane_authorized_cidrs" {
  description = "Additional trusted client CIDRs, such as the current Cloud Shell egress IP, authorized to reach the GKE control plane."
  type        = list(string)
  default     = []
}

variable "node_count" {
  description = "Initial number of GKE nodes."
  type        = number
  default     = 2
}

variable "machine_type" {
  description = "GKE node machine type."
  type        = string
  default     = "e2-standard-2"
}

variable "sql_tier" {
  description = "Cloud SQL machine tier."
  type        = string
  default     = "db-custom-2-7680"
}

variable "sql_disk_size_gb" {
  description = "Cloud SQL data disk size."
  type        = number
  default     = 20
}

variable "deletion_protection" {
  description = "Protect Cloud SQL from accidental Terraform deletion."
  type        = bool
  default     = true
}

variable "labels" {
  description = "Additional resource labels."
  type        = map(string)
  default     = {}
}
