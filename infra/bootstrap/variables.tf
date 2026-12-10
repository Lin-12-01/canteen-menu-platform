variable "project_id" {
  type = string
}

variable "region" {
  type    = string
  default = "europe-west1"
}

variable "resource_prefix" {
  type = string
}

variable "github_repository" {
  description = "owner/name of the GitHub repo allowed to deploy, e.g. Lin-12-01/canteen-menu-platform"
  type        = string
}

variable "billing_account_id" {
  description = "Billing account ID (Billing -> Account management), format XXXXXX-XXXXXX-XXXXXX. Not a secret."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Variant monthly_budget_usd"
  type        = number
}

variable "budget_currency" {
  description = "Must equal the billing account currency (usually USD)."
  type        = string
  default     = "USD"
}

variable "alert_email" {
  type = string
}
