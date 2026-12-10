# =============================================================================
# PERSONAL VARIANT — Karim Asimov (S23067545), CSS4005-ENG-2
# Every variant value lives here (and is mirrored for Kubernetes in
# k8s/platform.env; tests/test_variant.py fails CI if the two disagree).
# NO SECRETS in this file.
# =============================================================================
theme                   = "Canteen menu"
resource_prefix         = "ci-karim-assimov-5235"
vpc_cidr                = "10.55.0.0/16"
traffic_pattern         = "scheduled-peaks"
rpo_hours               = 4
rto_hours               = 1
monthly_budget_usd      = 15
db_engine               = "mysql"
clickhouse_required     = false
cluster                 = "managed-k8s-if-credits" # -> GKE (GCP $300 trial credit)
hpa_cpu_target          = 70
password_min_length     = 14
password_require_symbol = true
alert_cpu_pct           = 60
alert_5xx_per_min       = 10
backup_retention_days   = 30

# ----- infrastructure -----
project_id        = "ci-karim-assimov-5235"
region            = "europe-west1"
zones             = ["europe-west1-b", "europe-west1-c"]
node_machine_type = "e2-standard-2" # 2 vCPU / 8 GB: e2-medium left no CPU for app pods after GKE system pods
min_nodes         = 2               # one per zone
max_nodes         = 2               # lunch peak headroom; keeps total vCPU within quota
spot_nodes        = false
db_machine_type   = "e2-small" # 2 vCPU (shared) / 2 GB
database_name     = "canteen"
alert_email       = "karim.assimo@narxoz.kz" # <- your e-mail (alerts arrive here)
