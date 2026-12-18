# Offline checks of the site roles' observability (GKOIBuilder SPEC-SITE-ROLES-V1 §6 (2)): the api target group's
# unhealthy alarm follows edge-alb's output, the worker's running-task alarm, the per-role dashboard widget (mock provider).

mock_provider "aws" {
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" }
  }
}
mock_provider "aws" {
  alias = "euc1"
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-central-1:127214190346:gkoi-ops-alerts" }
  }
}
mock_provider "aws" {
  alias = "use1"
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts" }
  }
}
mock_provider "aws" {
  alias = "apne1"
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-northeast-1:127214190346:gkoi-ops-alerts" }
  }
}
mock_provider "aws" {
  alias = "apse1"
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:ap-southeast-1:127214190346:gkoi-ops-alerts" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = { outputs = {} }
}
override_data {
  target = data.terraform_remote_state.data
  values = { outputs = { db_instance_id = "gkoi-prod2-pg", valkey_id = "gkoi-prod2-valkey", efs_id = "fs-1" } }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_arn_suffix = "app/gkoi-prod2/1"
      target_groups  = { cms = { arn_suffix = "targetgroup/cms/1" }, cms-api = { arn_suffix = "targetgroup/cms-api/2" } }
    }
  }
}

run "site_roles_alarms_and_widget" {
  command = plan
  assert {
    condition     = aws_cloudwatch_metric_alarm.tg_unhealthy["cms-api"].alarm_name == "gkoi-prod2-cms-api-unhealthy" && aws_cloudwatch_metric_alarm.tg_unhealthy["cms-api"].dimensions["TargetGroup"] == "targetgroup/cms-api/2"
    error_message = "cms-api's target group gets the unhealthy-target alarm from edge-alb's output"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.site_worker_running.dimensions == tomap({ ClusterName = "gkoi-prod2", ServiceName = "cms-worker" }) && aws_cloudwatch_metric_alarm.site_worker_running.comparison_operator == "LessThanThreshold" && aws_cloudwatch_metric_alarm.site_worker_running.threshold == 1 && aws_cloudwatch_metric_alarm.site_worker_running.treat_missing_data == "notBreaching"
    error_message = "the worker's running-task alarm"
  }
  assert {
    condition     = length(jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets) == 7 && length(jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[6].properties.metrics) == 6 && jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[6].properties.metrics[2] == ["AWS/ECS", "CPUUtilization", "ClusterName", "gkoi-prod2", "ServiceName", "cms-api"]
    error_message = "the per-role widget: CPU + memory for cms, cms-api, cms-worker, appended last (the earlier widgets keep their places)"
  }
}

run "site_web_target_groups_alarms" {
  command = plan
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.site_no_healthy_target["cms-api"].metric_name == "HealthyHostCount" &&
      aws_cloudwatch_metric_alarm.site_no_healthy_target["cms-api"].treat_missing_data == "breaching" &&
      aws_cloudwatch_metric_alarm.site_no_healthy_target["cms-api"].comparison_operator == "LessThanThreshold" &&
      aws_cloudwatch_metric_alarm.site_no_healthy_target["cms"].dimensions["TargetGroup"] == "targetgroup/cms/1" &&
      aws_cloudwatch_metric_alarm.site_target_5xx["cms-api"].metric_name == "HTTPCode_Target_5XX_Count" &&
      aws_cloudwatch_metric_alarm.site_target_5xx["cms"].threshold == 20 &&
      length(aws_cloudwatch_metric_alarm.site_no_healthy_target) == 2 && length(aws_cloudwatch_metric_alarm.site_target_5xx) == 2
    )
    error_message = "S3: no-healthy-target (missing = breaching) and target-5xx alarms for cms and cms-api only"
  }
}
