output "dashboard_id" {
  value = google_monitoring_dashboard.platform.id
}

output "notification_channel" {
  value = google_monitoring_notification_channel.email.id
}

output "alert_policies" {
  value = concat(
    [google_monitoring_alert_policy.cpu.display_name, google_monitoring_alert_policy.db_disk.display_name],
    google_monitoring_alert_policy.errors_5xx[*].display_name,
    google_monitoring_alert_policy.latency_p95[*].display_name,
    google_monitoring_alert_policy.db_down[*].display_name,
    google_monitoring_alert_policy.replication_lag[*].display_name,
  )
}
