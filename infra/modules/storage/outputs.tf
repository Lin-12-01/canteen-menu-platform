output "files_bucket" {
  value = google_storage_bucket.files.name
}

output "backups_bucket" {
  value = google_storage_bucket.backups.name
}
