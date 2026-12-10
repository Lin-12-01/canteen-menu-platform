# -----------------------------------------------------------------------------
# STORAGE: private, versioned, encrypted buckets with lifecycle rules.
#   <prefix>-files    attachments (menu photos) written by the app under items/
#   <prefix>-backups  mysqldump files written by the DB VMs under mysql/
# Encryption at rest: Google-managed AES-256 keys (default, cannot be disabled).
# Download: short-lived V4 signed URLs (GET /api/items/{id}/attachment-url).
# -----------------------------------------------------------------------------

resource "google_storage_bucket" "files" {
  name                        = "${var.prefix}-files"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true       # no per-object ACLs
  public_access_prevention    = "enforced" # = Block Public Access
  force_destroy               = true       # reproducible destroy/apply in a course project

  versioning {
    enabled = true
  }

  # Photos older than 30 days are rarely read -> cheaper class.
  lifecycle_rule {
    condition {
      age                   = 30
      matches_storage_class = ["STANDARD"]
    }
    action {
      type          = "SetStorageClass"
      storage_class = "NEARLINE"
    }
  }
  # Overwritten/deleted versions are kept for the backup retention, then removed.
  lifecycle_rule {
    condition {
      days_since_noncurrent_time = var.backup_retention_days
    }
    action {
      type = "Delete"
    }
  }
  lifecycle_rule {
    condition {
      age = 1
    }
    action {
      type = "AbortIncompleteMultipartUpload"
    }
  }
}

resource "google_storage_bucket" "backups" {
  name                        = "${var.prefix}-backups"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true

  versioning {
    enabled = true
  }

  # Variant: backup_retention_days
  lifecycle_rule {
    condition {
      age = var.backup_retention_days
    }
    action {
      type = "Delete"
    }
  }
  lifecycle_rule {
    condition {
      days_since_noncurrent_time = 1
    }
    action {
      type = "Delete"
    }
  }
}

# --- least privilege -------------------------------------------------------------
# App: bucket metadata (for /readyz) + objects under items/ only.
resource "google_storage_bucket_iam_member" "app_bucket_meta" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.legacyBucketReader"
  member = "serviceAccount:${var.app_sa_email}"
}

resource "google_storage_bucket_iam_member" "app_items_prefix" {
  bucket = google_storage_bucket.files.name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${var.app_sa_email}"
  condition {
    title       = "items-prefix-only"
    description = "read/write only objects under items/"
    expression  = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.files.name}/objects/items/\")"
  }
}

# DB VMs: create dumps under mysql/ and read them back for restore tests.
resource "google_storage_bucket_iam_member" "db_backup_write" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.objectCreator"
  member = "serviceAccount:${var.db_sa_email}"
  condition {
    title      = "mysql-prefix-only"
    expression = "resource.name.startsWith(\"projects/_/buckets/${google_storage_bucket.backups.name}/objects/mysql/\")"
  }
}

resource "google_storage_bucket_iam_member" "db_backup_read" {
  bucket = google_storage_bucket.backups.name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${var.db_sa_email}"
}
