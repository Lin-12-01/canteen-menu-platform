# Only names/e-mails are exported — never secret values (nothing here is sensitive).
output "nodes_sa_email" {
  value = google_service_account.nodes.email
}

output "app_sa_email" {
  value = google_service_account.app.email
}

output "app_sa_name" {
  value = google_service_account.app.name
}

output "db_sa_email" {
  value = google_service_account.db.email
}

output "secret_ids" {
  value = merge(
    { for k, s in google_secret_manager_secret.db : "mysql-${k}" => s.secret_id },
    { "app-secret-key" = google_secret_manager_secret.secret_key.secret_id }
  )
}

# Used by the database module to wait until every secret has a version.
output "secret_versions_ready" {
  value = [for v in google_secret_manager_secret_version.db : v.id]
}
