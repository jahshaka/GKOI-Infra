# Stage 1 — observability: log groups (30 days), a dashboard skeleton, alarms → the EXISTING gkoi-ops-alerts topics.
# Reads the network, edge-alb and data stacks' state, so it applies after them.

module "regions" {
  source = "../../../modules/regions"
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/data/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  r    = module.regions.all
  net  = data.terraform_remote_state.network.outputs
  edge = data.terraform_remote_state.edge.outputs
  data = data.terraform_remote_state.data.outputs

  box_groups = {
    for k, v in local.r : k => concat(
      [for n in var.box_log_streams : "/gkoi/prod2/media/${k}/${n}"],
      [for n in var.box_log_streams : "/gkoi/prod2/game/${k}/${n}"],
    )
  }

  home_alarm_actions = [module.logs_usw2.alerts_topic_arn]

  # SPEC-PROD-NO-CROSSOVER-V1 B4: the per-product stores from the data stack (B2). A product gets alarms only once
  # it is in these maps; before the data stack has the outputs at all, both are empty and this stack plans 0 changes.
  product_db     = try(local.data.product_db, {})
  product_valkey = try(local.data.product_valkey, {})

  # One entry per Valkey member node, keyed by the node id (globally unique: it carries the product's group name).
  # The node ids are known once the data stack is applied (B2 sorts them), so data is applied before this stack.
  valkey_members = merge([
    for p, v in local.product_valkey : { for m in v.member_clusters : m => { product = p, group = v.id } }
  ]...)

  # Dashboard rows added after the shared ones (full rows: no "." shorthand across products). Each row is wrapped in
  # an object before flatten(), which would otherwise flatten the rows themselves into loose strings.
  product_db_dashboard_rows = [
    for r in flatten([
      for p in sort(keys(local.product_db)) : [
        { row = ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.product_db[p].instance_id] },
        { row = ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", local.product_db[p].instance_id, { yAxis = "right" }] },
      ]
    ]) : r.row
  ]
  # Per product member node (CacheClusterId): memory %, engine CPU, and replication lag (s) on the right axis.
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

# --- log groups -----------------------------------------------------------------------------------------------

module "logs_usw2" {
  source            = "../../../modules/region-log-groups"
  names             = concat([for n in var.ecs_log_streams : "/gkoi/prod2/ecs/${n}"], ["/gkoi/prod2/ops"], local.box_groups.usw2)
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

module "logs_euc1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.euc1.enabled ? 1 : 0
  providers         = { aws = aws.euc1 }
  names             = local.box_groups.euc1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

module "logs_use1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.use1.enabled ? 1 : 0
  providers         = { aws = aws.use1 }
  names             = local.box_groups.use1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# Tokyo's gkoi-ops-alerts topic is made by hand before this stack is applied with apne1 on (media README "Adding Tokyo").
module "logs_apne1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.apne1.enabled ? 1 : 0
  providers         = { aws = aws.apne1 }
  names             = local.box_groups.apne1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# Singapore's gkoi-ops-alerts topic is made by hand before this stack is applied with apse1 on (media README
# "Adding Singapore (apse1)", step 1). Off until modules/regions enables apse1.
module "logs_apse1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.apse1.enabled ? 1 : 0
  providers         = { aws = aws.apse1 }
  names             = local.box_groups.apse1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# --- alarms (home region) -------------------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "rds_cpu" {
  alarm_name          = "gkoi-prod2-rds-cpu-high"
  alarm_description   = "RDS CPU above ${var.rds_cpu_high_pct}% for 15 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "CPUUtilization"
  dimensions          = { DBInstanceIdentifier = local.data.db_instance_id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = var.rds_cpu_high_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "rds_storage" {
  alarm_name          = "gkoi-prod2-rds-storage-low"
  alarm_description   = "RDS free storage below ${var.rds_free_storage_low_bytes} bytes"
  namespace           = "AWS/RDS"
  metric_name         = "FreeStorageSpace"
  dimensions          = { DBInstanceIdentifier = local.data.db_instance_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.rds_free_storage_low_bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "rds_memory" {
  alarm_name          = "gkoi-prod2-rds-memory-low"
  alarm_description   = "RDS freeable memory below ${var.rds_freeable_memory_low_bytes} bytes for 15 minutes"
  namespace           = "AWS/RDS"
  metric_name         = "FreeableMemory"
  dimensions          = { DBInstanceIdentifier = local.data.db_instance_id }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 3
  threshold           = var.rds_freeable_memory_low_bytes
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "rds_connections" {
  alarm_name          = "gkoi-prod2-rds-connections-high"
  alarm_description   = "RDS connections above ${var.rds_connections_high}"
  namespace           = "AWS/RDS"
  metric_name         = "DatabaseConnections"
  dimensions          = { DBInstanceIdentifier = local.data.db_instance_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.rds_connections_high
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "valkey_memory" {
  alarm_name          = "gkoi-prod2-valkey-memory-high"
  alarm_description   = "Valkey memory above ${var.valkey_memory_high_pct}% (noeviction: writes fail when full)"
  namespace           = "AWS/ElastiCache"
  metric_name         = "DatabaseMemoryUsagePercentage"
  dimensions          = { ReplicationGroupId = local.data.valkey_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.valkey_memory_high_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

resource "aws_cloudwatch_metric_alarm" "valkey_cpu" {
  alarm_name          = "gkoi-prod2-valkey-cpu-high"
  alarm_description   = "Valkey engine CPU above 80% for 15 minutes"
  namespace           = "AWS/ElastiCache"
  metric_name         = "EngineCPUUtilization"
  dimensions          = { ReplicationGroupId = local.data.valkey_id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.home_alarm_actions
  ok_actions          = local.home_alarm_actions
}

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
}

# Unhealthy targets: no targets yet = 0 / missing = OK, so these stay quiet until P3/P4 registers tasks.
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
# The shared alarms above stay until B8 retires the shared stores. Same thresholds as the shared ones.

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

# Valkey: one alarm per MEMBER node on CacheClusterId (the shared alarms use ReplicationGroupId, which may publish
# nothing and leave them in INSUFFICIENT_DATA; V4 treats that state as a fail). "missing" keeps a dead dimension
# visible as INSUFFICIENT_DATA instead of a quiet OK.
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
# is notification_topic_arn on each replication group (data stack, B2).
resource "aws_db_event_subscription" "products" {
  count            = length(local.product_db) > 0 ? 1 : 0
  name             = "gkoi-prod2-pg-products"
  sns_topic        = module.logs_usw2.alerts_topic_arn
  source_type      = "db-instance"
  source_ids       = sort([for p in values(local.product_db) : p.instance_id])
  event_categories = ["failover", "failure", "availability", "low storage", "notification"]
  enabled          = true
}

# --- dashboard skeleton ---------------------------------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "prod2" {
  dashboard_name = "gkoi-prod2"
  dashboard_body = jsonencode({
    widgets = [
      {
        type       = "text", x = 0, y = 0, width = 24, height = 2
        properties = { markdown = "## GKOI prod2 — control plane (us-west-2)\nSkeleton: services, media and game widgets are added with their stacks." }
      },
      {
        type = "metric", x = 0, y = 2, width = 12, height = 6
        properties = {
          title  = "ALB requests / 5xx"
          region = "us-west-2"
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
          region  = "us-west-2"
          stat    = "p95"
          period  = 300
          metrics = [["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", local.edge.alb_arn_suffix]]
        }
      },
      {
        type = "metric", x = 0, y = 8, width = 12, height = 6
        properties = {
          title  = "RDS CPU / connections"
          region = "us-west-2"
          stat   = "Average"
          period = 300
          metrics = concat(
            [
              ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", local.data.db_instance_id],
              [".", "DatabaseConnections", ".", ".", { yAxis = "right" }],
            ],
            local.product_db_dashboard_rows,
          )
        }
      },
      {
        type = "metric", x = 12, y = 8, width = 12, height = 6
        properties = {
          title  = "Valkey memory % / engine CPU"
          region = "us-west-2"
          stat   = "Maximum"
          period = 300
          metrics = concat(
            [
              ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "ReplicationGroupId", local.data.valkey_id],
              [".", "EngineCPUUtilization", ".", "."],
            ],
            local.valkey_member_dashboard_rows,
          )
        }
      },
      {
        type = "metric", x = 0, y = 14, width = 12, height = 6
        properties = {
          title  = "EFS IO limit / throughput"
          region = "us-west-2"
          stat   = "Maximum"
          period = 300
          metrics = [
            ["AWS/EFS", "PercentIOLimit", "FileSystemId", local.data.efs_id],
            [".", "MeteredIOBytes", ".", ".", { stat = "Sum", yAxis = "right" }],
          ]
        }
      },
      # The site's three roles (GKOIBuilder SPEC-SITE-ROLES-V1; compute cms-roles.tf): CPU and memory per service. A
      # service that does not exist yet draws no line.
      {
        type = "metric", x = 12, y = 14, width = 12, height = 6
        properties = {
          title  = "Site roles: CPU / memory % per service (front end cms, cms-api, cms-worker)"
          region = "us-west-2"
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

# The site's web target groups (audit of c5cab21, S3): NO healthy target is the outage the unhealthy-host alarm above
# cannot see (0 unhealthy of 0 targets is "fine"). Missing data = BREACHING: a group with no healthy target reports
# nothing. cms-api's group exists from edge-alb step A1 but gets its first target only at compute step A4 — apply
# this stack AFTER A4 (the runbook), or this alarm is red in between. And each group's own 5xx (the ALB-wide alarm above
# cannot say which role is failing).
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

# NOT observable from AWS: "the worker task runs but nobody holds the timers lock" (or the leader is wedged). The site
# watches that itself from EVERY process (aisolver-www lib/leader-watch.ts: `no_leader` > 60 s, `leader_stalled` > 90 s)
# and raises its standing `site.health_alert` — the notifications page's Admin tab for every active admin and red on
# Admin → Servers (lib/health-alerts.ts). It does not reach this SNS topic.
#
# The site's worker has no target group, so no unhealthy-target alarm: its running task count instead (Container
# Insights is on in the cluster). Missing data = OK (before the service exists). The site raises its own "no leader for
# > 60 s" alert from every web process too.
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
