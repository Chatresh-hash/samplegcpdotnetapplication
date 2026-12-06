output "wif_provider_name" {
  value = module.github_identity.provider_name
}

output "github_deployer_service_account_email" {
  value = module.github_identity.github_deployer_service_account_email
}
