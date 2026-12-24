# va-observability — the control plane's log groups (30 days), alarms and overview dashboard in us-east-1
# (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B6; the dashboard: SPEC-PROD-OREGON-REMOVAL-V1 A4a). The media / game boxes' log groups and
# the "Streaming — event" dashboard are envs/prod2/observability's. Dashboard names are account-wide: the two here are
# gkoi-prod2-home and gkoi-prod2-cdn (CloudFront, SPEC-DOWNLOAD-SPEED-WINS-V1 A6).
# Reads the va-edge-alb and va-data stacks' state, so it applies after them, and before va-compute (whose tasks write to
# these groups and do not create them).
#
# SILENT until the control plane lives here: no alarm has an action and the RDS event subscription is off unless
# envs/prod2/control-home.json says use1. An alarm that is already in ALARM when its actions are switched on does not
# ring until it next changes state: look at the alarm list after that apply.

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-data/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  edge = data.terraform_remote_state.edge.outputs
  data = data.terraform_remote_state.data.outputs

  # Where the control plane lives: envs/prod2/control-home.json, unless the variable is set (tests).
  control_home       = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home
  alerts_on          = local.control_home == "use1"
  home_alarm_actions = local.alerts_on ? [module.logs.alerts_topic_arn] : []

  product_db     = local.data.product_db
  product_valkey = local.data.product_valkey

  # One entry per Valkey member node, keyed by the node id (it carries the product's group name).
  valkey_members = merge([
    for p, v in local.product_valkey : { for m in v.member_clusters : m => { product = p, group = v.id } }
  ]...)
}

# --- log groups -----------------------------------------------------------------------------------------------
# Not here, because another stack owns them: engine-edge (va-compute), statd / stats-app (va-stats), ops-psql (va-ops).

module "logs" {
  source            = "../../../modules/region-log-groups"
  names             = concat([for n in var.ecs_log_streams : "/gkoi/prod2/ecs/${n}"], ["/gkoi/prod2/ops"])
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# --- alarms ---------------------------------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "gkoi-prod2-alb-5xx"
  alarm_description   = "The ALB itself answered 5xx more than ${var.alb_5xx_per_5min} times in 5 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_ELB_5XX_Count"
  dimensions          = { LoadBalancer = local.edge.alb_arn_suffix }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.alb_5xx_per_5min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions

  lifecycle {
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home must be usw2 or use1."
    }
  }
}

# Unhealthy targets: no targets = 0 / missing = OK.
resource "aws_cloudwatch_metric_alarm" "tg_unhealthy" {
  for_each            = local.edge.target_groups
  alarm_name          = "gkoi-prod2-${each.key}-unhealthy"
  alarm_description   = "${each.key}: an unhealthy target for 5 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { LoadBalancer = local.edge.alb_arn_suffix, TargetGroup = each.value.arn_suffix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "efs_io_limit" {
  alarm_name          = "gkoi-prod2-efs-io-limit"
  alarm_description   = "EFS PercentIOLimit above 90% for 15 minutes"
  namespace           = "AWS/EFS"
  metric_name         = "PercentIOLimit"
  dimensions          = { FileSystemId = local.data.efs_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 3
  threshold           = 90
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# --- per-product store alarms (SPEC-PROD-NO-CROSSOVER-V1 B4) ---------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "pg_cpu" {
  for_each            = local.product_db
  alarm_name          = "gkoi-prod2-pg-${each.key}-cpu-high"
  alarm_description   = "${each.key} RDS CPU above ${var.rds_cpu_high_pct}% for 15 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = each.value.instance_id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = var.rds_cpu_high_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "pg_storage" {
  for_each            = local.product_db
  alarm_name          = "gkoi-prod2-pg-${each.key}-storage-low"
  alarm_description   = "${each.key} RDS free storage below ${var.rds_free_storage_low_bytes} bytes"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = each.value.instance_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.rds_free_storage_low_bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "pg_memory" {
  for_each            = local.product_db
  alarm_name          = "gkoi-prod2-pg-${each.key}-memory-low"
  alarm_description   = "${each.key} RDS freeable memory below ${var.rds_freeable_memory_low_bytes} bytes for 15 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "FreeableMemory"
  dimensions          = { DBInstanceIdentifier = each.value.instance_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  threshold           = var.rds_freeable_memory_low_bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "pg_connections" {
  for_each            = local.product_db
  alarm_name          = "gkoi-prod2-pg-${each.key}-connections-high"
  alarm_description   = "${each.key} RDS connections above ${var.rds_connections_high}"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = { DBInstanceIdentifier = each.value.instance_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.rds_connections_high
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# Valkey: one alarm per MEMBER node on CacheClusterId (ReplicationGroupId may publish nothing). "missing" keeps a dead
# dimension visible as INSUFFICIENT_DATA instead of a quiet OK.
resource "aws_cloudwatch_metric_alarm" "valkey_member_memory" {
  for_each            = local.valkey_members
  alarm_name          = "${each.key}-memory-high"
  alarm_description   = "${each.value.product} Valkey node ${each.key} memory above ${var.valkey_memory_high_pct}% (noeviction: writes fail when full)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "DatabaseMemoryUsagePercentage"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.valkey_memory_high_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "valkey_member_cpu" {
  for_each            = local.valkey_members
  alarm_name          = "${each.key}-cpu-high"
  alarm_description   = "${each.value.product} Valkey node ${each.key} engine CPU above 80% for 15 minutes"
  namespace           = "AWS/ElastiCache"
  metric_name         = "EngineCPUUtilization"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# Only the replica reports ReplicationLag and the roles swap on a failover, so every member has one and a node that
# is primary (no data) counts as not breaching.
resource "aws_cloudwatch_metric_alarm" "valkey_member_lag" {
  for_each            = local.valkey_members
  alarm_name          = "${each.key}-replication-lag-high"
  alarm_description   = "${each.value.product} Valkey node ${each.key} replication lag above ${var.valkey_replication_lag_high_s} s for 10 minutes (replica only)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "ReplicationLag"
  dimensions          = { CacheClusterId = each.key }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.valkey_replication_lag_high_s
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# A Multi-AZ failover, failure or low storage on any product instance reaches the alerts topic. ElastiCache's half
# is notification_topic_arn on each replication group (va-data).
resource "aws_db_event_subscription" "products" {
  name             = "gkoi-prod2-pg-products"
  sns_topic        = module.logs.alerts_topic_arn
  source_type      = "db-instance"
  source_ids       = sort([for p in values(local.product_db) : p.instance_id])
  event_categories = ["failover", "failure", "availability", "low storage", "notification"]
  enabled          = local.alerts_on
}

# --- the site's roles -----------------------------------------------------------------------------------------
# NO healthy target is the outage the unhealthy-host alarm cannot see (0 unhealthy of 0 targets is "fine"), and each
# group's own 5xx says which role is failing. Missing data = BREACHING for the first: a group with no healthy target
# reports nothing. So it stands in ALARM (without an action) for as long as the site is parked here.
locals {
  site_web_tgs = { for k, v in local.edge.target_groups : k => v if contains(var.site_role_target_groups, k) }
}

resource "aws_cloudwatch_metric_alarm" "site_no_healthy_target" {
  for_each            = local.site_web_tgs
  alarm_name          = "gkoi-prod2-${each.key}-no-healthy-target"
  alarm_description   = "${each.key}: no healthy target for 3 minutes (the site role behind it is down)"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HealthyHostCount"
  dimensions          = { LoadBalancer = local.edge.alb_arn_suffix, TargetGroup = each.value.arn_suffix }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "site_target_5xx" {
  for_each            = local.site_web_tgs
  alarm_name          = "gkoi-prod2-${each.key}-target-5xx"
  alarm_description   = "${each.key}: more than ${var.alb_5xx_per_5min} target 5xx in 5 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  dimensions          = { LoadBalancer = local.edge.alb_arn_suffix, TargetGroup = each.value.arn_suffix }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.alb_5xx_per_5min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# The site's worker has no target group: its running task count instead (Container Insights is on in the cluster).
# Missing data = OK (before the service exists). That nobody holds the timers lock is not visible from AWS: the site
# raises its own alert for that, from every process.
resource "aws_cloudwatch_metric_alarm" "site_worker_running" {
  alarm_name          = "gkoi-prod2-cms-worker-not-running"
  alarm_description   = "cms-worker (the site's timers / leader work): no running task for 5 minutes"
  namespace           = "ECS/ContainerInsights"
  metric_name         = "RunningTaskCount"
  dimensions          = { ClusterName = var.ecs_cluster_name, ServiceName = "cms-worker" }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

# --- the overview dashboard -----------------------------------------------------------------------------------
# The control plane at a glance: the public load balancer, each product's database and Valkey, the site's disk, the site's
# three services. The widgets of the old us-west-2 overview gkoi-prod2, on this side's resources.
locals {
  # One row per metric (full rows: no "." shorthand across products). Each row is wrapped in an object before flatten(),
  # which would otherwise flatten the rows themselves into loose strings.
  product_db_dashboard_rows = [
    for r in flatten([
      for p in sort(keys(local.product_db)) : [
        { row = ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.product_db[p].instance_id] },
        { row = ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", local.product_db[p].instance_id, { yAxis = "right" }] },
      ]
    ]) : r.row
  ]
  # Per member node (CacheClusterId): memory %, engine CPU, and replication lag (s) on the right axis.
  valkey_member_dashboard_rows = [
    for r in flatten([
      for m in sort(keys(local.valkey_members)) : [
        { row = ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", m] },
        { row = ["AWS/ElastiCache", "EngineCPUUtilization", "CacheClusterId", m] },
        { row = ["AWS/ElastiCache", "ReplicationLag", "CacheClusterId", m, { yAxis = "right" }] },
      ]
    ]) : r.row
  ]
}

resource "aws_cloudwatch_dashboard" "home" {
  dashboard_name = "gkoi-prod2-home"
  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 2
        properties = { markdown = "## GKOI prod2 — control plane (us-east-1)\nLoad balancer, databases, Valkey, the site's disk and services. Streaming has its own dashboard: gkoi-prod2-streaming-event." }
      },
      {
        type = "metric", x = 0, y = 2, width = 12, height = 6
        properties = {
          title  = "ALB requests / 5xx"
          region = "us-east-1"
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", local.edge.alb_arn_suffix],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 2, width = 12, height = 6
        properties = {
          title   = "ALB target response time (p95)"
          region  = "us-east-1"
          stat    = "p95"
          period  = 300
          metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.edge.alb_arn_suffix]]
        }
      },
      {
        type = "metric", x = 0, y = 8, width = 12, height = 6
        properties = {
          title   = "RDS CPU / connections"
          region  = "us-east-1"
          stat    = "Average"
          period  = 300
          metrics = local.product_db_dashboard_rows
        }
      },
      {
        type = "metric", x = 12, y = 8, width = 12, height = 6
        properties = {
          title   = "Valkey memory % / engine CPU"
          region  = "us-east-1"
          stat    = "Maximum"
          period  = 300
          metrics = local.valkey_member_dashboard_rows
        }
      },
      {
        type = "metric", x = 0, y = 14, width = 12, height = 6
        properties = {
          title  = "EFS IO limit / throughput"
          region = "us-east-1"
          stat   = "Maximum"
          period = 300
          metrics = [
            ["AWS/EFS", "PercentIOLimit", "FileSystemId", local.data.efs_id],
            [".", "MeteredIOBytes", ".", ".", { stat = "Sum", yAxis = "right" }],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 14, width = 12, height = 6
        properties = {
          title  = "Site roles: CPU / memory % per service (front end cms, cms-api, cms-worker)"
          region = "us-east-1"
          stat   = "Average"
          period = 300
          metrics = concat([for s in var.site_role_services : [ # concat, not flatten: flatten would unpack the rows
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", s],
            ["AWS/ECS", "MemoryUtilization", "ClusterName", var.ecs_cluster_name, "ServiceName", s, { yAxis = "right" }],
          ]]...)
        }
      },
    ]
  })
}

# --- CloudFront: the additional metrics + their dashboard (SPEC-DOWNLOAD-SPEED-WINS-V1 A6) -----------------------
# The distributions are made by hand and are in no state. The subscription only needs a distribution's id: it switches on
# CacheHitRate, OriginLatency and the error rate per status, at a flat price per distribution. CloudFront publishes in
# us-east-1 with Region = Global: worldwide numbers, not per place.

resource "aws_cloudfront_monitoring_subscription" "cdn" {
  for_each        = var.cdn_distributions
  distribution_id = each.value

  monitoring_subscription {
    realtime_metrics_subscription_config {
      realtime_metrics_subscription_status = "Enabled"
    }
  }
}

resource "aws_cloudwatch_dashboard" "cdn" {
  dashboard_name = "gkoi-prod2-cdn"
  dashboard_body = jsonencode({
    # One row of four graphs per distribution. The widgets are objects, so flatten() leaves their metric rows alone.
    widgets = flatten([for i, name in sort(keys(var.cdn_distributions)) : [
      {
        type = "metric", x = 0, y = i * 6, width = 6, height = 6
        properties = {
          title   = "${name}: cache hit rate %"
          region  = "us-east-1"
          stat    = "Average"
          period  = 300
          metrics = [["AWS/CloudFront", "CacheHitRate", "DistributionId", var.cdn_distributions[name], "Region", "Global"]]
        }
      },
      {
        type = "metric", x = 6, y = i * 6, width = 6, height = 6
        properties = {
          title  = "${name}: origin latency (p50, p95)"
          region = "us-east-1"
          stat   = "p50"
          period = 300
          metrics = [for s in ["p50", "p95"] :
            ["AWS/CloudFront", "OriginLatency", "DistributionId", var.cdn_distributions[name], "Region", "Global", { stat = s, label = s }]
          ]
        }
      },
      {
        type = "metric", x = 12, y = i * 6, width = 6, height = 6
        properties = {
          title  = "${name}: error rates %"
          region = "us-east-1"
          stat   = "Average"
          period = 300
          metrics = [for m in ["4xxErrorRate", "401ErrorRate", "403ErrorRate", "404ErrorRate", "5xxErrorRate"] :
            ["AWS/CloudFront", m, "DistributionId", var.cdn_distributions[name], "Region", "Global"]
          ]
        }
      },
      {
        type = "metric", x = 18, y = i * 6, width = 6, height = 6
        properties = {
          title   = "${name}: bytes downloaded"
          region  = "us-east-1"
          stat    = "Sum"
          period  = 300
          metrics = [["AWS/CloudFront", "BytesDownloaded", "DistributionId", var.cdn_distributions[name], "Region", "Global"]]
        }
      },
    ]])
  })
}

# --- the engine api's streaming event (observability/streaming-event.tf, Q17.9) ----------------------------------
# GKOI/Streaming IngestNoFreshReport, now published in us-east-1. The media boxes' filters and the "Streaming — event"
# dashboard stay in the observability stack.

module "stream_events" {
  source        = "../../../modules/stream-event-filters"
  name_prefix   = "gkoi-prod2-stream-use1"
  namespace     = "GKOI/Streaming"
  api_log_group = "/gkoi/prod2/ecs/engine-api"
  depends_on    = [module.logs]
}
