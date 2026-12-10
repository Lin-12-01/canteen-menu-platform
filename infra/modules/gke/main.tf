# -----------------------------------------------------------------------------
# KUBERNETES: GKE Standard (variant: managed-k8s-if-credits -> we have the $300
# trial credit). Zonal control plane in zone A (management fee covered by the
# GKE free tier) with nodes in zone A AND zone B. Private nodes (no public IPs),
# Workload Identity, Dataplane V2 (NetworkPolicy), managed Prometheus.
# -----------------------------------------------------------------------------

resource "google_container_cluster" "this" {
  name     = "${var.prefix}-gke"
  location = var.zones[0]
  # For a zonal cluster list the ADDITIONAL node zones here (the cluster zone is implied).
  node_locations = slice(var.zones, 1, length(var.zones))

  deletion_protection      = false # reproducible destroy/apply (course requirement)
  remove_default_node_pool = true
  initial_node_count       = 1

  network         = var.network_id
  subnetwork      = var.app_subnet_id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = var.pods_range_name
    services_secondary_range_name = var.services_range_name
  }
  datapath_provider = "ADVANCED_DATAPATH" # Dataplane V2: enforces NetworkPolicy

  private_cluster_config {
    enable_private_nodes    = true  # nodes get no external IP; egress via Cloud NAT
    enable_private_endpoint = false # CI on GitHub-hosted runners reaches the API (IAM-protected)
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  release_channel {
    channel = "REGULAR" # Google patches control plane + nodes (auto-upgrade)
  }

  addons_config {
    http_load_balancing {
      disabled = false # GKE Ingress -> external Application Load Balancer
    }
    horizontal_pod_autoscaling {
      disabled = false
    }
    gce_persistent_disk_csi_driver_config {
      enabled = true
    }
  }

  logging_config {
    enable_components = ["SYSTEM_COMPONENTS", "WORKLOADS"] # pod JSON logs -> Cloud Logging
  }

  monitoring_config {
    enable_components = ["SYSTEM_COMPONENTS", "DEPLOYMENT", "HPA", "POD"]
    managed_prometheus {
      enabled = true # scrapes /metrics via PodMonitoring
    }
  }

  # Upgrades only at night (UTC+5) on weekends.
  maintenance_policy {
    recurring_window {
      start_time = "2026-01-03T20:00:00Z"
      end_time   = "2026-01-04T02:00:00Z"
      recurrence = "FREQ=WEEKLY;BYDAY=SA,SU"
    }
  }

  # Used only by the temporary default pool that GKE creates and we delete.
  node_config {
    service_account = var.nodes_sa_email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  resource_labels = var.labels

  lifecycle {
    ignore_changes = [node_config, initial_node_count]
  }
}

resource "google_container_node_pool" "app" {
  name     = "${var.prefix}-pool"
  cluster  = google_container_cluster.this.id
  location = var.zones[0]

  initial_node_count = 1 # per zone -> 2 nodes

  # Node-level scaling (cluster autoscaler). Pod-level: HPA. Scheduled peaks
  # raise the HPA minimum before lunch -> pending pods -> autoscaler adds a node.
  autoscaling {
    total_min_node_count = var.min_nodes
    total_max_node_count = var.max_nodes
    location_policy      = "BALANCED" # keep zones even
  }

  management {
    auto_repair  = true # self-healing nodes
    auto_upgrade = true
  }

  upgrade_settings {
    max_surge       = 1
    max_unavailable = 0
  }

  node_config {
    machine_type    = var.machine_type
    disk_size_gb    = 30
    disk_type       = "pd-balanced"
    image_type      = "COS_CONTAINERD" # minimal, read-only, auto-patched OS
    spot            = var.spot_nodes
    service_account = var.nodes_sa_email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"] # real limits = IAM roles

    tags            = ["${var.prefix}-gke-node"]
    labels          = { tier = "app" }
    resource_labels = var.labels

    workload_metadata_config {
      mode = "GKE_METADATA" # pods cannot read the node's credentials
    }
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
    metadata = {
      disable-legacy-endpoints = "true"
    }
  }

  lifecycle {
    ignore_changes = [initial_node_count]
  }
}

# Workload Identity: KSA canteen/canteen-menu acts as the app GSA.
# (Needs the cluster's identity pool, hence it lives here.)
resource "google_service_account_iam_member" "app_workload_identity" {
  service_account_id = var.app_sa_name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project_id}.svc.id.goog[${var.namespace}/${var.ksa_name}]"
  depends_on         = [google_container_cluster.this]
}
