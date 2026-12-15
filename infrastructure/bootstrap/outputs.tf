output "folder_id" {
  description = "YNAB folder ID."
  value       = google_folder.ynab.folder_id
}

output "project_ids" {
  description = "YNAB project IDs."
  value       = { for key, project in google_project.ynab : key => project.project_id }
}

output "runtime_project_number" {
  description = "Runtime project number, used in workload identity provider names."
  value       = google_project.ynab["runtime"].number
}

output "terraform_state_bucket" {
  description = "Bucket used by infrastructure/main."
  value       = google_storage_bucket.terraform_state.name
}

output "deploy_service_account" {
  description = "Keyless Terraform deploy service account."
  value       = google_service_account.deploy.email
}

output "github_image_builder_service_account" {
  description = "Keyless service account used by the main-branch image build workflows."
  value       = google_service_account.github_image_builder.email
}

output "amp_workload_identity_provider" {
  description = "Provider resource name used by Amp orb keyless authentication."
  value       = google_iam_workload_identity_pool_provider.amp.name
}

output "github_workload_identity_provider" {
  description = "Provider resource name used by GitHub Actions keyless authentication."
  value       = google_iam_workload_identity_pool_provider.github_actions.name
}
