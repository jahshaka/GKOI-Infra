# Offline checks of Q11's streaming totals + dashboard (mock provider: no AWS call, no state). From envs/prod2/observability:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/observability hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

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

run "q11_totals" {
  command = apply

  assert {
    condition     = length(module.stream_events_usw2.metrics) == 9 && length(module.stream_events_euc1[0].metrics) == 9 && length(module.stream_events_use1[0].metrics) == 9 && length(module.stream_events_apne1[0].metrics) == 9 && length(module.stream_events_apse1[0].metrics) == 9
    error_message = "the 9 media filters per enabled region, us-west-2 like the others"
  }
  assert {
    condition     = !anytrue([for metrics in values(output.streaming_event_metrics) : contains(metrics, "IngestNoFreshReport")])
    error_message = "the Q17.9 filter is va-observability's (the engine api logs in us-east-1), none here"
  }
  assert {
    condition     = module.stream_events_euc1[0].filters["PackagerSizeErrors"].log_group == "/gkoi/prod2/media/euc1/container"
    error_message = "a region's media filters read that region's container log group"
  }
  assert {
    condition     = alltrue([for f in module.stream_events_usw2.filters : f.log_group == "/gkoi/prod2/media/usw2/container"])
    error_message = "us-west-2's filters read its media box's log group only"
  }
  # What the engine publishes itself is in us-east-1, where the control plane runs; each event line names its own region.
  assert {
    condition = jsonencode({ for w in jsondecode(aws_cloudwatch_dashboard.streaming_event.dashboard_body).widgets : split(" ", w.properties.title)[0] => w.properties.region
      if w.type == "metric" && anytrue([for s in ["LiveSessions", "StandbySessions", "IngestNoFreshReport"] : strcontains(jsonencode(w), s)])
    }) == jsonencode({ Live = "us-east-1", "Q17.9:" = "us-east-1", Standby = "us-east-1" })
    error_message = "the live-sessions, standby-sessions and Q17.9 widgets read us-east-1"
  }
  assert {
    condition = alltrue([for w in jsondecode(aws_cloudwatch_dashboard.streaming_event.dashboard_body).widgets : jsonencode([for m in w.properties.metrics : m[2].region]) ==
      jsonencode(["ap-northeast-1", "ap-southeast-1", "eu-central-1", "us-east-1", "us-west-2"])
    if w.type == "metric" && strcontains(jsonencode(w), "\"label\":\"usw2\"")])
    error_message = "an event widget's five lines each read their own region"
  }
  # The stack keeps the topics the media and game stacks read, and every log group: the boxes' and the old ecs / ops ones.
  assert {
    condition     = jsonencode(keys(output.alerts_topic_arns)) == jsonencode(["apne1", "apse1", "euc1", "use1", "usw2"]) && length(module.logs_usw2.log_groups) == 11 + 1 + 6 && length(output.log_groups) == 18 + 4 * 6
    error_message = "a topic per region; 18 log groups in us-west-2 and 6 in each other region"
  }
  assert {
    condition     = length(regexall("aws_cloudwatch_metric_alarm|aws_db_event_subscription|terraform_remote_state", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0
    error_message = "no control-plane alarm, no RDS subscription and no read of another stack's state here"
  }
  assert {
    condition = alltrue([
      for f in module.stream_events_use1[0].filters : (
        startswith(f.pattern, "\"") && endswith(f.pattern, "\"") &&
        f.namespace == "GKOI/Streaming" &&
        f.value == "1" &&
        length(coalesce(f.dimensions, {})) == 0 &&
        f.default_value == null
      )
    ])
    error_message = "every filter: an exact quoted term, GKOI/Streaming, value 1, NO dimension (a total, never per stream), no default value"
  }
  assert {
    condition     = module.stream_events_usw2.filters["IngestStalls"].pattern == "\"the session's ingest STALLED\""
    error_message = "the stall filter counts the STALLED line only"
  }
  assert {
    condition     = aws_cloudwatch_dashboard.streaming_event.dashboard_name == "gkoi-prod2-streaming-event"
    error_message = "one dashboard"
  }
  assert {
    condition     = length(jsondecode(aws_cloudwatch_dashboard.streaming_event.dashboard_body).widgets) == 1 + 2 + 9 + 1 + 5
    error_message = "header + 2 engine gauges + 9 event widgets + the api widget + one ENA widget per media region"
  }
  assert {
    condition     = length([for w in jsondecode(aws_cloudwatch_dashboard.streaming_event.dashboard_body).widgets : w if w.type == "alarm"]) == 0
    error_message = "no alarms"
  }
}
