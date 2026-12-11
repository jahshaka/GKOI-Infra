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

override_data {
  target = data.terraform_remote_state.network
  values = { outputs = {} }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_arn_suffix = "app/gkoi-prod2/1"
      target_groups  = { engine-api = { arn_suffix = "targetgroup/engine/1" } }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_instance_id = "gkoi-prod2-pg"
      valkey_id      = "gkoi-prod2-valkey"
      efs_id         = "fs-1"
    }
  }
}

run "q11_totals" {
  command = apply

  assert {
    condition     = length(module.stream_events_usw2.metrics) == 10 && length(module.stream_events_euc1[0].metrics) == 9 && length(module.stream_events_use1[0].metrics) == 9 && length(module.stream_events_apne1[0].metrics) == 9 && length(module.stream_events_apse1[0].metrics) == 9
    error_message = "9 media filters per enabled region; the home region adds the api's IngestNoFreshReport"
  }
  assert {
    condition     = contains(module.stream_events_usw2.metrics, "IngestNoFreshReport") && !contains(module.stream_events_euc1[0].metrics, "IngestNoFreshReport")
    error_message = "the Q17.9 line is counted on the api's log group only (home region)"
  }
  assert {
    condition     = module.stream_events_euc1[0].filters["PackagerSizeErrors"].log_group == "/gkoi/prod2/media/euc1/container"
    error_message = "a region's media filters read that region's container log group"
  }
  assert {
    condition     = module.stream_events_usw2.filters["IngestNoFreshReport"].log_group == "/gkoi/prod2/ecs/engine-api"
    error_message = "the api filter reads the engine api's log group"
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
