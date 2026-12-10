# -----------------------------------------------------------------------------
# SECURITY / IAM: one service account per role, generated passwords stored only
# in Secret Manager, and least-privilege bindings. No access keys anywhere.
# -----------------------------------------------------------------------------

locals {
  # Every DB password follows the variant policy (min length 14, symbol required).
  # Length = policy + 10 for margin. The special set avoids ' " \ $ ` @ / : so the
  # values are safe inside SQL literals, shell heredocs and the DB URL.
  db_users = ["admin", "app-rw", "app-ro", "repl"]
}

# --- service accounts ----------------------------------------------------------
resource "google_service_account" "nodes" {
  account_id   = "${var.prefix}-nodes"
  display_name = "GKE nodes (logs, metrics, image pull)"
}

resource "google_service_account" "app" {
  account_id   = "${var.prefix}-app"
  display_name = "canteen-menu pods (Workload Identity): bucket prefix items/ only"
}

resource "google_service_account" "db" {
  account_id   = "${var.prefix}-db"
  display_name = "MySQL VMs: own secrets, backups bucket, logs, metrics"
}

# --- generated secrets ------------------------------------------------------------
resource "random_password" "db" {
  for_each         = toset(local.db_users)
  length           = var.password_min_length + 10
  special          = var.password_require_symbol
  override_special = "!#%*-_=+"
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = var.password_require_symbol ? 2 : 0
}

resource "random_password" "secret_key" {
  length  = 48 # app refuses < 32
  special = false
}

resource "google_secret_manager_secret" "db" {
  for_each  = toset(local.db_users)
  secret_id = "${var.prefix}-mysql-${each.key}"
  labels    = { tier = "db", user = replace(each.key, "-", "_") }
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "db" {
  for_each    = toset(local.db_users)
  secret      = google_secret_manager_secret.db[each.key].id
  secret_data = random_password.db[each.key].result
}

resource "google_secret_manager_secret" "secret_key" {
  secret_id = "${var.prefix}-app-secret-key"
  labels    = { tier = "app" }
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "secret_key" {
  secret      = google_secret_manager_secret.secret_key.id
  secret_data = random_password.secret_key.result
}

# --- who may read which secret -------------------------------------------------
# DB VMs read the four MySQL passwords at boot.
resource "google_secret_manager_secret_iam_member" "db_reads_db_secrets" {
  for_each  = toset(local.db_users)
  secret_id = google_secret_manager_secret.db[each.key].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.db.email}"
}

# CI creates the Kubernetes Secret at deploy time: it needs ONLY app_rw + SECRET_KEY.
resource "google_secret_manager_secret_iam_member" "ci_reads_app_rw" {
  secret_id = google_secret_manager_secret.db["app-rw"].id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${var.ci_service_account}"
}

resource "google_secret_manager_secret_iam_member" "ci_reads_secret_key" {
  secret_id = google_secret_manager_secret.secret_key.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${var.ci_service_account}"
}

# --- project-level roles (write-only telemetry) ---------------------------------
locals {
  node_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
    "roles/monitoring.viewer",
    "roles/stackdriver.resourceMetadata.writer",
    "roles/autoscaling.metricsWriter",
  ]
  db_roles = [
    "roles/logging.logWriter",
    "roles/monitoring.metricWriter",
  ]
}

resource "google_project_iam_member" "nodes" {
  for_each = toset(local.node_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.nodes.email}"
}

resource "google_project_iam_member" "db" {
  for_each = toset(local.db_roles)
  project  = var.project_id
  role     = each.value
  member   = "serviceAccount:${google_service_account.db.email}"
}

# Nodes pull images from OUR repository only.
resource "google_artifact_registry_repository_iam_member" "nodes_pull" {
  location   = var.region
  repository = var.artifact_repository
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.nodes.email}"
}

# The app signs short-lived download URLs with its own identity (IAM signBlob).
resource "google_service_account_iam_member" "app_signs_urls" {
  service_account_id = google_service_account.app.name
  role               = "roles/iam.serviceAccountTokenCreator"
  member             = "serviceAccount:${google_service_account.app.email}"
}
