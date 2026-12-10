# -----------------------------------------------------------------------------
# BOOTSTRAP layer — applied ONCE, lives for the whole project.
#
# Things here must survive `terraform destroy` of the platform (infra/envs/prod):
#   * the GCS bucket that stores the platform's Terraform state
#   * Artifact Registry (images survive a rebuild, so a redeploy is fast)
#   * GitHub Actions identity (Workload Identity Federation): pools are
#     soft-deleted for 30 days, so destroying/recreating them breaks re-apply
#   * the budget alert at the variant cap
# Its own state is LOCAL (infra/bootstrap/terraform.tfstate, gitignored) because
# it creates the remote-state bucket itself (chicken-and-egg). See ADR-0006.
# -----------------------------------------------------------------------------

terraform {
  required_version = ">= 1.6"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.30"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  default_labels = {
    project    = var.resource_prefix
    managed-by = "terraform"
    layer      = "bootstrap"
    course     = "css4005"
  }
}

# The Budgets API must be called with a quota project when using user (ADC) credentials.
provider "google" {
  alias                 = "billing"
  project               = var.project_id
  region                = var.region
  user_project_override = true
  billing_project       = var.project_id
}

data "google_project" "this" {}

locals {
  apis = [
    "compute.googleapis.com",
    "container.googleapis.com",
    "artifactregistry.googleapis.com",
    "containerscanning.googleapis.com", # registry vulnerability scanning
    "secretmanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "iap.googleapis.com",
    "monitoring.googleapis.com",
    "logging.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "billingbudgets.googleapis.com",
    "serviceusage.googleapis.com",
  ]
}

resource "google_project_service" "apis" {
  for_each           = toset(local.apis)
  service            = each.value
  disable_on_destroy = false
}

# --- remote state bucket for infra/envs/prod ---------------------------------
resource "google_storage_bucket" "tfstate" {
  name                        = "${var.resource_prefix}-tfstate"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false # never lose state by accident

  versioning {
    enabled = true # every state write is a recoverable version
  }

  lifecycle_rule {
    condition {
      num_newer_versions = 20
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }
}

# --- container registry --------------------------------------------------------
resource "google_artifact_registry_repository" "images" {
  repository_id = var.resource_prefix
  location      = var.region
  format        = "DOCKER"
  description   = "canteen-menu images, tagged with the git SHA (immutable)"

  docker_config {
    immutable_tags = true # a tag can never be overwritten -> rollback targets are stable
  }

  cleanup_policy_dry_run = false
  cleanup_policies {
    id     = "keep-last-15"
    action = "KEEP"
    most_recent_versions {
      keep_count = 15
    }
  }
  cleanup_policies {
    id     = "delete-older-than-30d"
    action = "DELETE"
    condition {
      older_than = "2592000s"
    }
  }

  depends_on = [google_project_service.apis]
}

# --- GitHub Actions -> GCP without keys (Workload Identity Federation) --------
resource "google_service_account" "ci" {
  account_id   = "${var.resource_prefix}-ci"
  display_name = "GitHub Actions CI/CD for ${var.github_repository}"
  depends_on   = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "${var.resource_prefix}-gh"
  display_name              = "GitHub Actions"
  depends_on                = [google_project_service.apis]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "GitHub OIDC"

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }
  # Only workflows from MY repository can exchange their OIDC token.
  attribute_condition = "assertion.repository == '${var.github_repository}'"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "ci_wif" {
  service_account_id = google_service_account.ci.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repository}"
}

# CI may push images to THIS repository only ...
resource "google_artifact_registry_repository_iam_member" "ci_push" {
  location   = google_artifact_registry_repository.images.location
  repository = google_artifact_registry_repository.images.name
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.ci.email}"
}

# ... and deploy workloads into GKE (no RBAC/cluster admin; RBAC is applied by a human).
resource "google_project_iam_member" "ci_gke" {
  project = var.project_id
  role    = "roles/container.developer"
  member  = "serviceAccount:${google_service_account.ci.email}"
}

# --- budget at the variant cap ------------------------------------------------
resource "google_monitoring_notification_channel" "budget_email" {
  display_name = "${var.resource_prefix} budget email"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
  depends_on = [google_project_service.apis]
}

resource "google_billing_budget" "cap" {
  provider        = google.billing
  billing_account = var.billing_account_id
  display_name    = "${var.resource_prefix}-monthly-cap"

  budget_filter {
    projects = ["projects/${data.google_project.this.number}"]
    # Count the real cost BEFORE trial credits, otherwise the cap never triggers.
    credit_types_treatment = "EXCLUDE_ALL_CREDITS"
  }

  amount {
    specified_amount {
      currency_code = var.budget_currency
      units         = tostring(var.monthly_budget_usd)
    }
  }

  threshold_rules {
    threshold_percent = 0.5
  }
  threshold_rules {
    threshold_percent = 0.8
  }
  threshold_rules {
    threshold_percent = 0.9
  }
  threshold_rules {
    threshold_percent = 1.0
  }
  threshold_rules {
    threshold_percent = 1.0
    spend_basis       = "FORECASTED_SPEND"
  }

  all_updates_rule {
    monitoring_notification_channels = [google_monitoring_notification_channel.budget_email.id]
    disable_default_iam_recipients   = false
  }

  depends_on = [google_project_service.apis]
}
