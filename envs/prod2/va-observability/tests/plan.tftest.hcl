# Offline checks of va-observability (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B6). Mock provider: no AWS call, no state.
# The comparisons with envs/prod2/observability read its files; they go when its home part is removed (G4).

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
    condition = jsonencode(var.ecs_log_streams) == jsonencode(flatten(regexall("\"([a-z-]+)\"",
    regex("(?s)variable \"ecs_log_streams\".*?default = \\[(.*?)\\]", file("${path.module}/../observability/variables.tf"))[0])))
    error_message = "the names differ from the observability stack's"
  }
  assert {
    condition     = jsonencode(output.streaming_event_metrics) == jsonencode(["IngestNoFreshReport"]) && module.stream_events.filters["IngestNoFreshReport"].log_group == "/gkoi/prod2/ecs/engine-api"
    error_message = "one filter, on the engine api's log; the media boxes' filters stay in observability"
  }
}

run "same_alarms_as_observability_and_no_dashboard" {
  command = plan

  assert {
    condition     = length(regexall("aws_cloudwatch_dashboard", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0 && length(fileset(path.module, "*.tf")) == 5
    error_message = "dashboard names are account-wide: none here"
  }
  # Every setting of every alarm, in file order.
  assert {
    condition = (
      length(regexall("(?m)^resource \"aws_cloudwatch_metric_alarm\"", file("${path.module}/main.tf"))) == 13 &&
      jsonencode(regexall("(?m)^(?:resource \"aws_cloudwatch_metric_alarm\"|  (?:for_each|alarm_name|namespace|metric_name|dimensions|statistic|period|evaluation_periods|threshold|comparison_operator|treat_missing_data|alarm_actions|ok_actions) ).*$", split("module \"stream_events\"", file("${path.module}/main.tf"))[0])) ==
      jsonencode(regexall("(?m)^(?:resource \"aws_cloudwatch_metric_alarm\"|  (?:for_each|alarm_name|namespace|metric_name|dimensions|statistic|period|evaluation_periods|threshold|comparison_operator|treat_missing_data|alarm_actions|ok_actions) ).*$", file("${path.module}/../observability/main.tf")))
    )
    error_message = "an alarm differs from the observability stack's"
  }
  assert {
    condition = alltrue([for v in ["log_retention_days", "rds_cpu_high_pct", "rds_free_storage_low_bytes", "rds_freeable_memory_low_bytes", "rds_connections_high", "valkey_memory_high_pct", "alb_5xx_per_5min", "valkey_replication_lag_high_s", "site_role_target_groups", "ecs_cluster_name"] :
      regex("(?s)variable \"${v}\" \\{.*?default\\s*=\\s*([^\\n]+)", file("${path.module}/variables.tf"))[0] ==
      regex("(?s)variable \"${v}\" \\{.*?default\\s*=\\s*([^\\n]+)", file("${path.module}/../observability/variables.tf"))[0]
    ])
    error_message = "a threshold differs from the observability stack's"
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
