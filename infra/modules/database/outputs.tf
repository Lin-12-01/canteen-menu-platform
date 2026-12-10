output "primary_ip" {
  value = google_compute_address.mysql["primary"].address
}

output "replica_ip" {
  value = google_compute_address.mysql["replica"].address
}

output "instances" {
  value = { for k, v in google_compute_instance_from_template.mysql : k => { name = v.name, zone = v.zone } }
}

output "instance_template" {
  value = google_compute_instance_template.mysql.name
}

output "snapshot_policy" {
  value = google_compute_resource_policy.snapshots.name
}
