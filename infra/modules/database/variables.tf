variable "region" { type = string }
variable "name_prefix" { type = string }
variable "private_network_id" { type = string }
variable "tier" { type = string }
variable "disk_size_gb" { type = number }
variable "deletion_protection" { type = bool }
variable "labels" { type = map(string) }
