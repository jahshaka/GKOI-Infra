# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B5a: each ops-psql task connects to ITS app's Postgres as compute
# applied it (app_db), and the run-config carries one network per app (run_task_network_by_app) instead of the one
# shared subnets / securityGroups pair. Mock provider: no AWS call, no state. From envs/prod2/ops:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/ops hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'
#
# Three compute states: TODAY (no B3 outputs), B3 applied with db_home all "shared", and B3 with db_home.fm = "own".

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

override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_endpoint = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
      db_port     = 5432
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
# compute as TODAY (before B3 is applied): run_task_network only, no app_db / run_task_network_by_app.
override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      cluster_name     = "gkoi-prod2"
      run_task_network = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks"], assignPublicIp = "DISABLED" }
      secrets_to_fill = {
        "gkoi/prod2/cms/DB_PASSWORD"              = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-AbCdEf"
        "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-AbCdEf"
        "gkoi/prod2/fm/POSTGRES_APP_PASSWORD"     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-AbCdEf"
      }
    }
  }
}

# --- TODAY: compute has no B3 outputs -> every app gets what compute gives every service today ------------------
run "before_b3_compute_falls_back_to_shared" {
  command = plan

  assert {
    condition = alltrue([for app in ["cms", "engine", "fm"] :
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks[app]) == jsonencode({ assignPublicIp = "DISABLED", securityGroups = ["sg-tasks"], subnets = ["subnet-p1", "subnet-p2"] })
    ])
    error_message = "before B3: networks.<app> = the shared run_task_network for every app"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value)))) == jsonencode(["cluster", "families", "log_group", "networks"])
    error_message = "the run-config keys are exactly cluster, families, log_group, networks (no top-level subnets / securityGroups)"
  }
  assert {
    condition = alltrue([for app in ["cms", "engine", "fm"] :
      { for e in jsondecode(aws_ecs_task_definition.psql[app].container_definitions)[0].environment : e.name => e.value }["PGHOST"] == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" &&
      { for e in jsondecode(aws_ecs_task_definition.psql[app].container_definitions)[0].environment : e.name => e.value }["PGPORT"] == "5432"
    ])
    error_message = "before B3: every task connects to the shared endpoint, as today"
  }
}

# --- B3 applied, db_home all "shared": own networks, the shared host ---------------------------------------------
run "b3_shared_own_networks" {
  command = plan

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
          cms    = { host = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432 }
          engine = { host = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432 }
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

  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["fm"].securityGroups) == jsonencode(["sg-tasks", "sg-prod-fm"])
    error_message = "networks.fm.securityGroups = [shared, fm product SG]"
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
    condition     = !contains(keys(jsondecode(aws_ssm_parameter.run_config.value)), "securityGroups") && !contains(keys(jsondecode(aws_ssm_parameter.run_config.value)), "subnets")
    error_message = "the run-config has no top-level securityGroups / subnets (rule 10)"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value).networks))) == jsonencode(["cms", "engine", "fm"])
    error_message = "one network per task family: cms, engine, fm"
  }
  assert {
    condition = alltrue([for app in ["cms", "engine", "fm"] :
      { for e in jsondecode(aws_ecs_task_definition.psql[app].container_definitions)[0].environment : e.name => e.value }["PGHOST"] == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    ])
    error_message = "db_home shared: every task still connects to the shared endpoint"
  }
}

# --- B3 applied, db_home.fm = "own": only the fm task moves to its own instance ----------------------------------
run "b3_fm_own_host" {
  command = plan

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
          cms    = { host = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432 }
          engine = { host = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432 }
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

  assert {
    condition = (
      { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGHOST"] == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" &&
      { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGPORT"] == "5433"
    )
    error_message = "fm own: the fm task connects to app_db.fm (host and port)"
  }
  assert {
    condition = alltrue([for app in ["cms", "engine"] :
      { for e in jsondecode(aws_ecs_task_definition.psql[app].container_definitions)[0].environment : e.name => e.value }["PGHOST"] == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    ])
    error_message = "fm own: cms and engine stay on the shared endpoint"
  }
  assert {
    condition     = { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGDATABASE"] == "filemanager" && { for e in jsondecode(aws_ecs_task_definition.psql["fm"].container_definitions)[0].environment : e.name => e.value }["PGUSER"] == "filemanager_app"
    error_message = "the fm task still connects as its own role to its own database"
  }
}
