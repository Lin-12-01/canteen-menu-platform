output "network_id" {
  value = google_compute_network.vpc.id
}

output "network_name" {
  value = google_compute_network.vpc.name
}

output "subnets" {
  value = {
    public = google_compute_subnetwork.public.id
    app    = google_compute_subnetwork.app.id
    db     = google_compute_subnetwork.db.id
  }
}

output "cidrs" {
  value = local.cidr
}

output "pods_range_name" {
  value = google_compute_subnetwork.app.secondary_ip_range[0].range_name
}

output "services_range_name" {
  value = google_compute_subnetwork.app.secondary_ip_range[1].range_name
}

output "nat_id" {
  value = google_compute_router_nat.nat.id
}

output "lb_ip" {
  value = google_compute_global_address.lb.address
}

output "lb_ip_name" {
  value = google_compute_global_address.lb.name
}

output "ssl_certificate_name" {
  value = google_compute_ssl_certificate.lb.name
}

output "ssl_policy_name" {
  value = google_compute_ssl_policy.tls12.name
}
