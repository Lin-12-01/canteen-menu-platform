variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "db_service_account" {
  description = "E-mail of the DB VMs' service account (used as firewall target)."
  type        = string
}
