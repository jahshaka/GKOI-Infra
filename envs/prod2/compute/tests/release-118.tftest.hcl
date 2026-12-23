# Offline checks of the 1.1.8 release's compute changes (P7; README "1.1.8 release (P7)"): the three new secrets and
# their maps, the engine migrator's secrets, the private archive bucket's env + grants, the file server's env. Mock
# provider: no AWS call, no state. The remote-state mocks are TODAY's outputs (private listeners + home_private_cidrs
# present, as on prod since the private-calls work) — plan.tftest.hcl's predate them. From envs/prod2/compute:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/compute hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/release-118.tftest.hcl'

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
      home_private_cidrs              = ["10.10.128.0/20", "10.10.144.0/20"]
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

variables {
  control_home = "usw2" # pinned: never envs/prod2/control-home.json's current step
  # The site roles' switches, pinned (never envs/prod2/site-roles.json's current step): today's shape before the split.
  cms_split           = false
  cms_frontend_role   = "all"
  cms_size            = { cpu = 1024, memory = 2048 }
  cms_worker_capacity = { min = 1, max = 1 }
}

run "release_118_secrets" {
  command = apply
  assert {
    condition     = alltrue([for k in ["cms/APP_SYNC_SECRET", "cms/FILES_CLIENT_KEYS_SECRET", "engine/CONTROL_TOKEN_KEY"] : contains(local.secret_keys, k)])
    error_message = "the three new secret containers are created (gkoi/prod2/<app>/<NAME>, EMPTY)"
  }
  assert {
    condition     = var.cms_server_secret_env.APP_SYNC_SECRET == "cms/APP_SYNC_SECRET" && var.cms_server_secret_env.FILES_CLIENT_KEYS_SECRET == "cms/FILES_CLIENT_KEYS_SECRET"
    error_message = "the site server maps both new secrets"
  }
  assert {
    condition     = alltrue([for n in ["APP_SYNC_SECRET", "FILES_CLIENT_KEYS_SECRET"] : contains([for s in local.cms_server.secrets : s.name], n)])
    error_message = "the cms server container carries both"
  }
  assert {
    condition = (
      contains([for s in local.engine_api.secrets : s.name], "CONTROL_TOKEN_KEY") &&
      contains([for s in local.engine_worker.secrets : s.name], "CONTROL_TOKEN_KEY") &&
      contains([for s in local.engine_migrate.secrets : s.name], "CONTROL_TOKEN_KEY")
    )
    error_message = "CONTROL_TOKEN_KEY reaches the engine api, the worker AND the migrator"
  }
  assert {
    # iam.tf derives each execution role's secret list from the maps: one ARN per distinct referenced secret.
    condition = (
      length(local.exec_apps.engine.secrets) == length(distinct(values(var.engine_secret_env))) + 1 &&
      length(local.exec_apps.cms.secrets) == length(distinct(concat(values(var.cms_server_secret_env), values(var.cms_nginx_secret_env))))
    )
    error_message = "the execution roles read exactly the referenced secrets (+ live-origin for the engine)"
  }
  assert {
    condition     = length(local.unknown_secret_refs) == 0
    error_message = "every referenced secret is created"
  }
}

run "release_118_env" {
  command = apply
  assert {
    condition     = local.engine_env.VOD_ARCHIVE_BUCKET == "gkoi-prod2-vod-archive-127214190346" && !contains(keys(local.engine_env), "SITE_SERVICE_URL")
    error_message = "engine env: VOD_ARCHIVE_BUCKET set, SITE_SERVICE_URL gone"
  }
  assert {
    condition = (
      contains([for e in local.engine_api.environment : "${e.name}=${e.value}"], "VOD_ARCHIVE_BUCKET=gkoi-prod2-vod-archive-127214190346") &&
      contains([for e in local.engine_worker.environment : "${e.name}=${e.value}"], "VOD_ARCHIVE_BUCKET=gkoi-prod2-vod-archive-127214190346")
    )
    error_message = "the api and the worker carry the same VOD_ARCHIVE_BUCKET"
  }
  assert {
    condition     = local.engine_env.S3_BUCKET != local.engine_env.VOD_ARCHIVE_BUCKET
    error_message = "the archive is never the live bucket (the engine refuses to boot otherwise)"
  }
  assert {
    condition     = length(setintersection(toset(keys(local.fm_env)), toset(["PUBLIC_BASE_URL", "THUMBS_PUBLIC_BASE_URL", "ASSETS_ORPHAN_SWEEP_MODE", "ASSETS_AUTO_SYNC_MAX_BYTES", "BOOTSTRAP_ADMIN_EMAIL"]))) == 0
    error_message = "fm env: the four dead keys are gone; BOOTSTRAP_ADMIN_EMAIL is absent while the variable is null"
  }
  assert {
    condition = (
      contains([for s in data.aws_iam_policy_document.engine.statement : s.sid], "VodArchiveBucket") &&
      contains([for s in data.aws_iam_policy_document.engine.statement : s.sid], "VodArchiveObjects") &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.resources if s.sid == "VodArchiveBucket"]) == toset(["arn:aws:s3:::gkoi-prod2-vod-archive-127214190346"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.resources if s.sid == "VodArchiveObjects"]) == toset(["arn:aws:s3:::gkoi-prod2-vod-archive-127214190346/*"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveBucket"]) == toset(["s3:ListBucket", "s3:GetBucketLocation"])
    )
    error_message = "the engine task roles: List on the archive bucket, Get / Put / Delete on its objects"
  }
}

# Q11 (SPEC-PLATFORM-STREAM-QUICK-WINS-V1): the worker publishes its session gauge into the ONE namespace its role may use.
run "q11_worker_metrics_env" {
  command = apply
  assert {
    condition = (
      contains([for e in local.engine_worker.environment : "${e.name}=${e.value}"], "METRICS_CLOUDWATCH_NAMESPACE=${var.engine_metrics_namespace}") &&
      contains([for e in local.engine_worker.environment : "${e.name}=${e.value}"], "METRICS_CLOUDWATCH_REGION=us-west-2") &&
      contains([for e in local.engine_worker.environment : "${e.name}=${e.value}"], "VOD_BUILD_DIR=/scratch/vod-build")
    )
    error_message = "the worker carries METRICS_CLOUDWATCH_NAMESPACE (= the IAM-allowed namespace), METRICS_CLOUDWATCH_REGION and VOD_BUILD_DIR"
  }
  assert {
    condition     = length(local.engine_worker.environment) == length(distinct([for e in local.engine_worker.environment : e.name]))
    error_message = "no environment name twice in the worker"
  }
  assert {
    condition     = !contains([for e in local.engine_api.environment : e.name], "METRICS_CLOUDWATCH_NAMESPACE")
    error_message = "only the worker publishes the gauge"
  }
}

run "bootstrap_email_set" {
  command = apply
  variables {
    fm_bootstrap_admin_email = "ops@example.invalid"
  }
  assert {
    condition     = local.fm_env.BOOTSTRAP_ADMIN_EMAIL == "ops@example.invalid" && contains([for e in local.fm_api.environment : e.name], "BOOTSTRAP_ADMIN_EMAIL")
    error_message = "fm env carries the bootstrap address once set"
  }
}

run "bootstrap_email_empty_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = ""
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

# Audit of acf1ad4 #5: the validation is zod's .email() — what it refuses, the file server would refuse at boot.
run "bootstrap_email_one_letter_tld_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = "ops@example.c"
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

run "bootstrap_email_bang_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = "o!ps@example.com"
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

run "bootstrap_email_double_dot_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = "o..ps@example.com"
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

run "bootstrap_email_leading_dot_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = ".ops@example.com"
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

run "rehearsal_has_no_archive" {
  command = apply
  variables {
    rehearsal       = true
    parked_services = ["cms", "fm-api", "fm-worker", "fm-web"]
  }
  assert {
    condition     = !contains(keys(local.engine_env), "VOD_ARCHIVE_BUCKET") && local.engine_archive_arn == null
    error_message = "rehearsal: no archive bucket in the env, no grant on it"
  }
  assert {
    condition     = !contains([for s in data.aws_iam_policy_document.engine.statement : s.sid], "VodArchiveObjects")
    error_message = "rehearsal: the engine roles never reach the live archive"
  }
}

run "archive_needs_the_data_stack" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = { outputs = { product_db = { cms = { endpoint = "c", port = 5432 }, engine = { endpoint = "e", port = 5432 }, fm = { endpoint = "f", port = 5432 } }, efs_id = "fs-1", efs_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1", efs_cms_content_access_point_id = "fsap-1", efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1" } }
  }
  expect_failures = [terraform_data.preflight]
}
