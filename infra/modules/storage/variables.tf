variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "backup_retention_days" {
  type = number
}

variable "app_sa_email" {
  type = string
}

variable "db_sa_email" {
  type = string
}
