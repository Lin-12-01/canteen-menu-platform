variable "project_id" {
  type = string
}

variable "prefix" {
  type = string
}

variable "zones" {
  type = list(string)
  validation {
    condition     = length(var.zones) >= 2
    error_message = "The app tier must span at least two zones."
  }
}

variable "network_id" {
  type = string
}

variable "app_subnet_id" {
  type = string
}

variable "pods_range_name" {
  type = string
}

variable "services_range_name" {
  type = string
}

variable "nodes_sa_email" {
  type = string
}

variable "app_sa_name" {
  type = string
}

variable "namespace" {
  type = string
}

variable "ksa_name" {
  type = string
}

variable "machine_type" {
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

variable "labels" {
  type = map(string)
}
