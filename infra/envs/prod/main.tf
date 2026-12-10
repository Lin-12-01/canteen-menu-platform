# -----------------------------------------------------------------------------
# PLATFORM layer (destroy/apply freely). Requires infra/bootstrap to exist.
#   terraform init -backend-config=backend.hcl
#   terraform apply            # ~15-20 min (GKE is the slow part)
#   terraform destroy          # ~10 min
# Variant values: terraform.tfvars (committed, no secrets).
# -----------------------------------------------------------------------------

locals {
  labels = {
    project = var.resource_prefix
    theme   = replace(lower(var.theme), " ", "-")
    env     = "prod"
  }
  namespace = "canteen"
  ksa_name  = "canteen-menu"
}

module "security" {
  source                  = "../../modules/security"
  project_id              = var.project_id
  region                  = var.region
  prefix                  = var.resource_prefix
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  ci_service_account      = "${var.resource_prefix}-ci@${var.project_id}.iam.gserviceaccount.com"
  artifact_repository     = var.resource_prefix
}

module "network" {
  source             = "../../modules/network"
  prefix             = var.resource_prefix
  region             = var.region
  vpc_cidr           = var.vpc_cidr
  db_service_account = module.security.db_sa_email
}

module "storage" {
  source                = "../../modules/storage"
  prefix                = var.resource_prefix
  region                = var.region
  backup_retention_days = var.backup_retention_days
  app_sa_email          = module.security.app_sa_email
  db_sa_email           = module.security.db_sa_email
}

module "gke" {
  source              = "../../modules/gke"
  project_id          = var.project_id
  prefix              = var.resource_prefix
  zones               = var.zones
  network_id          = module.network.network_id
  app_subnet_id       = module.network.subnets.app
  pods_range_name     = module.network.pods_range_name
  services_range_name = module.network.services_range_name
  nodes_sa_email      = module.security.nodes_sa_email
  app_sa_name         = module.security.app_sa_name
  namespace           = local.namespace
  ksa_name            = local.ksa_name
  machine_type        = var.node_machine_type
  min_nodes           = var.min_nodes
  max_nodes           = var.max_nodes
  spot_nodes          = var.spot_nodes
  labels              = local.labels

  depends_on = [module.network] # NAT must exist before private nodes boot
}

module "database" {
  source                  = "../../modules/database"
  prefix                  = var.resource_prefix
  region                  = var.region
  zones                   = var.zones
  db_subnet_id            = module.network.subnets.db
  db_cidr                 = module.network.cidrs.db
  pods_cidr               = module.network.cidrs.pods
  db_sa_email             = module.security.db_sa_email
  machine_type            = var.db_machine_type
  database_name           = var.database_name
  backups_bucket          = module.storage.backups_bucket
  rpo_hours               = var.rpo_hours
  backup_retention_days   = var.backup_retention_days
  password_min_length     = var.password_min_length
  password_require_symbol = var.password_require_symbol
  labels                  = local.labels

  # VMs read secrets and download packages at first boot.
  depends_on = [module.network, module.security, module.storage]
}

module "monitoring" {
  source            = "../../modules/monitoring"
  prefix            = var.resource_prefix
  namespace         = local.namespace
  cluster_name      = module.gke.cluster_name
  alert_email       = var.alert_email
  alert_cpu_pct     = var.alert_cpu_pct
  alert_5xx_per_min = var.alert_5xx_per_min
  rpo_hours         = var.rpo_hours

  metric_alerts_enabled = var.metric_alerts_enabled
}
