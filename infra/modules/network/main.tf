# -----------------------------------------------------------------------------
# NETWORK: one custom VPC from the variant CIDR, three tiers (public / app / db).
# GCP subnets are regional, so each tier spans both zones of the region; the
# zones actually used are pinned on the GKE node pool and on the DB VMs.
#
#   10.55.0.0/24    public  (edge tier: LB-facing; nothing with a public IP lives here)
#   10.55.8.0/24    db      (MySQL primary .10 in zone A, replica .11 in zone B)
#   10.55.16.0/20   app     (GKE nodes)
#   10.55.32.0/20     ""    secondary range: Kubernetes Services
#   10.55.64.0/18     ""    secondary range: Pods (alias IPs)
# -----------------------------------------------------------------------------

locals {
  cidr = {
    public   = cidrsubnet(var.vpc_cidr, 8, 0) # 10.55.0.0/24
    db       = cidrsubnet(var.vpc_cidr, 8, 8) # 10.55.8.0/24
    app      = cidrsubnet(var.vpc_cidr, 4, 1) # 10.55.16.0/20
    services = cidrsubnet(var.vpc_cidr, 4, 2) # 10.55.32.0/20
    pods     = cidrsubnet(var.vpc_cidr, 2, 1) # 10.55.64.0/18
  }
  # Google Front End + health-check ranges (the only sources of LB traffic).
  google_lb_ranges = ["130.211.0.0/22", "35.191.0.0/16"]
  # Identity-Aware Proxy TCP forwarding range (SSH without public IPs).
  iap_range = "35.235.240.0/20"
}

resource "google_compute_network" "vpc" {
  name                    = "${var.prefix}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
  # Evaluate the network firewall policy (2nd layer) BEFORE the classic VPC rules,
  # so its deny rule on the DB subnet cannot be bypassed by a broad allow rule.
  network_firewall_policy_enforcement_order = "BEFORE_CLASSIC_FIREWALL"
}

resource "google_compute_subnetwork" "public" {
  name                     = "${var.prefix}-public"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = local.cidr.public
  private_ip_google_access = true
}

resource "google_compute_subnetwork" "app" {
  name                     = "${var.prefix}-app"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = local.cidr.app
  private_ip_google_access = true # pull images / call Google APIs without NAT

  secondary_ip_range {
    range_name    = "${var.prefix}-pods"
    ip_cidr_range = local.cidr.pods
  }
  secondary_ip_range {
    range_name    = "${var.prefix}-services"
    ip_cidr_range = local.cidr.services
  }
}

resource "google_compute_subnetwork" "db" {
  name                     = "${var.prefix}-db"
  region                   = var.region
  network                  = google_compute_network.vpc.id
  ip_cidr_range            = local.cidr.db
  private_ip_google_access = true

  log_config { # VPC flow logs on the sensitive tier only (cost)
    aggregation_interval = "INTERVAL_5_MIN"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# --- egress for private tiers: ONE regional Cloud NAT (see ADR-0002) ----------
resource "google_compute_router" "router" {
  name    = "${var.prefix}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  name                               = "${var.prefix}-nat"
  router                             = google_compute_router.router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.app.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
  subnetwork {
    name                    = google_compute_subnetwork.db.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

# --- layer 1: classic VPC firewall rules (chained by tag / service account) ---
# Note: GKE itself also creates rules for its control plane and for the L7 LB
# (k8s-fw-* / gke-*). The rules below document and pin our intent.

resource "google_compute_firewall" "lb_to_app" {
  name          = "${var.prefix}-allow-lb-to-app"
  network       = google_compute_network.vpc.id
  description   = "Only Google LB / health checks may reach the app pods (NEG endpoints) on 8000"
  direction     = "INGRESS"
  priority      = 900
  source_ranges = local.google_lb_ranges
  target_tags   = ["${var.prefix}-gke-node"]
  allow {
    protocol = "tcp"
    ports    = ["8000"]
  }
}

resource "google_compute_firewall" "app_to_db" {
  name        = "${var.prefix}-allow-app-to-db"
  network     = google_compute_network.vpc.id
  description = "MySQL only from the Pod range (pods use alias IPs; source tags/SAs do not match alias IPs) to DB VMs"
  direction   = "INGRESS"
  priority    = 900
  # Source is the app tier's Pod range only — not the VPC CIDR.
  source_ranges           = [local.cidr.pods]
  target_service_accounts = [var.db_service_account]
  allow {
    protocol = "tcp"
    ports    = ["3306"]
  }
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_firewall" "db_replication" {
  name                    = "${var.prefix}-allow-db-replication"
  network                 = google_compute_network.vpc.id
  description             = "Replica pulls binlog from the primary (DB SA -> DB SA)"
  direction               = "INGRESS"
  priority                = 900
  source_service_accounts = [var.db_service_account]
  target_service_accounts = [var.db_service_account]
  allow {
    protocol = "tcp"
    ports    = ["3306"]
  }
}

resource "google_compute_firewall" "iap_ssh" {
  name          = "${var.prefix}-allow-iap-ssh"
  network       = google_compute_network.vpc.id
  description   = "SSH only through Identity-Aware Proxy (no public SSH, no bastion)"
  direction     = "INGRESS"
  priority      = 900
  source_ranges = [local.iap_range]
  target_tags   = ["${var.prefix}-iap-ssh"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_compute_firewall" "deny_all_ingress" {
  name          = "${var.prefix}-deny-all-ingress"
  network       = google_compute_network.vpc.id
  description   = "Explicit default deny with logging (the implied deny is not logged)"
  direction     = "INGRESS"
  priority      = 65000
  source_ranges = ["0.0.0.0/0"]
  deny {
    protocol = "all"
  }
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# --- layer 2: network firewall policy guarding the DB subnet (like AWS NACL) --
resource "google_compute_network_firewall_policy" "db_guard" {
  name        = "${var.prefix}-db-guard"
  description = "Deny-by-default for the DB subnet; explicit allows go on to the VPC rules"
}

resource "google_compute_network_firewall_policy_association" "db_guard" {
  name              = "${var.prefix}-db-guard-vpc"
  attachment_target = google_compute_network.vpc.id
  firewall_policy   = google_compute_network_firewall_policy.db_guard.name
}

resource "google_compute_network_firewall_policy_rule" "db_mysql" {
  firewall_policy = google_compute_network_firewall_policy.db_guard.name
  description     = "MySQL from pods and from the other DB node -> continue to VPC rules"
  priority        = 1000
  direction       = "INGRESS"
  action          = "goto_next"
  match {
    src_ip_ranges  = [local.cidr.pods, local.cidr.db]
    dest_ip_ranges = [local.cidr.db]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["3306"]
    }
  }
}

resource "google_compute_network_firewall_policy_rule" "db_iap" {
  firewall_policy = google_compute_network_firewall_policy.db_guard.name
  description     = "IAP SSH -> continue to VPC rules"
  priority        = 1010
  direction       = "INGRESS"
  action          = "goto_next"
  match {
    src_ip_ranges  = [local.iap_range]
    dest_ip_ranges = [local.cidr.db]
    layer4_configs {
      ip_protocol = "tcp"
      ports       = ["22"]
    }
  }
}

resource "google_compute_network_firewall_policy_rule" "db_deny" {
  firewall_policy = google_compute_network_firewall_policy.db_guard.name
  description     = "Everything else to the DB subnet is dropped (incl. the public tier)"
  priority        = 65000
  direction       = "INGRESS"
  action          = "deny"
  enable_logging  = true
  match {
    src_ip_ranges  = ["0.0.0.0/0"]
    dest_ip_ranges = [local.cidr.db]
    layer4_configs {
      ip_protocol = "all"
    }
  }
}

# --- edge: static IP, TLS certificate and TLS policy for the HTTPS LB ---------
resource "google_compute_global_address" "lb" {
  name = "${var.prefix}-lb-ip"
}

# No domain -> self-signed certificate for the LB IP (+ nip.io name). See ADR-0005.
resource "tls_private_key" "lb" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "tls_self_signed_cert" "lb" {
  private_key_pem = tls_private_key.lb.private_key_pem
  subject {
    common_name  = "${google_compute_global_address.lb.address}.nip.io"
    organization = "${var.prefix} (CSS4005)"
  }
  dns_names             = ["${google_compute_global_address.lb.address}.nip.io"]
  ip_addresses          = [google_compute_global_address.lb.address]
  validity_period_hours = 24 * 90
  allowed_uses          = ["key_encipherment", "digital_signature", "server_auth"]
}

resource "google_compute_ssl_certificate" "lb" {
  name        = "${var.prefix}-cert"
  private_key = tls_private_key.lb.private_key_pem
  certificate = tls_self_signed_cert.lb.cert_pem
}

resource "google_compute_ssl_policy" "tls12" {
  name            = "${var.prefix}-tls12"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"
}
