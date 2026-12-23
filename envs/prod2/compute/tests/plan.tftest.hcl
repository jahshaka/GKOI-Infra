# Offline checks of compute's parking + rehearsal switch (mock provider: no AWS call, no state). From envs/prod2/compute:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/compute hashicorp/terraform:1.9 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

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

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_cidr                       = "10.10.0.0/16"
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      home_private_cidrs              = ["10.10.128.0/20", "10.10.144.0/20"] # 2026-12-18: the private-calls defaults need it
      home_nat_public_ips             = ["32.189.104.202"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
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
      # 2026-12-18: private_files_calls / engine_trust_private_callers default on since SPEC-INFRA-PRIVATE-SERVICE-CALLS-V1.
      private_services = {
        files_url           = "http://internal-gkoi-prod2-engine-internal.example:3200"
        engine_url          = "http://internal-gkoi-prod2-engine-internal.example:3100"
        fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1"
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = null }
        engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = null }
        fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
      }
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
      rehearsal_vods_bucket            = { name = "gkoi-prod2-rehearsal-vods-127214190346", arn = "arn:aws:s3:::gkoi-prod2-rehearsal-vods-127214190346", region = "us-west-2", days = 3 }
      vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346", arn = "arn:aws:s3:::gkoi-prod2-vod-archive-127214190346", region = "us-west-2" } # 1.1.8 P7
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

run "default_all_parked_live_bucket" {
  command = plan
  assert {
    # CHANGED 2026-12-18: parked_services defaults to [] since the switch-over (the services run); was "every service
    # parked" (the pre-2026-11-11 default), red on main.
    condition     = !anytrue([for n, p in local.is_parked : p])
    error_message = "default: no service parked"
  }
}

run "default_values" {
  command = apply
  assert {
    condition     = local.engine_env.S3_BUCKET == "gkoi-beta-vods" && local.engine_env.CDN_DISTRIBUTION_ID == "E2LXDFW5VZ1UHD" && local.engine_env.CDN_DOWNLOAD_BASE == "https://vod.gkoi.com"
    error_message = "rehearsal off = today's engine env"
  }
  assert {
    condition     = jsonencode(local.vod_buckets) == jsonencode(["gkoi-beta-vods"]) && jsonencode(local.vod_distribution_ids) == jsonencode(["E2LXDFW5VZ1UHD"])
    error_message = "rehearsal off = today's IAM"
  }
  assert {
    # CHANGED 2026-12-18 (as above): by default the live services run — and cms-api / cms-worker only once cms_split is on.
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "engine-api", "engine-worker", "fm-api", "fm-worker"]) && !output.rehearsal.enabled
    error_message = "by default the five live services run (no cms-api / cms-worker before cms_split)"
  }
}

run "rehearsal_engine_only" {
  command = apply
  variables {
    rehearsal       = true
    parked_services = ["cms", "fm-api", "fm-worker", "fm-web"]
  }
  assert {
    condition     = local.engine_env.S3_BUCKET == "gkoi-prod2-rehearsal-vods-127214190346" && local.engine_env.CDN_DISTRIBUTION_ID == "" && local.engine_env.CDN_DOWNLOAD_BASE == ""
    error_message = "rehearsal engine env"
  }
  assert {
    condition     = jsonencode(local.vod_buckets) == jsonencode(["gkoi-prod2-rehearsal-vods-127214190346"]) && length(local.vod_distribution_ids) == 0
    error_message = "rehearsal IAM: the scratch bucket only, no invalidation"
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["engine-api", "engine-worker"]) && output.rehearsal.engine_bucket == "gkoi-prod2-rehearsal-vods-127214190346"
    error_message = "running"
  }
  assert {
    condition     = !local.is_parked["engine-api"] && !local.is_parked["engine-worker"] && local.is_parked["cms"] && local.is_parked["fm-api"]
    error_message = "parking"
  }
}

run "rehearsal_refused_with_fm_running" {
  command = plan
  variables {
    rehearsal       = true
    parked_services = ["cms"]
  }
  expect_failures = [terraform_data.preflight]
}

run "rehearsal_refused_with_engine_env_bucket" {
  command = plan
  variables {
    rehearsal       = true
    parked_services = ["cms", "fm-api", "fm-worker", "fm-web"]
    engine_env      = { CDN_DOWNLOAD_BASE = "https://vod.gkoi.com" }
  }
  expect_failures = [terraform_data.preflight]
}

run "rehearsal_refused_without_bucket" {
  command = plan
  variables {
    rehearsal       = true
    parked_services = ["cms", "fm-api", "fm-worker", "fm-web"]
  }
  override_data {
    target = data.terraform_remote_state.data
    values = { outputs = { product_db = { cms = { endpoint = "c", port = 5432 }, engine = { endpoint = "e", port = 5432 }, fm = { endpoint = "f", port = 5432 } }, efs_id = "fs-1", efs_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1", efs_cms_content_access_point_id = "fsap-1", efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1" } }
  }
  expect_failures = [terraform_data.preflight]
}

run "bad_service_name" {
  command = plan
  variables {
    parked_services = ["engine"]
  }
  expect_failures = [var.parked_services]
}
