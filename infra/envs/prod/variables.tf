# ----- personal variant (values in terraform.tfvars) ---------------------------
variable "theme" {
  description = "Variant theme (APP_NAME and what the items are)"
  type        = string
}

variable "resource_prefix" {
  type = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,21}$", var.resource_prefix))
    error_message = "Prefix must be lowercase and short enough for GCP names."
  }
}

variable "vpc_cidr" {
  type = string
  validation {
    condition     = can(cidrnetmask(var.vpc_cidr)) && endswith(var.vpc_cidr, "/16")
    error_message = "Expect a /16 (subnets are carved from it)."
  }
}

variable "traffic_pattern" {
  type = string
  validation {
    condition     = contains(["steady", "spiky", "scheduled-peaks"], var.traffic_pattern)
    error_message = "steady | spiky | scheduled-peaks"
  }
}

variable "rpo_hours" {
  type = number
}

variable "rto_hours" {
  type = number
}

variable "monthly_budget_usd" {
  description = "Budget alert lives in infra/bootstrap; kept here so all variant values sit in one file."
  type        = number
}

variable "db_engine" {
  type = string
  validation {
    condition     = var.db_engine == "mysql"
    error_message = "This platform implements the variant engine: mysql (self-hosted)."
  }
}

variable "clickhouse_required" {
  type = bool
  validation {
    condition     = var.clickhouse_required == false
    error_message = "Variant says no ClickHouse."
  }
}

variable "cluster" {
  type = string
  validation {
    condition     = contains(["managed-k8s-if-credits", "k3s-on-autoscaled-vms", "k3s-fixed-3-nodes"], var.cluster)
    error_message = "Unknown cluster type."
  }
}

variable "hpa_cpu_target" {
  description = "Rendered into k8s/app/hpa.yaml via k8s/platform.env"
  type        = number
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

# ----- infrastructure sizing ---------------------------------------------------
variable "project_id" {
  type = string
}

variable "region" {
  type = string
}

variable "zones" {
  type = list(string)
}

variable "node_machine_type" {
  type = string
}

variable "min_nodes" {
  type = number
}

variable "max_nodes" {
  type = number
}

variable "spot_nodes" {
  type    = bool
  default = false
}

variable "db_machine_type" {
  type = string
}

variable "database_name" {
  type = string
}

variable "alert_email" {
  type = string
}

variable "metric_alerts_enabled" {
  description = "Phase 2 of a fresh build: create PromQL alerts once app/DB metrics exist (make alerts)."
  type        = bool
  default     = false
}
