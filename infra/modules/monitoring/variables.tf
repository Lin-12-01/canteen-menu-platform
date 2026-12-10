variable "prefix" {
  type = string
}

variable "namespace" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "alert_email" {
  type = string
}

variable "alert_cpu_pct" {
  description = "Variant alert_cpu_pct"
  type        = number
}

variable "alert_5xx_per_min" {
  description = "Variant alert_5xx_per_min"
  type        = number
}

variable "p95_latency_seconds" {
  type    = number
  default = 0.5
}

variable "replication_lag_seconds" {
  type    = number
  default = 60
}

variable "rpo_hours" {
  type = number
}

variable "metric_alerts_enabled" {
  description = "Create the PromQL alert policies (only after their metrics exist: app deployed + Ops Agent running)."
  type        = bool
  default     = false
}
