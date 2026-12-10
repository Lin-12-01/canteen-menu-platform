# Nothing sensitive is exported (no passwords, no keys). Safe to print in CI logs.

output "lb_ip" {
  value = module.network.lb_ip
}

output "app_url" {
  value = "https://${module.network.lb_ip}.nip.io (self-signed certificate, see ADR-0005)"
}

output "get_credentials" {
  value = "gcloud container clusters get-credentials ${module.gke.cluster_name} --zone ${module.gke.cluster_location} --project ${var.project_id}"
}

output "db_primary_ip" {
  value = module.database.primary_ip
}

output "db_replica_ip" {
  value = module.database.replica_ip
}

output "ssh_db_primary" {
  value = "gcloud compute ssh ${module.database.instances["primary"].name} --zone ${module.database.instances["primary"].zone} --tunnel-through-iap"
}

output "ssh_db_replica" {
  value = "gcloud compute ssh ${module.database.instances["replica"].name} --zone ${module.database.instances["replica"].zone} --tunnel-through-iap"
}

output "buckets" {
  value = {
    files   = module.storage.files_bucket
    backups = module.storage.backups_bucket
  }
}

output "secret_ids" {
  value = module.security.secret_ids
}

output "subnet_cidrs" {
  value = module.network.cidrs
}

output "alert_policies" {
  value = module.monitoring.alert_policies
}
