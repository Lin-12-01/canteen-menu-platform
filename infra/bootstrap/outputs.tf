output "tfstate_bucket" {
  value = google_storage_bucket.tfstate.name
}

output "artifact_registry" {
  value = "${google_artifact_registry_repository.images.location}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

# Put these two into GitHub -> Settings -> Secrets and variables -> Actions -> Variables
output "github_var_GCP_WIF_PROVIDER" {
  value = google_iam_workload_identity_pool_provider.github.name
}

output "github_var_GCP_CI_SA" {
  value = google_service_account.ci.email
}

output "project_number" {
  value = data.google_project.this.number
}
