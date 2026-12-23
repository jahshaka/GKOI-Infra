# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 in compute after the old shared stores were retired (2026-12-18,
# docs/runbooks/RETIRE-OLD-SHARED-STORES.md): every app runs on ITS OWN Postgres (no db_home switch any more), each
# app's tasks carry [shared tasks SG, its own product SG], and the per-app run-task network (mock provider: no AWS call,
# no state). Its own file with its own mocks: plan.tftest.hcl's first run fails and skips the rest. From
# envs/prod2/compute:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/compute hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'
#
# The env is read where it is FINAL: the container definitions (after var.*_env is merged last) and, for the
# migrators, the task definition's own container_definitions JSON.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/edge/live-origin-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/x-AbCdEf" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:task-definition/x:1", revision = 1 }
  }
  mock_resource "aws_ecs_service" {
    defaults = { id = "arn:aws:ecs:us-west-2:127214190346:service/gkoi-prod2/x" }
  }
}

# network: the shared tasks SG plus one SG per product.
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_cidr                   = "10.10.0.0/16"
      home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
      home_private_cidrs          = ["10.10.128.0/20", "10.10.144.0/20"]
      home_nat_public_ips         = ["32.189.104.202"]
      ecs_tasks_security_group_id = "sg-tasks"
      product_task_security_group_ids = {
        cms    = "sg-prod-cms"
        engine = "sg-prod-engine"
        fm     = "sg-prod-fm"
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      target_groups = {
        cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
        engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
        fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
        fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
      }
      engine_internal = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
      private_services = {
        files_url           = "http://internal-gkoi-prod2-engine-internal.example:3200"
        engine_url          = "http://internal-gkoi-prod2-engine-internal.example:3100"
        fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1"
      }
    }
  }
}
# data as on PROD after the retirement: the per-product stores only (no db_endpoint / db_port outputs any more).
# Distinct ports per product so a host taken from the wrong product is caught.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
      rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
      vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
      product_db = {
        cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = null }
        engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5433, security_group_id = "sg-pg-engine", master_secret_arn = null }
        fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5434, security_group_id = "sg-pg-fm", master_secret_arn = null }
        stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = {
        cms-server    = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/cms-server"
        cms-nginx     = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/cms-nginx"
        engine-api    = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/engine-api"
        engine-worker = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/engine-worker"
        engine-edge   = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/engine-edge"
        fm-api        = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/fm-api"
        fm-worker     = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/fm-worker"
        fm-web        = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/fm-web"
      }
    }
  }
}

variables {
  control_home = "usw2" # pinned: never envs/prod2/control-home.json's current step
  # The site roles' switches, pinned (never envs/prod2/site-roles.json's current step): today's shape before the split.
  cms_split           = false
  cms_frontend_role   = "all"
  cms_size            = { cpu = 1024, memory = 2048 }
  cms_worker_capacity = { min = 1, max = 1 }
}

# (1) Every app (server / api / worker / migrator) on its own instance, host AND port; every task SG list = [shared, own].
run "each_app_on_its_own_instance" {
  command = apply
  assert {
    condition = (
      one([for e in local.cms_server.environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com" &&
      one([for e in local.cms_server.environment : e.value if e.name == "DB_PORT"]) == "5432" &&
      one([for e in jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com"
    )
    error_message = "cms server and cms migrator on gkoi-prod2-pg-cms"
  }
  assert {
    condition = alltrue([for env in [
      local.engine_api.environment, local.engine_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["engine-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5433"])
    error_message = "engine api, worker and migrator on gkoi-prod2-pg-engine (host and port)"
  }
  assert {
    condition = alltrue([for env in [
      local.fm_api.environment, local.fm_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["fm-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5434"])
    error_message = "fm api, worker and migrator on gkoi-prod2-pg-fm (host and port)"
  }
  assert {
    condition = (
      jsonencode(local.app_sgs["cms"]) == jsonencode(["sg-tasks", "sg-prod-cms"]) &&
      jsonencode(local.app_sgs["engine"]) == jsonencode(["sg-tasks", "sg-prod-engine"]) &&
      jsonencode(local.app_sgs["fm"]) == jsonencode(["sg-tasks", "sg-prod-fm"])
    )
    error_message = "every app's task SG list is exactly [shared, its own product SG]"
  }
  assert {
    condition = jsonencode(output.app_db) == jsonencode({
      cms    = { host = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
      engine = { host = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5433 }
      fm     = { host = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5434 }
    })
    error_message = "output app_db: each app's own instance (ops reads it)"
  }
  assert {
    condition     = jsonencode(output.run_task_network.securityGroups) == jsonencode(["sg-tasks"]) && jsonencode(output.run_task_network.subnets) == jsonencode(["subnet-p1", "subnet-p2"])
    error_message = "run_task_network is unchanged (the rehearsal reads it)"
  }
}

# (2) No app's task carries another product's SG.
run "no_cross_product_sg" {
  command = apply
  assert {
    condition = alltrue(flatten([for p, sgs in local.app_sgs : [
      for q, sg in { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" } : p == q ? contains(sgs, sg) : !contains(sgs, sg)
    ]]))
    error_message = "each app holds its own product SG and never another's"
  }
}

# (3) run_task_network_by_app: each app's one-off network = [shared, its own product SG].
run "run_task_network_by_app" {
  command = apply
  assert {
    condition     = jsonencode(keys(output.run_task_network_by_app)) == jsonencode(["cms", "engine", "fm"])
    error_message = "one entry per app"
  }
  assert {
    condition = alltrue([for p, sg in { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" } :
      jsonencode(output.run_task_network_by_app[p].securityGroups) == jsonencode(["sg-tasks", sg]) &&
      jsonencode(output.run_task_network_by_app[p].subnets) == jsonencode(["subnet-p1", "subnet-p2"]) &&
    output.run_task_network_by_app[p].assignPublicIp == "DISABLED"])
    error_message = "securityGroups = [shared, own], the services' subnets, no public IP"
  }
}

# (4) A missing own store is refused (there is no shared instance to fall back to).
run "refused_without_an_own_store" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          cms = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = null }
          fm  = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# (5) A missing product task SG is refused (the task could not reach its own instance).
run "refused_without_a_product_sg" {
  command = plan
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_cidr                       = "10.10.0.0/16"
        home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
        home_private_cidrs              = ["10.10.128.0/20", "10.10.144.0/20"]
        home_nat_public_ips             = ["32.189.104.202"]
        ecs_tasks_security_group_id     = "sg-tasks"
        product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine" }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# (6) var.fm_env is merged LAST: a POSTGRES_HOST there would point an app away from its own instance. Refused.
run "refused_with_env_override" {
  command = plan
  variables {
    fm_env = { POSTGRES_HOST = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" }
  }
  expect_failures = [terraform_data.preflight]
}
