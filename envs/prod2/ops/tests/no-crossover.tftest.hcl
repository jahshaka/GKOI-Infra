# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B5a after the old shared stores were retired (2026-12-18,
# docs/runbooks/RETIRE-OLD-SHARED-STORES.md): each ops-psql task connects to ITS app's own Postgres as compute applied
# it (app_db), the plan refuses a compute host that is not that app's own instance (audit M4), and the run-config
# carries one network per app (run_task_network_by_app). No db_home switch, no fallback to the shared instance or the
# shared run_task_network. Mock provider: no AWS call, no state. From envs/prod2/ops:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/ops hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-exec-ops-psql" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:127214190346:log-group:/gkoi/prod2/ecs/ops-psql" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:task-definition/x:1", revision = 1 }
  }
}

# data as on PROD after the retirement: the per-product stores only.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
        engine = { endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432 }
        fm     = { endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5433 }
        stats  = { endpoint = "gkoi-prod2-pg-stats.x.us-west-2.rds.amazonaws.com", port = 5432 }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = { ci-postgres = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/ci-postgres" }
    }
  }
}
# compute as on PROD: every app on its own instance, one run-task network per app.
override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      cluster_name     = "gkoi-prod2"
      run_task_network = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks"], assignPublicIp = "DISABLED" }
      run_task_network_by_app = {
        cms    = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-cms"], assignPublicIp = "DISABLED" }
        engine = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-engine"], assignPublicIp = "DISABLED" }
        fm     = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-fm"], assignPublicIp = "DISABLED" }
      }
      app_db = {
        cms    = { host = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
        engine = { host = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432 }
        fm     = { host = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5433 }
      }
      secrets_to_fill = {
        "gkoi/prod2/cms/DB_PASSWORD"              = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-AbCdEf"
        "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-AbCdEf"
        "gkoi/prod2/fm/POSTGRES_APP_PASSWORD"     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-AbCdEf"
      }
    }
  }
}

# --- each task on its app's own instance, from its app's own network ----------------------------------------------
run "own_hosts_own_networks" {
  command = plan

  assert {
    condition = alltrue([for app, host in {
      cms    = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com"
      engine = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com"
      fm     = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com"
      } : { for e in jsondecode(aws_ecs_task_definition.psql[app].container_definitions)[0].environment : e.name => e.value }["PGHOST"] == host
    ])
    error_message = "every task connects to its app's own instance"
  }
  assert {
    condition     = { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGPORT"] == "5433"
    error_message = "the port comes from compute's app_db too"
  }
  assert {
    condition     = { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGDATABASE"] == "filemanager" && { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGUSER"] == "filemanager_app"
    error_message = "the fm task connects as its own role to its own database"
  }
  assert {
    condition = alltrue([for app, sg in { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" } :
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks[app]) == jsonencode({ assignPublicIp = "DISABLED", securityGroups = ["sg-tasks", sg], subnets = ["subnet-p1", "subnet-p2"] })
    ])
    error_message = "each app's network = the subnets + [shared, its own product SG], no public IP"
  }
  assert {
    condition = alltrue([for app, other in { cms = ["sg-prod-engine", "sg-prod-fm"], engine = ["sg-prod-cms", "sg-prod-fm"], fm = ["sg-prod-cms", "sg-prod-engine"] } :
      length(setintersection(toset(jsondecode(aws_ssm_parameter.run_config.value).networks[app].securityGroups), toset(other))) == 0
    ])
    error_message = "no app's network holds another product's SG"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value)))) == jsonencode(["cluster", "families", "log_group", "networks"])
    error_message = "the run-config keys are exactly cluster, families, log_group, networks (no top-level subnets / securityGroups)"
  }
  assert {
    condition     = jsonencode(output.homes) == jsonencode({ cms = { pghost = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com" }, engine = { pghost = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com" }, fm = { pghost = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" } })
    error_message = "output homes: each app's own instance: ${jsonencode(output.homes)}"
  }
}

# --- audit M4: a compute host that is not the app's own instance is refused ----------------------------------------
run "compute_host_not_own_refused" {
  command = plan

  override_data {
    target = data.terraform_remote_state.compute
    values = {
      outputs = {
        cluster_name = "gkoi-prod2"
        run_task_network_by_app = {
          cms    = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-cms"], assignPublicIp = "DISABLED" }
          engine = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-engine"], assignPublicIp = "DISABLED" }
          fm     = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-fm"], assignPublicIp = "DISABLED" }
        }
        app_db = {
          cms    = { host = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
          engine = { host = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432 }
          fm     = { host = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432 }
        }
        secrets_to_fill = {
          "gkoi/prod2/cms/DB_PASSWORD"              = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-AbCdEf"
          "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-AbCdEf"
          "gkoi/prod2/fm/POSTGRES_APP_PASSWORD"     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-AbCdEf"
        }
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.psql["fm"]]
}

# --- the data stack without an app's own store: refused (no shared instance to fall back to) ------------------------
run "missing_own_store_refused" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db = {
          cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
          engine = { endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432 }
        }
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.psql["fm"]]
}
