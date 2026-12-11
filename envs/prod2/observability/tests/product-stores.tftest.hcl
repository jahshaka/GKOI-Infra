# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B4: per-product store alarms, the RDS event subscription and the
# dashboard lines (mock provider: no AWS call, no state). From envs/prod2/observability:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/observability hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
#
# The data stack's state is mocked with the B2 output shapes (envs/prod2/data/outputs.tf product_db / product_valkey;
# member_clusters sorted, as modules/product-store/outputs.tf gives them). Every value is fixed.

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

# File default: the data state as prod has it today, before B2 is applied (no product_db / product_valkey at all).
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

# 1. No product outputs in the data state: nothing new, and the shared alarms and dashboard rows are as before.
run "no_product_outputs" {
  command = plan

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.pg_storage) +
      length(aws_cloudwatch_metric_alarm.pg_memory) + length(aws_cloudwatch_metric_alarm.pg_connections) +
      length(aws_cloudwatch_metric_alarm.valkey_member_memory) + length(aws_cloudwatch_metric_alarm.valkey_member_cpu) +
      length(aws_cloudwatch_metric_alarm.valkey_member_lag)
    ) == 0
    error_message = "no product in the data state: no product alarm"
  }
  assert {
    condition     = length(aws_db_event_subscription.products) == 0
    error_message = "no product instance: no event subscription"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.valkey_memory.dimensions == tomap({ ReplicationGroupId = "gkoi-prod2-valkey" }) && aws_cloudwatch_metric_alarm.rds_cpu.dimensions == tomap({ DBInstanceIdentifier = "gkoi-prod2-pg" })
    error_message = "the shared alarms are untouched until B8"
  }
  assert {
    condition = jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[3].properties.metrics == [
      ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", "gkoi-prod2-pg"],
      [".", "DatabaseConnections", ".", ".", { yAxis = "right" }],
    ]
    error_message = "the RDS widget holds exactly the two shared rows"
  }
  assert {
    condition = jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[4].properties.metrics == [
      ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "ReplicationGroupId", "gkoi-prod2-valkey"],
      [".", "EngineCPUUtilization", ".", "."],
    ]
    error_message = "the Valkey widget holds exactly the two shared rows"
  }
}

# 2. The maps exist but are empty (B2 applied with every create = false): still nothing.
run "empty_product_maps" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_instance_id = "gkoi-prod2-pg"
        valkey_id      = "gkoi-prod2-valkey"
        efs_id         = "fs-1"
        product_db     = {}
        product_valkey = {}
      }
    }
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.valkey_member_memory) +
      length(aws_cloudwatch_metric_alarm.valkey_member_lag)
    ) == 0
    error_message = "empty maps: no product alarm"
  }
  assert {
    condition     = length(aws_db_event_subscription.products) == 0
    error_message = "product_db = {}: 0 subscriptions (the spec check)"
  }
}

# 3. The spec check: fm in both maps with two members.
run "fm_in_both_maps" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_instance_id = "gkoi-prod2-pg"
        valkey_id      = "gkoi-prod2-valkey"
        efs_id         = "fs-1"
        product_db = {
          fm = {
            instance_id       = "gkoi-prod2-pg-fm"
            endpoint          = "gkoi-prod2-pg-fm.abc123.us-west-2.rds.amazonaws.com"
            port              = 5432
            security_group_id = "sg-0pgfm"
            master_secret_arn = null
          }
        }
        product_valkey = {
          fm = {
            id                = "gkoi-prod2-valkey-fm"
            secret_arn        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-AbCdEf"
            security_group_id = "sg-0valkeyfm"
            member_clusters   = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"]
          }
        }
      }
    }
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.pg_storage) +
      length(aws_cloudwatch_metric_alarm.pg_memory) + length(aws_cloudwatch_metric_alarm.pg_connections)
    ) == 4
    error_message = "exactly 4 RDS alarms for fm"
  }
  assert {
    condition = alltrue([
      for a in concat(values(aws_cloudwatch_metric_alarm.pg_cpu), values(aws_cloudwatch_metric_alarm.pg_storage), values(aws_cloudwatch_metric_alarm.pg_memory), values(aws_cloudwatch_metric_alarm.pg_connections)) :
      a.dimensions == tomap({ DBInstanceIdentifier = "gkoi-prod2-pg-fm" }) && a.namespace == "AWS/RDS"
    ])
    error_message = "every RDS alarm watches the fm instance, never the shared one"
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.pg_cpu["fm"].alarm_name == "gkoi-prod2-pg-fm-cpu-high" &&
      aws_cloudwatch_metric_alarm.pg_cpu["fm"].metric_name == "CPUUtilization" && aws_cloudwatch_metric_alarm.pg_cpu["fm"].threshold == 80 &&
      aws_cloudwatch_metric_alarm.pg_storage["fm"].metric_name == "FreeStorageSpace" && aws_cloudwatch_metric_alarm.pg_storage["fm"].comparison_operator == "LessThanThreshold" && aws_cloudwatch_metric_alarm.pg_storage["fm"].threshold == 2147483648 &&
      aws_cloudwatch_metric_alarm.pg_memory["fm"].metric_name == "FreeableMemory" && aws_cloudwatch_metric_alarm.pg_memory["fm"].threshold == 134217728 &&
      aws_cloudwatch_metric_alarm.pg_connections["fm"].metric_name == "DatabaseConnections" && aws_cloudwatch_metric_alarm.pg_connections["fm"].threshold == 160
    )
    error_message = "the same 4 RDS metrics and thresholds as the shared alarms"
  }
  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.valkey_member_memory) + length(aws_cloudwatch_metric_alarm.valkey_member_cpu) +
      length(aws_cloudwatch_metric_alarm.valkey_member_lag)
    ) == 6
    error_message = "exactly 6 Valkey alarms: 2 metrics x 2 members + 2 lag"
  }
  assert {
    condition = (
      sort(keys(aws_cloudwatch_metric_alarm.valkey_member_memory)) == tolist(["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"]) &&
      sort(keys(aws_cloudwatch_metric_alarm.valkey_member_cpu)) == tolist(["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"]) &&
      sort(keys(aws_cloudwatch_metric_alarm.valkey_member_lag)) == tolist(["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"])
    )
    error_message = "one memory, one CPU and one lag alarm per member node"
  }
  assert {
    # Each resource is walked on its own (a merge() would let the CPU entries hide the memory ones: same keys).
    condition = alltrue(concat(
      [for k, a in aws_cloudwatch_metric_alarm.valkey_member_memory : a.dimensions == tomap({ CacheClusterId = k }) && a.namespace == "AWS/ElastiCache" && a.treat_missing_data == "missing"],
      [for k, a in aws_cloudwatch_metric_alarm.valkey_member_cpu : a.dimensions == tomap({ CacheClusterId = k }) && a.namespace == "AWS/ElastiCache" && a.treat_missing_data == "missing"],
      [for k, a in aws_cloudwatch_metric_alarm.valkey_member_lag : a.dimensions == tomap({ CacheClusterId = k }) && a.namespace == "AWS/ElastiCache"],
    ))
    error_message = "every Valkey alarm uses CacheClusterId = its member, never ReplicationGroupId"
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.valkey_member_memory["gkoi-prod2-valkey-fm-002"].metric_name == "DatabaseMemoryUsagePercentage" &&
      aws_cloudwatch_metric_alarm.valkey_member_memory["gkoi-prod2-valkey-fm-002"].threshold == 75 &&
      aws_cloudwatch_metric_alarm.valkey_member_cpu["gkoi-prod2-valkey-fm-002"].metric_name == "EngineCPUUtilization" &&
      aws_cloudwatch_metric_alarm.valkey_member_cpu["gkoi-prod2-valkey-fm-002"].threshold == 80
    )
    error_message = "memory and CPU per member keep the shared thresholds"
  }
  assert {
    condition = alltrue([
      for a in values(aws_cloudwatch_metric_alarm.valkey_member_lag) :
      a.metric_name == "ReplicationLag" && a.statistic == "Maximum" && a.period == 300 && a.evaluation_periods == 2 &&
      a.threshold == 5 && a.comparison_operator == "GreaterThanThreshold" && a.treat_missing_data == "notBreaching"
    ])
    error_message = "ReplicationLag: Maximum, 300 s, 2 periods, 5 s, notBreaching (only the replica reports it)"
  }
  assert {
    condition = alltrue([
      for a in concat(values(aws_cloudwatch_metric_alarm.pg_cpu), values(aws_cloudwatch_metric_alarm.valkey_member_memory), values(aws_cloudwatch_metric_alarm.valkey_member_lag)) :
      a.alarm_actions == toset(["arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"]) && a.ok_actions == toset(["arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"])
    ])
    error_message = "the product alarms notify the home alerts topic"
  }
  assert {
    condition     = length(aws_db_event_subscription.products) == 1 && aws_db_event_subscription.products[0].source_ids == toset(["gkoi-prod2-pg-fm"])
    error_message = "1 event subscription whose source_ids hold exactly the fm instance"
  }
  assert {
    condition = (
      aws_db_event_subscription.products[0].name == "gkoi-prod2-pg-products" &&
      aws_db_event_subscription.products[0].source_type == "db-instance" &&
      aws_db_event_subscription.products[0].sns_topic == "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" &&
      aws_db_event_subscription.products[0].event_categories == toset(["failover", "failure", "availability", "low storage", "notification"])
    )
    error_message = "the subscription: db-instance events (failover, failure, availability, low storage, notification) to the home alerts topic"
  }
  assert {
    condition = jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[3].properties.metrics == [
      ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", "gkoi-prod2-pg"],
      [".", "DatabaseConnections", ".", ".", { yAxis = "right" }],
      ["AWS/RDS", "CPUUtilization", "DBInstanceIdentifier", "gkoi-prod2-pg-fm"],
      ["AWS/RDS", "DatabaseConnections", "DBInstanceIdentifier", "gkoi-prod2-pg-fm", { yAxis = "right" }],
    ]
    error_message = "the RDS widget adds the fm CPU and connections lines after the shared rows"
  }
  assert {
    condition = jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[4].properties.metrics == [
      ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "ReplicationGroupId", "gkoi-prod2-valkey"],
      [".", "EngineCPUUtilization", ".", "."],
      ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", "gkoi-prod2-valkey-fm-001"],
      ["AWS/ElastiCache", "EngineCPUUtilization", "CacheClusterId", "gkoi-prod2-valkey-fm-001"],
      ["AWS/ElastiCache", "ReplicationLag", "CacheClusterId", "gkoi-prod2-valkey-fm-001", { yAxis = "right" }],
      ["AWS/ElastiCache", "DatabaseMemoryUsagePercentage", "CacheClusterId", "gkoi-prod2-valkey-fm-002"],
      ["AWS/ElastiCache", "EngineCPUUtilization", "CacheClusterId", "gkoi-prod2-valkey-fm-002"],
      ["AWS/ElastiCache", "ReplicationLag", "CacheClusterId", "gkoi-prod2-valkey-fm-002", { yAxis = "right" }],
    ]
    error_message = "the Valkey widget adds memory, CPU and lag lines per fm member after the shared rows"
  }
}

# 4. The window's shape: four instances, three Valkeys = the spec's 34 alarms (section 8).
run "all_products" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_instance_id = "gkoi-prod2-pg"
        valkey_id      = "gkoi-prod2-valkey"
        efs_id         = "fs-1"
        product_db = {
          cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.abc123.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-0pgcms", master_secret_arn = null }
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.abc123.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-0pgengine", master_secret_arn = null }
          fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.abc123.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-0pgfm", master_secret_arn = null }
          stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc123.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-0pgstats", master_secret_arn = null }
        }
        product_valkey = {
          cms    = { id = "gkoi-prod2-valkey-cms", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/valkey-AbCdEf", security_group_id = "sg-0valkeycms", member_clusters = ["gkoi-prod2-valkey-cms-001", "gkoi-prod2-valkey-cms-002"] }
          engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-AbCdEf", security_group_id = "sg-0valkeyengine", member_clusters = ["gkoi-prod2-valkey-engine-001", "gkoi-prod2-valkey-engine-002"] }
          fm     = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-AbCdEf", security_group_id = "sg-0valkeyfm", member_clusters = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"] }
        }
      }
    }
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.pg_storage) +
      length(aws_cloudwatch_metric_alarm.pg_memory) + length(aws_cloudwatch_metric_alarm.pg_connections) +
      length(aws_cloudwatch_metric_alarm.valkey_member_memory) + length(aws_cloudwatch_metric_alarm.valkey_member_cpu) +
      length(aws_cloudwatch_metric_alarm.valkey_member_lag)
    ) == 34
    error_message = "4 x 4 RDS + 3 x 6 Valkey = 34 alarms (spec section 8)"
  }
  assert {
    condition = length(distinct(concat(
      [for a in values(aws_cloudwatch_metric_alarm.pg_cpu) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.pg_storage) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.pg_memory) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.pg_connections) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.valkey_member_memory) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.valkey_member_cpu) : a.alarm_name],
      [for a in values(aws_cloudwatch_metric_alarm.valkey_member_lag) : a.alarm_name],
      [
        aws_cloudwatch_metric_alarm.rds_cpu.alarm_name, aws_cloudwatch_metric_alarm.rds_storage.alarm_name,
        aws_cloudwatch_metric_alarm.rds_memory.alarm_name, aws_cloudwatch_metric_alarm.rds_connections.alarm_name,
        aws_cloudwatch_metric_alarm.valkey_memory.alarm_name, aws_cloudwatch_metric_alarm.valkey_cpu.alarm_name,
      ],
    ))) == 34 + 6
    error_message = "every alarm name is unique, and none clashes with the 6 shared store alarms"
  }
  assert {
    condition     = alltrue([for a in values(aws_cloudwatch_metric_alarm.valkey_member_lag) : startswith(a.alarm_name, "gkoi-prod2-")]) && alltrue([for a in values(aws_cloudwatch_metric_alarm.pg_cpu) : startswith(a.alarm_name, "gkoi-prod2-")])
    error_message = "every new alarm is found by V4 (describe-alarms --alarm-name-prefix gkoi-prod2-)"
  }
  assert {
    condition     = !contains(keys(aws_cloudwatch_metric_alarm.pg_cpu), "trial") && contains(keys(aws_cloudwatch_metric_alarm.pg_cpu), "stats")
    error_message = "stats has RDS alarms"
  }
  assert {
    condition     = length([for k, v in aws_cloudwatch_metric_alarm.valkey_member_memory : k if strcontains(k, "stats")]) == 0
    error_message = "stats has no Valkey, so no Valkey alarm"
  }
  assert {
    condition     = aws_db_event_subscription.products[0].source_ids == toset(["gkoi-prod2-pg-cms", "gkoi-prod2-pg-engine", "gkoi-prod2-pg-fm", "gkoi-prod2-pg-stats"])
    error_message = "one subscription covers every product instance"
  }
  assert {
    condition     = length(jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[3].properties.metrics) == 2 + 4 * 2 && length(jsondecode(aws_cloudwatch_dashboard.prod2.dashboard_body).widgets[4].properties.metrics) == 2 + 6 * 3
    error_message = "dashboard: 2 lines per instance, 3 lines per Valkey member, after the shared rows"
  }
}

# 5. A product in product_db only (stats has no Valkey): 4 alarms, the subscription, no Valkey alarm.
run "stats_only" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_instance_id = "gkoi-prod2-pg"
        valkey_id      = "gkoi-prod2-valkey"
        efs_id         = "fs-1"
        product_db = {
          stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc123.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-0pgstats", master_secret_arn = null }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition = (
      length(aws_cloudwatch_metric_alarm.pg_cpu) + length(aws_cloudwatch_metric_alarm.pg_storage) +
      length(aws_cloudwatch_metric_alarm.pg_memory) + length(aws_cloudwatch_metric_alarm.pg_connections)
    ) == 4 && length(aws_cloudwatch_metric_alarm.valkey_member_memory) + length(aws_cloudwatch_metric_alarm.valkey_member_cpu) + length(aws_cloudwatch_metric_alarm.valkey_member_lag) == 0
    error_message = "stats alone: 4 RDS alarms, 0 Valkey alarms"
  }
  assert {
    condition     = aws_db_event_subscription.products[0].source_ids == toset(["gkoi-prod2-pg-stats"])
    error_message = "the subscription holds exactly the stats instance"
  }
}

# 6. The lag threshold is a variable.
run "lag_threshold_variable" {
  command = plan

  variables {
    valkey_replication_lag_high_s = 10
  }

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_instance_id = "gkoi-prod2-pg"
        valkey_id      = "gkoi-prod2-valkey"
        efs_id         = "fs-1"
        product_db     = {}
        product_valkey = {
          engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-AbCdEf", security_group_id = "sg-0valkeyengine", member_clusters = ["gkoi-prod2-valkey-engine-001", "gkoi-prod2-valkey-engine-002"] }
        }
      }
    }
  }

  assert {
    condition     = alltrue([for a in values(aws_cloudwatch_metric_alarm.valkey_member_lag) : a.threshold == 10]) && length(aws_cloudwatch_metric_alarm.valkey_member_lag) == 2
    error_message = "valkey_replication_lag_high_s sets the lag threshold"
  }
}
