variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "zones" {
  type = list(string)
}

variable "db_subnet_id" {
  type = string
}

variable "db_cidr" {
  type = string
}

variable "pods_cidr" {
  type = string
}

variable "db_sa_email" {
  type = string
}

variable "machine_type" {
  type = string
}

variable "data_disk_gb" {
  type    = number
  default = 10
}

variable "database_name" {
  type = string
}

variable "backups_bucket" {
  type = string
}

variable "rpo_hours" {
  type = number
}

variable "backup_retention_days" {
  type = number
}

variable "password_min_length" {
  type = number
}

variable "password_require_symbol" {
  type = bool
}

variable "labels" {
  type = map(string)
}
