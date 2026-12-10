variable "project_id" {
  type = string
}

variable "region" {
  type = string
}

variable "prefix" {
  type = string
}

variable "password_min_length" {
  type = number
  validation {
    condition     = var.password_min_length >= 12 && var.password_min_length <= 16
    error_message = "Variant password_min_length must be 12..16."
  }
}

variable "password_require_symbol" {
  type = bool
}

variable "ci_service_account" {
  description = "E-mail of the CI service account created by infra/bootstrap."
  type        = string
}

variable "artifact_repository" {
  description = "Artifact Registry repository id created by infra/bootstrap."
  type        = string
}
