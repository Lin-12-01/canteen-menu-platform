# -----------------------------------------------------------------------------
# DATABASE: self-hosted MySQL 8.0 on two VMs in the db subnet.
#   primary  zone A  10.55.8.10   server-id 1
#   replica  zone B  10.55.8.11   server-id 2  (async GTID replication over TLS)
# One instance template (role = metadata), separate encrypted data disk per VM,
# snapshot schedule every <rpo> hours kept <backup_retention_days> days.
# The VMs configure themselves at boot (files/mysql-startup.sh); passwords are
# read from Secret Manager at boot — none in metadata or in the script.
# -----------------------------------------------------------------------------

locals {
  nodes = {
    primary = {
      zone      = var.zones[0]
      ip        = cidrhost(var.db_cidr, 10)
      server_id = "1"
    }
    replica = {
      zone      = var.zones[1]
      ip        = cidrhost(var.db_cidr, 11)
      server_id = "2"
    }
  }

  # Non-secret configuration handed to the startup script.
  common_metadata = {
    enable-oslogin         = "TRUE" # SSH keys come from IAM (OS Login), never from metadata
    block-project-ssh-keys = "TRUE"
    startup-script         = file("${path.module}/files/mysql-startup.sh")
    mysql-primary-ip       = local.nodes.primary.ip
    mysql-app-cidr         = var.pods_cidr
    mysql-db-cidr          = var.db_cidr
    mysql-database         = var.database_name
    mysql-secret-prefix    = "${var.prefix}-mysql"
    mysql-backup-bucket    = var.backups_bucket
    mysql-backup-every-h   = tostring(var.rpo_hours)
    mysql-pw-min-length    = tostring(var.password_min_length)
    mysql-pw-require-sym   = var.password_require_symbol ? "1" : "0"
  }
}

resource "google_compute_instance_template" "mysql" {
  name_prefix  = "${var.prefix}-mysql-"
  description  = "MySQL node (role is set per instance via metadata mysql-role)"
  machine_type = var.machine_type
  region       = var.region
  tags         = ["${var.prefix}-db", "${var.prefix}-iap-ssh"]
  labels       = merge(var.labels, { role = "mysql" })

  disk {
    source_image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
    boot         = true
    auto_delete  = true
    disk_size_gb = 10
    disk_type    = "pd-balanced"
  }

  network_interface {
    subnetwork = var.db_subnet_id
    # no access_config block => no public IP
  }

  service_account {
    email  = var.db_sa_email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  shielded_instance_config {
    enable_secure_boot          = true
    enable_vtpm                 = true
    enable_integrity_monitoring = true
  }

  scheduling {
    automatic_restart   = true
    on_host_maintenance = "MIGRATE"
  }

  metadata = local.common_metadata

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_address" "mysql" {
  for_each     = local.nodes
  name         = "${var.prefix}-mysql-${each.key}-ip"
  region       = var.region
  subnetwork   = var.db_subnet_id
  address_type = "INTERNAL"
  address      = each.value.ip
}

# Data lives on its own disk, so the OS disk can be rebuilt without touching data.
resource "google_compute_disk" "data" {
  for_each = local.nodes
  name     = "${var.prefix}-mysql-${each.key}-data"
  zone     = each.value.zone
  type     = "pd-balanced"
  size     = var.data_disk_gb
  labels   = merge(var.labels, { role = "mysql-data", node = each.key })
  # encrypted at rest with Google-managed keys (default)
}

resource "google_compute_resource_policy" "snapshots" {
  name   = "${var.prefix}-mysql-snapshots"
  region = var.region

  snapshot_schedule_policy {
    schedule {
      hourly_schedule {
        hours_in_cycle = var.rpo_hours # variant RPO = 4 h
        start_time     = "00:00"
      }
    }
    retention_policy {
      max_retention_days    = var.backup_retention_days # variant = 30
      on_source_disk_delete = "APPLY_RETENTION_POLICY"
    }
    snapshot_properties {
      labels            = merge(var.labels, { role = "mysql-snapshot" })
      storage_locations = [var.region]
      guest_flush       = false
    }
  }
}

resource "google_compute_disk_resource_policy_attachment" "snapshots" {
  for_each = local.nodes
  name     = google_compute_resource_policy.snapshots.name
  disk     = google_compute_disk.data[each.key].name
  zone     = each.value.zone
}

resource "google_compute_instance_from_template" "mysql" {
  for_each                  = local.nodes
  name                      = "${var.prefix}-mysql-${each.key}"
  zone                      = each.value.zone
  source_instance_template  = google_compute_instance_template.mysql.self_link_unique
  allow_stopping_for_update = true

  network_interface {
    subnetwork = var.db_subnet_id
    network_ip = google_compute_address.mysql[each.key].address
  }

  attached_disk {
    source      = google_compute_disk.data[each.key].self_link
    device_name = "mysql-data" # -> /dev/disk/by-id/google-mysql-data
  }

  metadata = merge(local.common_metadata, {
    mysql-role      = each.key
    mysql-server-id = each.value.server_id
  })

  labels = merge(var.labels, { role = "mysql", mysql-role = each.key })
}
