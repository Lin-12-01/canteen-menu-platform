# -----------------------------------------------------------------------------
# MONITORING & LOGGING as code: e-mail channel, 6 alert policies (variant
# thresholds), one dashboard (LB / app RED / nodes+pods+HPA / DB), and a log
# exclusion that drops probe noise.
# App metrics come from Google Managed Prometheus (PodMonitoring in k8s/),
# DB metrics/logs from the Ops Agent on the MySQL VMs.
# -----------------------------------------------------------------------------

locals {
  ns          = var.namespace
  cluster     = var.cluster_name
  cpu_ratio   = var.alert_cpu_pct / 100
  auto_close  = "1800s"
  doc_runbook = "Runbook: docs/RUNBOOK.ru.md (section Alerts). Project ${var.prefix}."
}

resource "google_monitoring_notification_channel" "email" {
  display_name = "${var.prefix} on-call e-mail"
  type         = "email"
  labels = {
    email_address = var.alert_email
  }
}

# 1) CPU above the variant threshold (GKE nodes OR MySQL VMs) ------------------
resource "google_monitoring_alert_policy" "cpu" {
  display_name = "${var.prefix} CPU > ${var.alert_cpu_pct}%"
  combiner     = "OR"

  conditions {
    display_name = "GKE node CPU (allocatable) > ${var.alert_cpu_pct}% for 5 min"
    condition_threshold {
      filter          = "resource.type = \"k8s_node\" AND resource.labels.cluster_name = \"${local.cluster}\" AND metric.type = \"kubernetes.io/node/cpu/allocatable_utilization\""
      comparison      = "COMPARISON_GT"
      threshold_value = local.cpu_ratio
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }

  conditions {
    display_name = "MySQL VM CPU > ${var.alert_cpu_pct}% for 5 min"
    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"compute.googleapis.com/instance/cpu/utilization\" AND metadata.user_labels.role = \"mysql\""
      comparison      = "COMPARISON_GT"
      threshold_value = local.cpu_ratio
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }

  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "CPU is above the variant threshold (alert_cpu_pct=${var.alert_cpu_pct}). Check HPA (`kubectl -n ${local.ns} get hpa`) and node autoscaler events. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# 2-5) PromQL alerts. Cloud Monitoring rejects a PromQL alert whose metric has
# never been written, so these are created in a second apply, after the app is
# deployed (http_*, db_up from Managed Prometheus) and the Ops Agent reports
# MySQL metrics:  make alerts   (= terraform apply -var metric_alerts_enabled=true)

# 2) 5xx above the variant threshold per minute -------------------------------
resource "google_monitoring_alert_policy" "errors_5xx" {
  count        = var.metric_alerts_enabled ? 1 : 0 # needs the metric to exist first (see variables.tf)
  display_name = "${var.prefix} 5xx > ${var.alert_5xx_per_min}/min"
  combiner     = "OR"
  conditions {
    display_name = "app 5xx responses per minute > ${var.alert_5xx_per_min}"
    condition_prometheus_query_language {
      query               = "sum(increase(http_requests_total{namespace=\"${local.ns}\",status=~\"5..\"}[1m])) > ${var.alert_5xx_per_min}"
      duration            = "60s"
      evaluation_interval = "30s"
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "More than ${var.alert_5xx_per_min} HTTP 5xx per minute (variant alert_5xx_per_min). Look at /readyz and the DB. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# 3) p95 latency ----------------------------------------------------------------
resource "google_monitoring_alert_policy" "latency_p95" {
  count        = var.metric_alerts_enabled ? 1 : 0 # needs the metric to exist first (see variables.tf)
  display_name = "${var.prefix} p95 latency > ${var.p95_latency_seconds}s"
  combiner     = "OR"
  conditions {
    display_name = "p95 request latency > ${var.p95_latency_seconds}s for 5 min"
    condition_prometheus_query_language {
      query               = "histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{namespace=\"${local.ns}\"}[5m]))) > ${var.p95_latency_seconds}"
      duration            = "300s"
      evaluation_interval = "60s"
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "Users wait too long. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# 4) unhealthy targets: pods report the database as down -----------------------
resource "google_monitoring_alert_policy" "db_down" {
  count        = var.metric_alerts_enabled ? 1 : 0 # needs the metric to exist first (see variables.tf)
  display_name = "${var.prefix} app cannot reach MySQL (db_up = 0)"
  combiner     = "OR"
  conditions {
    display_name = "min(db_up) < 1 for 2 min"
    condition_prometheus_query_language {
      query               = "min(db_up{namespace=\"${local.ns}\"}) < 1"
      duration            = "120s"
      evaluation_interval = "30s"
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "Readiness fails -> LB marks pods unhealthy. Consider DB failover: scripts/drills/db-failover.sh. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# 5) replication lag --------------------------------------------------------------
resource "google_monitoring_alert_policy" "replication_lag" {
  count        = var.metric_alerts_enabled ? 1 : 0 # needs the metric to exist first (see variables.tf)
  display_name = "${var.prefix} MySQL replica lag > ${var.replication_lag_seconds}s"
  combiner     = "OR"
  conditions {
    display_name = "replica.time_behind_source > ${var.replication_lag_seconds}s for 5 min"
    condition_prometheus_query_language {
      query               = "max(workload_googleapis_com:mysql_replica_time_behind_source{monitored_resource=\"gce_instance\"}) > ${var.replication_lag_seconds}"
      duration            = "300s"
      evaluation_interval = "60s"
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "A lagging replica means a failover would lose more data than the RPO (${var.rpo_hours} h) allows. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# 6) disk usage on the MySQL VMs ------------------------------------------------
resource "google_monitoring_alert_policy" "db_disk" {
  display_name = "${var.prefix} MySQL disk > 80%"
  combiner     = "OR"
  conditions {
    display_name = "agent disk percent_used > 80 for 5 min"
    condition_threshold {
      filter          = "resource.type = \"gce_instance\" AND metric.type = \"agent.googleapis.com/disk/percent_used\" AND metric.labels.state = \"used\" AND metric.labels.device = starts_with(\"/dev/sd\") AND metadata.user_labels.role = \"mysql\""
      comparison      = "COMPARISON_GT"
      threshold_value = 80
      duration        = "300s"
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_MEAN"
      }
    }
  }
  notification_channels = [google_monitoring_notification_channel.email.id]
  alert_strategy {
    auto_close = local.auto_close
  }
  documentation {
    content   = "Real disks only (/dev/sd*; snap /dev/loop* images are always 100%). Grow the data disk (pd-balanced can be resized online) or purge binlogs. ${local.doc_runbook}"
    mime_type = "text/markdown"
  }
}

# --- dashboard ------------------------------------------------------------------
locals {
  promql_tile = {
    for k, v in {
      lb_rps     = ["LB requests/s by response class", "sum by (response_code_class) (rate(loadbalancing_googleapis_com:https_request_count{monitored_resource=\"https_lb_rule\"}[1m]))"]
      lb_latency = ["LB total latency p95 (ms)", "histogram_quantile(0.95, sum by (le) (rate(loadbalancing_googleapis_com:https_total_latencies_bucket{monitored_resource=\"https_lb_rule\"}[5m])))"]
      app_rps    = ["App requests/s by route (Rate)", "sum by (route) (rate(http_requests_total{namespace=\"${local.ns}\"}[1m]))"]
      app_errors = ["App 5xx per minute (Errors) — alert at ${var.alert_5xx_per_min}", "sum(increase(http_requests_total{namespace=\"${local.ns}\",status=~\"5..\"}[1m]))"]
      app_p95    = ["App p95 latency s (Duration)", "histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket{namespace=\"${local.ns}\"}[5m])))"]
      items      = ["Menu items in DB / db_up", "max(items_total{namespace=\"${local.ns}\"}) or min(db_up{namespace=\"${local.ns}\"})"]
      node_cpu   = ["Node CPU allocatable utilization — alert at ${var.alert_cpu_pct}%", "avg by (node_name) (kubernetes_io:node_cpu_allocatable_utilization{monitored_resource=\"k8s_node\",cluster_name=\"${local.cluster}\"})"]
      node_mem   = ["Node memory allocatable utilization", "avg by (node_name) (kubernetes_io:node_memory_allocatable_utilization{monitored_resource=\"k8s_node\",cluster_name=\"${local.cluster}\",memory_type=\"non-evictable\"})"]
      hpa        = ["HPA replicas (current / desired)", "max by (horizontalpodautoscaler) (kube_horizontalpodautoscaler_status_current_replicas{namespace=\"${local.ns}\"}) or max by (horizontalpodautoscaler) (kube_horizontalpodautoscaler_status_desired_replicas{namespace=\"${local.ns}\"})"]
      restarts   = ["Pod restarts (increase 10m)", "sum by (pod_name) (increase(kubernetes_io:container_restart_count{monitored_resource=\"k8s_container\",namespace_name=\"${local.ns}\"}[10m]))"]
      db_lag     = ["MySQL replica lag (s)", "max by (instance_id) (workload_googleapis_com:mysql_replica_time_behind_source{monitored_resource=\"gce_instance\"})"]
      db_threads = ["MySQL threads (connections)", "sum by (instance_id, kind) (workload_googleapis_com:mysql_threads{monitored_resource=\"gce_instance\"})"]
      db_disk    = ["MySQL VM disk used %", "max by (instance_id, device) (agent_googleapis_com:disk_percent_used{monitored_resource=\"gce_instance\",state=\"used\",device=~\"/dev/sd.*\"})"]
      db_cpu     = ["MySQL VM CPU utilization", "avg by (instance_id) (compute_googleapis_com:instance_cpu_utilization{monitored_resource=\"gce_instance\"})"]
    } : k => { title = v[0], query = v[1] }
  }
  tile_order = ["lb_rps", "lb_latency", "app_rps", "app_errors", "app_p95", "items", "node_cpu", "node_mem", "hpa", "restarts", "db_lag", "db_threads", "db_disk", "db_cpu"]
}

resource "google_monitoring_dashboard" "platform" {
  dashboard_json = jsonencode({
    displayName = "${var.prefix} — canteen-menu platform"
    mosaicLayout = {
      columns = 12
      tiles = [for i, k in local.tile_order : {
        xPos   = (i % 2) * 6
        yPos   = floor(i / 2) * 4
        width  = 6
        height = 4
        widget = {
          title = local.promql_tile[k].title
          xyChart = {
            dataSets = [{
              plotType = "LINE"
              timeSeriesQuery = {
                prometheusQuery = local.promql_tile[k].query
              }
            }]
          }
        }
      }]
    }
  })
}

# --- logging: drop probe noise before it is stored (cost) ---------------------
resource "google_logging_project_exclusion" "probes" {
  name        = "${var.prefix}-drop-probe-logs"
  description = "kubelet/LB probes hit /healthz and /readyz every few seconds; keep only failures"
  filter      = "resource.type=\"k8s_container\" AND resource.labels.namespace_name=\"${local.ns}\" AND jsonPayload.path=(\"/healthz\" OR \"/readyz\") AND jsonPayload.status<400"
}
