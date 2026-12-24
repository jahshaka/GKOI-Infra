# Offline checks of va-observability (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B6). Mock provider: no AWS call, no state.

mock_provider "aws" {
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts" }
  }
}

override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_arn_suffix = "app/gkoi-prod2/1"
      target_groups = {
        cms        = { arn_suffix = "targetgroup/cms/1" }
        cms-api    = { arn_suffix = "targetgroup/cms-api/2" }
        engine-api = { arn_suffix = "targetgroup/engine-api/3" }
        fm-api     = { arn_suffix = "targetgroup/fm-api/4" }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      efs_id = "fs-site"
      product_db = {
        cms    = { instance_id = "gkoi-prod2-pg-cms" }
        engine = { instance_id = "gkoi-prod2-pg-engine" }
        fm     = { instance_id = "gkoi-prod2-pg-fm" }
        stats  = { instance_id = "gkoi-prod2-pg-stats" }
      }
      product_valkey = {
        cms    = { id = "gkoi-prod2-valkey-cms", member_clusters = ["gkoi-prod2-valkey-cms-001", "gkoi-prod2-valkey-cms-002"] }
        engine = { id = "gkoi-prod2-valkey-engine", member_clusters = ["gkoi-prod2-valkey-engine-001", "gkoi-prod2-valkey-engine-002"] }
        fm     = { id = "gkoi-prod2-valkey-fm", member_clusters = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"] }
      }
    }
  }
}

run "silent_before_the_switch" {
  command = plan
  variables { control_home = "usw2" }

  assert {
    condition = alltrue([for a in concat(
      [aws_cloudwatch_metric_alarm.alb_5xx, aws_cloudwatch_metric_alarm.efs_io_limit, aws_cloudwatch_metric_alarm.site_worker_running],
      values(aws_cloudwatch_metric_alarm.tg_unhealthy), values(aws_cloudwatch_metric_alarm.pg_cpu), values(aws_cloudwatch_metric_alarm.pg_storage),
      values(aws_cloudwatch_metric_alarm.pg_memory), values(aws_cloudwatch_metric_alarm.pg_connections), values(aws_cloudwatch_metric_alarm.valkey_member_memory),
      values(aws_cloudwatch_metric_alarm.valkey_member_cpu), values(aws_cloudwatch_metric_alarm.valkey_member_lag),
      values(aws_cloudwatch_metric_alarm.site_no_healthy_target), values(aws_cloudwatch_metric_alarm.site_target_5xx),
    ) : length(coalesce(a.alarm_actions, [])) == 0 && length(coalesce(a.ok_actions, [])) == 0 && length(coalesce(a.insufficient_data_actions, [])) == 0])
    error_message = "at usw2 no alarm may have an action"
  }
  assert {
    condition     = aws_db_event_subscription.products.enabled == false && output.alerts_on == false
    error_message = "at usw2 the RDS event subscription is off"
  }
}

run "loud_after_the_switch" {
  command = plan
  variables { control_home = "use1" }

  assert {
    condition = alltrue([for a in concat(
      [aws_cloudwatch_metric_alarm.alb_5xx, aws_cloudwatch_metric_alarm.efs_io_limit, aws_cloudwatch_metric_alarm.site_worker_running],
      values(aws_cloudwatch_metric_alarm.tg_unhealthy), values(aws_cloudwatch_metric_alarm.pg_cpu), values(aws_cloudwatch_metric_alarm.pg_storage),
      values(aws_cloudwatch_metric_alarm.pg_memory), values(aws_cloudwatch_metric_alarm.pg_connections), values(aws_cloudwatch_metric_alarm.valkey_member_memory),
      values(aws_cloudwatch_metric_alarm.valkey_member_cpu), values(aws_cloudwatch_metric_alarm.valkey_member_lag),
      values(aws_cloudwatch_metric_alarm.site_no_healthy_target), values(aws_cloudwatch_metric_alarm.site_target_5xx),
      ) : a.alarm_actions == toset(["arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts"]) && a.ok_actions == toset(["arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts"])
    ])
    error_message = "at use1 every alarm rings the us-east-1 topic"
  }
  assert {
    condition = (
      aws_db_event_subscription.products.enabled == true &&
      aws_db_event_subscription.products.sns_topic == "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts" &&
      aws_db_event_subscription.products.source_ids == toset(["gkoi-prod2-pg-cms", "gkoi-prod2-pg-engine", "gkoi-prod2-pg-fm", "gkoi-prod2-pg-stats"])
    )
    error_message = "at use1 the four databases' events reach the topic"
  }
  # 1 ALB + 4 unhealthy + 1 EFS + 4x4 Postgres + 3x6 Valkey + 2 + 2 site + 1 worker
  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.tg_unhealthy) == 4 && length(aws_cloudwatch_metric_alarm.site_no_healthy_target) == 2 && length(aws_cloudwatch_metric_alarm.site_target_5xx) == 2 &&
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.pg_storage) + length(aws_cloudwatch_metric_alarm.pg_memory) + length(aws_cloudwatch_metric_alarm.pg_connections) == 16 &&
      length(aws_cloudwatch_metric_alarm.valkey_member_memory) + length(aws_cloudwatch_metric_alarm.valkey_member_cpu) + length(aws_cloudwatch_metric_alarm.valkey_member_lag) == 18
    )
    error_message = "one alarm per target group, database metric and Valkey member"
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.efs_io_limit.dimensions == tomap({ FileSystemId = "fs-site" }) &&
      aws_cloudwatch_metric_alarm.alb_5xx.dimensions == tomap({ LoadBalancer = "app/gkoi-prod2/1" }) &&
      aws_cloudwatch_metric_alarm.tg_unhealthy["fm-api"].dimensions == tomap({ LoadBalancer = "app/gkoi-prod2/1", TargetGroup = "targetgroup/fm-api/4" })
    )
    error_message = "the alarms watch the new disk and load balancer"
  }
}

run "log_groups" {
  command = plan

  assert {
    condition = toset(output.log_groups) == toset([
      "/gkoi/prod2/ecs/cms-server", "/gkoi/prod2/ecs/cms-nginx", "/gkoi/prod2/ecs/cms-migrate",
      "/gkoi/prod2/ecs/engine-api", "/gkoi/prod2/ecs/engine-worker", "/gkoi/prod2/ecs/engine-web", "/gkoi/prod2/ecs/engine-migrate",
      "/gkoi/prod2/ecs/fm-api", "/gkoi/prod2/ecs/fm-worker", "/gkoi/prod2/ecs/fm-web", "/gkoi/prod2/ecs/fm-migrate", "/gkoi/prod2/ops",
    ])
    error_message = "the control plane's log groups, no box group: ${jsonencode(output.log_groups)}"
  }
  assert {
    condition     = var.log_retention_days == 30
    error_message = "the control plane's logs are kept 30 days"
  }
  assert {
    condition     = jsonencode(output.streaming_event_metrics) == jsonencode(["IngestNoFreshReport"]) && module.stream_events.filters["IngestNoFreshReport"].log_group == "/gkoi/prod2/ecs/engine-api"
    error_message = "one filter, on the engine api's log; the media boxes' filters stay in observability"
  }
}

run "alarm_settings_and_two_dashboards" {
  command = plan

  assert {
    condition = (
      length(regexall("(?m)^resource \"aws_cloudwatch_dashboard\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 2 &&
      length(fileset(path.module, "*.tf")) == 5 && aws_cloudwatch_dashboard.home.dashboard_name == "gkoi-prod2-home" &&
      aws_cloudwatch_dashboard.cdn.dashboard_name == "gkoi-prod2-cdn"
    )
    error_message = "dashboard names are account-wide: exactly two here, gkoi-prod2-home and gkoi-prod2-cdn"
  }
  # The additional CloudFront metrics: on for exactly these six distributions.
  assert {
    condition = { for k, s in aws_cloudfront_monitoring_subscription.cdn :
      k => "${s.distribution_id} ${s.monitoring_subscription[0].realtime_metrics_subscription_config[0].realtime_metrics_subscription_status}"
      } == {
      labs = "E28154TBILFIGK Enabled"
      cdn  = "E16YQ7HYLBQUPQ Enabled"
      dl   = "E27Z0UTJK9ZKID Enabled"
      www  = "E32GUUVFJFZWS7 Enabled"
      live = "E18952ZBU48RL9 Enabled"
      vod  = "E2LXDFW5VZ1UHD Enabled"
    }
    error_message = "the additional metrics are not on for exactly the six distributions"
  }
  # The CDN dashboard: every metric with its statistic, per distribution, from us-east-1 / Global.
  assert {
    condition = (
      alltrue([for w in jsondecode(aws_cloudwatch_dashboard.cdn.dashboard_body).widgets : w.properties.region == "us-east-1"]) &&
      toset(flatten([for w in jsondecode(aws_cloudwatch_dashboard.cdn.dashboard_body).widgets : [
        for m in w.properties.metrics : "${join(" ", slice(m, 0, 6))} ${try(m[6].stat, w.properties.stat)}"
        ]])) == toset(flatten([
        for id in ["E28154TBILFIGK", "E16YQ7HYLBQUPQ", "E27Z0UTJK9ZKID", "E32GUUVFJFZWS7", "E18952ZBU48RL9", "E2LXDFW5VZ1UHD"] : [
          for m in ["CacheHitRate Average", "OriginLatency p50", "OriginLatency p95", "4xxErrorRate Average", "401ErrorRate Average",
          "403ErrorRate Average", "404ErrorRate Average", "5xxErrorRate Average", "BytesDownloaded Sum"] :
          "AWS/CloudFront ${split(" ", m)[0]} DistributionId ${id} Region Global ${split(" ", m)[1]}"
        ]
      ]))
    )
    error_message = "a CDN graph is missing, or reads another metric, statistic, distribution or region"
  }
  # Every graph reads us-east-1 and this side's own load balancer, databases, Valkey nodes, disk and services.
  assert {
    condition = (
      alltrue([for w in jsondecode(aws_cloudwatch_dashboard.home.dashboard_body).widgets : w.properties.region == "us-east-1" if w.type == "metric"]) &&
      jsonencode({ for w in jsondecode(aws_cloudwatch_dashboard.home.dashboard_body).widgets : w.properties.title => sort(distinct([
        for m in w.properties.metrics : join(" ", [m[0], m[2], try(m[4] == "ServiceName" ? m[5] : m[3], m[3])]) if m[0] != "."
        ])) if w.type == "metric" }) == jsonencode({
        "ALB requests / 5xx"                                                          = ["AWS/ApplicationELB LoadBalancer app/gkoi-prod2/1"]
        "ALB target response time (p95)"                                              = ["AWS/ApplicationELB LoadBalancer app/gkoi-prod2/1"]
        "EFS IO limit / throughput"                                                   = ["AWS/EFS FileSystemId fs-site"]
        "RDS CPU / connections"                                                       = [for p in ["cms", "engine", "fm", "stats"] : "AWS/RDS DBInstanceIdentifier gkoi-prod2-pg-${p}"]
        "Site roles: CPU / memory % per service (front end cms, cms-api, cms-worker)" = [for s in ["cms", "cms-api", "cms-worker"] : "AWS/ECS ClusterName ${s}"]
        "Valkey memory % / engine CPU"                                                = flatten([for p in ["cms", "engine", "fm"] : [for n in ["001", "002"] : "AWS/ElastiCache CacheClusterId gkoi-prod2-valkey-${p}-${n}"]])
      })
    )
    error_message = "a graph is missing, or reads another region or resource"
  }
  # When each alarm rings: metric, statistic, period × periods, threshold, what missing data means. One line per alarm
  # resource; an alarm that is added gets a line here.
  assert {
    condition = jsonencode({ for n, alarms in {
      alb_5xx                = [aws_cloudwatch_metric_alarm.alb_5xx]
      efs_io_limit           = [aws_cloudwatch_metric_alarm.efs_io_limit]
      pg_connections         = values(aws_cloudwatch_metric_alarm.pg_connections)
      pg_cpu                 = values(aws_cloudwatch_metric_alarm.pg_cpu)
      pg_memory              = values(aws_cloudwatch_metric_alarm.pg_memory)
      pg_storage             = values(aws_cloudwatch_metric_alarm.pg_storage)
      site_no_healthy_target = values(aws_cloudwatch_metric_alarm.site_no_healthy_target)
      site_target_5xx        = values(aws_cloudwatch_metric_alarm.site_target_5xx)
      site_worker_running    = [aws_cloudwatch_metric_alarm.site_worker_running]
      tg_unhealthy           = values(aws_cloudwatch_metric_alarm.tg_unhealthy)
      valkey_member_cpu      = values(aws_cloudwatch_metric_alarm.valkey_member_cpu)
      valkey_member_lag      = values(aws_cloudwatch_metric_alarm.valkey_member_lag)
      valkey_member_memory   = values(aws_cloudwatch_metric_alarm.valkey_member_memory)
      } : n => distinct([for a in alarms :
        "${a.namespace} ${a.metric_name} ${a.statistic} ${a.period}s×${a.evaluation_periods} ${a.comparison_operator} ${a.threshold}, missing: ${a.treat_missing_data}"
      ]) }) == jsonencode({
      alb_5xx                = ["AWS/ApplicationELB HTTPCode_ELB_5XX_Count Sum 300s×1 GreaterThanThreshold 20, missing: notBreaching"]
      efs_io_limit           = ["AWS/EFS PercentIOLimit Maximum 300s×3 GreaterThanThreshold 90, missing: notBreaching"]
      pg_connections         = ["AWS/RDS DatabaseConnections Maximum 300s×2 GreaterThanThreshold 160, missing: missing"]
      pg_cpu                 = ["AWS/RDS CPUUtilization Average 300s×3 GreaterThanThreshold 80, missing: missing"]
      pg_memory              = ["AWS/RDS FreeableMemory Minimum 300s×3 LessThanThreshold 134217728, missing: missing"]
      pg_storage             = ["AWS/RDS FreeStorageSpace Minimum 300s×1 LessThanThreshold 2147483648, missing: missing"]
      site_no_healthy_target = ["AWS/ApplicationELB HealthyHostCount Minimum 60s×3 LessThanThreshold 1, missing: breaching"]
      site_target_5xx        = ["AWS/ApplicationELB HTTPCode_Target_5XX_Count Sum 300s×1 GreaterThanThreshold 20, missing: notBreaching"]
      site_worker_running    = ["ECS/ContainerInsights RunningTaskCount Minimum 60s×5 LessThanThreshold 1, missing: notBreaching"]
      tg_unhealthy           = ["AWS/ApplicationELB UnHealthyHostCount Maximum 60s×5 GreaterThanThreshold 0, missing: notBreaching"]
      valkey_member_cpu      = ["AWS/ElastiCache EngineCPUUtilization Average 300s×3 GreaterThanThreshold 80, missing: missing"]
      valkey_member_lag      = ["AWS/ElastiCache ReplicationLag Maximum 300s×2 GreaterThanThreshold 5, missing: notBreaching"]
      valkey_member_memory   = ["AWS/ElastiCache DatabaseMemoryUsagePercentage Maximum 300s×2 GreaterThanThreshold 75, missing: missing"]
    }) && length(regexall("(?m)^resource \"aws_cloudwatch_metric_alarm\"", file("${path.module}/main.tf"))) == 13
    error_message = "an alarm's metric, period, threshold or missing-data rule, or an alarm without a line here"
  }
  # What each alarm watches: its own database, Valkey node, target group or service.
  assert {
    condition = (
      alltrue(flatten([for set in [aws_cloudwatch_metric_alarm.pg_cpu, aws_cloudwatch_metric_alarm.pg_storage, aws_cloudwatch_metric_alarm.pg_memory, aws_cloudwatch_metric_alarm.pg_connections] :
        [for p, a in set : a.dimensions == tomap({ DBInstanceIdentifier = "gkoi-prod2-pg-${p}" }) && startswith(a.alarm_name, "gkoi-prod2-pg-${p}-")]
      ])) &&
      alltrue(flatten([for set in [aws_cloudwatch_metric_alarm.valkey_member_memory, aws_cloudwatch_metric_alarm.valkey_member_cpu, aws_cloudwatch_metric_alarm.valkey_member_lag] :
        [for m, a in set : a.dimensions == tomap({ CacheClusterId = m }) && startswith(a.alarm_name, "${m}-")]
      ])) &&
      alltrue(flatten([for set in [aws_cloudwatch_metric_alarm.site_no_healthy_target, aws_cloudwatch_metric_alarm.site_target_5xx] :
        [for k, tg in { cms = "targetgroup/cms/1", cms-api = "targetgroup/cms-api/2" } : set[k].dimensions == tomap({ LoadBalancer = "app/gkoi-prod2/1", TargetGroup = tg })]
      ])) &&
      aws_cloudwatch_metric_alarm.site_worker_running.dimensions == tomap({ ClusterName = "gkoi-prod2", ServiceName = "cms-worker" })
    )
    error_message = "an alarm watches another object than its own"
  }
}

run "the_committed_file_decides" {
  command = plan
  assert {
    condition     = output.alerts_on == (jsondecode(file("${path.module}/../control-home.json")).home == "use1")
    error_message = "without the variable the switch is control-home.json"
  }
}

run "unknown_home_refused" {
  command = plan
  variables { control_home = "euc1" }
  expect_failures = [aws_cloudwatch_metric_alarm.alb_5xx]
}
