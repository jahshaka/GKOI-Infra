# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B3: each app's own task SG beside the shared one, the db_home switch
# (shared | own) and the per-app run-task network (mock provider: no AWS call, no state). Its own file with its own
# mocks: plan.tftest.hcl's first run fails and skips the rest. From envs/prod2/compute:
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

# network as after B1: the shared tasks SG plus one SG per product.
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
# data as TODAY (before B2 is applied with a store): no product_db output at all.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
      db_port                          = 5432
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
      rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
      vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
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

# CHANGED 2026-12-18: envs/prod2/db-home.json says "own" for every product since the C1 / C2 switches (these mocks have no
# stores, so every run stopped at the db_home preflight — red on main). The runs below were written for the shared
# default: the homes are pinned shared here; each run that moves a product sets its own; the FILE is tested by
# db_home_file_is_the_switch (the last run).
variables {
  db_home = { cms = "shared", engine = "shared", fm = "shared" }
  # The site roles' switches, pinned (never envs/prod2/site-roles.json's current step): today's shape before the split.
  cms_split           = false
  cms_frontend_role   = "all"
  cms_size            = { cpu = 1024, memory = 2048 }
  cms_worker_capacity = { min = 1, max = 1 }
}

# (1) Defaults: every app on the shared instance, the final env exactly today's, every task SG list = [shared, own].
run "defaults_shared_env_and_two_sgs" {
  # Revision 5 audit M3/M4: with no var.db_home, the homes come from envs/prod2/db-home.json (the ONE switch the copy
  # task's DB_HOME, stats and ops also read). CHANGED 2026-12-18: that file says "own" for every product since the C1 /
  # C2 switches, so the "all shared" defaults are tested with the homes pinned to shared; the file is read by
  # db_home_file_is_the_switch below (the file-level variables pin the homes for every other run).
  assert {
    condition     = jsonencode(local.db_home) == jsonencode({ cms = "shared", engine = "shared", fm = "shared" })
    error_message = "the homes, pinned shared: ${jsonencode(local.db_home)}"
  }
  command = apply
  assert {
    condition = (
      one([for e in local.cms_server.environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" &&
      one([for e in local.cms_server.environment : e.value if e.name == "DB_PORT"]) == "5432" &&
      one([for e in jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    )
    error_message = "defaults: cms server and cms migrator on the shared instance"
  }
  assert {
    condition = alltrue([for env in [
      local.engine_api.environment, local.engine_worker.environment, local.fm_api.environment, local.fm_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["engine-migrate"].container_definitions)[0].environment,
      jsondecode(aws_ecs_task_definition.migrate["fm-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5432"])
    error_message = "defaults: engine + fm api, worker and migrator on the shared instance"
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
    condition = alltrue([for p in ["cms", "engine", "fm"] :
    output.app_db[p].host == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" && output.app_db[p].port == 5432])
    error_message = "output app_db: all three on the shared instance"
  }
  assert {
    condition     = jsonencode(output.run_task_network.securityGroups) == jsonencode(["sg-tasks"]) && jsonencode(output.run_task_network.subnets) == jsonencode(["subnet-p1", "subnet-p2"])
    error_message = "run_task_network is unchanged (B8 removes it)"
  }
}

# A created store does not move anything by itself: only db_home does.
run "store_present_but_shared_changes_nothing" {
  command = apply
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  assert {
    condition     = one([for e in local.fm_api.environment : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    error_message = "a store with db_home.fm = shared leaves fm on the shared instance"
  }
}

# (2) db_home.fm = "own": ONLY the fm api, worker and migrator change POSTGRES_HOST; cms and engine stay shared.
run "fm_own_moves_only_fm" {
  command = apply
  variables {
    db_home = { cms = "shared", engine = "shared", fm = "own" }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5433, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  assert {
    condition = alltrue([for env in [
      local.fm_api.environment, local.fm_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["fm-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5433"])
    error_message = "fm api, worker and migrator use the fm instance (host and port)"
  }
  assert {
    condition = alltrue([for env in [
      local.engine_api.environment, local.engine_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["engine-migrate"].container_definitions)[0].environment,
    ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"])
    error_message = "the engine stays on the shared instance"
  }
  assert {
    condition = (
      one([for e in local.cms_server.environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" &&
      one([for e in jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    )
    error_message = "the cms stays on the shared instance"
  }
  assert {
    condition     = output.app_db.fm.host == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" && output.app_db.fm.port == 5433 && output.app_db.cms.host == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    error_message = "output app_db follows db_home"
  }
}

# (2b) SPEC-PROD-NO-CROSSOVER-V1 R5.2 C2: the engine switches ALONE, after cms / fm / stats moved in C1. ONLY the
# engine api, worker and migrator change POSTGRES_HOST; cms and fm stay where they are (here: fm already own).
run "engine_own_moves_only_engine" {
  command = apply
  variables {
    db_home = { cms = "shared", engine = "own", fm = "own" }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-eng-EnGnEw" }
        }
      }
    }
  }
  assert {
    condition = alltrue([for env in [
      local.engine_api.environment, local.engine_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["engine-migrate"].container_definitions)[0].environment,
    ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com"])
    error_message = "engine api, worker and migrator use the engine instance"
  }
  assert {
    condition = alltrue([for env in [
      local.fm_api.environment, local.fm_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["fm-migrate"].container_definitions)[0].environment,
    ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com"])
    error_message = "fm stays on its own instance (it moved in C1); the engine switch does not touch it"
  }
  assert {
    condition = (
      one([for e in local.cms_server.environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" &&
      one([for e in jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    )
    error_message = "the cms stays where db_home.cms says (shared here)"
  }
  assert {
    condition     = output.app_db.engine.host == "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com" && output.app_db.fm.host == "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com" && output.app_db.cms.host == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    error_message = "output app_db follows db_home per product"
  }
}

# (2c) The engine alone from all-shared (C2 run first, or C1 rolled back): only the engine moves.
run "engine_own_alone_from_shared" {
  command = apply
  variables {
    db_home = { cms = "shared", engine = "own", fm = "shared" }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-eng-EnGnEw" }
        }
      }
    }
  }
  assert {
    condition     = output.app_db.engine.host == "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com" && output.app_db.fm.host == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" && output.app_db.cms.host == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
    error_message = "only the engine moves"
  }
  assert {
    condition     = one([for e in local.fm_api.environment : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" && one([for e in local.engine_worker.environment : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com"
    error_message = "fm stays shared; the engine worker moves with the api"
  }
}

# (3) No app's task carries another product's SG.
run "no_cross_product_sg" {
  command = apply
  assert {
    condition = alltrue(flatten([for p, sgs in local.app_sgs : [
      for q, sg in { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" } : p == q ? contains(sgs, sg) : !contains(sgs, sg)
    ]]))
    error_message = "each app holds its own product SG and never another's"
  }
}

# (4) run_task_network_by_app: each app's one-off network = [shared, its own product SG].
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

# Before network carries B1's output: every app keeps [shared] (today's), and "own" is refused.
run "before_network_b1_shared_only" {
  command = apply
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_cidr                   = "10.10.0.0/16"
        home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
        home_private_cidrs          = ["10.10.128.0/20", "10.10.144.0/20"]
        home_nat_public_ips         = ["32.189.104.202"]
        ecs_tasks_security_group_id = "sg-tasks"
      }
    }
  }
  assert {
    condition     = alltrue([for p, sgs in local.app_sgs : jsonencode(sgs) == jsonencode(["sg-tasks"])])
    error_message = "without network's product SGs every app keeps [shared]"
  }
}

run "own_refused_without_network_b1" {
  command = plan
  variables {
    db_home = { cms = "shared", engine = "shared", fm = "own" }
  }
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_cidr                   = "10.10.0.0/16"
        home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
        home_private_cidrs          = ["10.10.128.0/20", "10.10.144.0/20"]
        home_nat_public_ips         = ["32.189.104.202"]
        ecs_tasks_security_group_id = "sg-tasks"
      }
    }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# The precondition: db_home = "own" requires that product's product_db entry (here: none, data is today's).
run "own_refused_without_store" {
  command = plan
  variables {
    db_home = { cms = "shared", engine = "own", fm = "shared" }
  }
  expect_failures = [terraform_data.preflight]
}

# var.fm_env is merged LAST: a POSTGRES_HOST there would point an "own" app back. The plan refuses it.
run "own_refused_with_env_override" {
  command = plan
  variables {
    db_home = { cms = "shared", engine = "shared", fm = "own" }
    fm_env  = { POSTGRES_HOST = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "db_home_bad_value_refused" {
  command = plan
  variables {
    db_home = { cms = "shared", engine = "shared", fm = "mine" }
  }
  expect_failures = [var.db_home]
}

# The switch FILE (envs/prod2/db-home.json) is what decides when var.db_home is unset: every product "own" since the C1 /
# C2 switches — each app then talks to its own instance (the stores given here as the data stack has them).
run "db_home_file_is_the_switch" {
  command = plan
  variables {
    db_home = null
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint                      = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port                          = 5432
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" }
        product_db = {
          cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = null }
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = null }
          fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
      }
    }
  }
  assert {
    condition     = jsonencode(local.db_home) == jsonencode({ for p in ["cms", "engine", "fm"] : p => jsondecode(file("../db-home.json"))[p] })
    error_message = "with no var.db_home the homes are envs/prod2/db-home.json's: ${jsonencode(local.db_home)}"
  }
  assert {
    condition     = local.app_db["cms"].host == (local.db_home["cms"] == "own" ? "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com" : "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com")
    error_message = "the cms follows the file"
  }
}
