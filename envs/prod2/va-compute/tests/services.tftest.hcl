# va-compute AT HOME (control-home.json: use1, nothing held): what the services are made of. The runs are
# envs/prod2/compute's (plan, no-crossover, release-118, scaler, site-roles), carried to the one shape this stack accepts:
# three site services, the front end as `frontend`. The switch itself: control-home.tftest.hcl. Every container's addresses
# and secrets: task-containers.tftest.hcl. Mock provider: no AWS call, no state. From envs/prod2/va-compute:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/va-compute hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/x-AbCdEf" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:127214190346:task-definition/x:1", revision = 1 }
  }
  mock_resource "aws_ecs_service" {
    defaults = { id = "arn:aws:ecs:us-east-1:127214190346:service/gkoi-prod2/x" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_cidr                       = "10.60.0.0/16"
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      home_private_cidrs              = ["10.60.128.0/20", "10.60.144.0/20"]
      home_nat_public_ips             = ["198.51.100.7"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
      cluster_name                    = "gkoi-prod2"
      cluster_arn                     = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      target_groups = {
        cms        = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
        cms-api    = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
        engine-api = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
        fm-api     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
        fm-web     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
      }
      engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/int/1" }
      private_services = { files_url = "http://internal.example:3200", engine_url = "http://internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmint/1" }
      site_roles       = { door = false, api_paths = true, api_tg_routed = true }
    }
  }
}
# Distinct ports per product, so that a host taken from the wrong product is caught.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
        engine = { endpoint = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5433 }
        fm     = { endpoint = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5434 }
        stats  = { endpoint = "gkoi-prod2-pg-stats.x.us-east-1.rds.amazonaws.com", port = 5432 }
      }
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-1"
    }
  }
}
override_data {
  target = data.terraform_remote_state.data_usw2
  values = {
    outputs = {
      rehearsal_vods_bucket = { name = "gkoi-prod2-rehearsal-vods-127214190346" }
      vod_archive_bucket    = { name = "gkoi-prod2-vod-archive-127214190346" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = { for n in ["cms-server", "cms-nginx", "engine-api", "engine-worker", "engine-edge", "fm-api", "fm-worker", "fm-web"] : n => "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/${n}" }
    }
  }
}

variables {
  # The switches, pinned: never the committed files' current step.
  control_home        = "use1"
  idle_boot           = []
  hold                = []
  parked_services     = []
  cms_split           = true
  cms_frontend_role   = "frontend"
  cms_size            = { cpu = 2048, memory = 4096 }
  cms_worker_capacity = { min = 1, max = 1 }
}

# ---------- each app on its own store and network ----------

run "each_app_on_its_own_instance" {
  command = apply
  assert {
    condition = alltrue([for f in ["cms", "cms-api", "cms-worker", "cms-migrate"] : alltrue([for c in output.task_containers[f] :
      c.name != "server" && c.name != "migrate" ? true : (
        one([for e in c.environment : e.value if e.name == "DB_HOST"]) == "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com" &&
        one([for e in c.environment : e.value if e.name == "DB_PORT"]) == "5432"
    )])])
    error_message = "every site task and the site's migrator on gkoi-prod2-pg-cms"
  }
  assert {
    condition = alltrue([for env in [
      local.engine_api.environment, local.engine_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["engine-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5433"])
    error_message = "engine api, worker and migrator on gkoi-prod2-pg-engine (host and port)"
  }
  assert {
    condition = alltrue([for env in [
      local.fm_api.environment, local.fm_worker.environment,
      jsondecode(aws_ecs_task_definition.migrate["fm-migrate"].container_definitions)[0].environment,
      ] : one([for e in env : e.value if e.name == "POSTGRES_HOST"]) == "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com" &&
    one([for e in env : e.value if e.name == "POSTGRES_PORT"]) == "5434"])
    error_message = "fm api, worker and migrator on gkoi-prod2-pg-fm (host and port)"
  }
  assert {
    condition = jsonencode(local.app_sgs) == jsonencode({
      cms = ["sg-tasks", "sg-prod-cms"], engine = ["sg-tasks", "sg-prod-engine"], fm = ["sg-tasks", "sg-prod-fm"]
    })
    error_message = "every app's task SG list is exactly [shared, its own product SG]"
  }
  assert {
    condition = jsonencode(output.app_db) == jsonencode({
      cms    = { host = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
      engine = { host = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5433 }
      fm     = { host = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5434 }
    })
    error_message = "output app_db: each app's own instance (va-ops reads it)"
  }
  assert {
    condition = alltrue([for p in ["cms", "engine", "fm"] : jsonencode(output.run_task_network_by_app[p]) == jsonencode({
      assignPublicIp = "DISABLED", securityGroups = ["sg-tasks", "sg-prod-${p}"], subnets = ["subnet-p1", "subnet-p2"]
    })]) && length(output.run_task_network_by_app) == 3
    error_message = "output run_task_network_by_app: [shared, own] SGs, the services' subnets, no public IP (va-ops reads it)"
  }
  assert {
    condition     = contains(keys(output.secrets_to_fill), "gkoi/prod2/cms/COMMERCE_PAYOUT_KEY") && length(output.secrets_to_fill) == length(local.secret_keys) && alltrue([for n, arn in output.secrets_to_fill : startswith(n, "gkoi/prod2/") && startswith(arn, "arn:")])
    error_message = "output secrets_to_fill: name → ARN of every secret looked up (va-ops reads it)"
  }
}

run "refused_without_an_own_store" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db                       = { cms = { endpoint = "c", port = 5432 }, fm = { endpoint = "f", port = 5432 } }
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-1"
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "refused_without_a_product_sg" {
  command = plan
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_cidr                       = "10.60.0.0/16"
        home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
        home_private_cidrs              = ["10.60.128.0/20", "10.60.144.0/20"]
        home_nat_public_ips             = ["198.51.100.7"]
        ecs_tasks_security_group_id     = "sg-tasks"
        product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine" }
        cluster_name                    = "gkoi-prod2"
        cluster_arn                     = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "refused_with_a_db_host_in_the_env" {
  command = plan
  variables {
    fm_env = { POSTGRES_HOST = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com" }
  }
  expect_failures = [terraform_data.preflight]
}

# ---------- parked_services and the rehearsal ----------

run "live_bucket_and_cdn" {
  command = apply
  assert {
    condition     = local.engine_env.S3_BUCKET == "gkoi-beta-vods" && local.engine_env.CDN_DISTRIBUTION_ID == "E2LXDFW5VZ1UHD" && local.engine_env.CDN_DOWNLOAD_BASE == "https://vod.gkoi.com"
    error_message = "rehearsal off = the live bucket and CDN"
  }
  assert {
    condition     = jsonencode(local.vod_buckets) == jsonencode(["gkoi-beta-vods"]) && jsonencode(local.vod_distribution_ids) == jsonencode(["E2LXDFW5VZ1UHD"])
    error_message = "rehearsal off = the IAM grants name them"
  }
}

# The rehearsal's settings are still compute's. The site can be parked through `hold` alone (parked_services may not name
# cms-worker beside a `frontend` front end). Here only engine-api runs.
run "rehearsal_engine_api_only" {
  command = apply
  variables {
    rehearsal = true
    hold      = ["cms", "cms-api", "cms-worker", "engine-worker", "fm-api", "fm-worker", "fm-web"]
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
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["engine-api"]) && output.rehearsal.engine_bucket == "gkoi-prod2-rehearsal-vods-127214190346"
    error_message = "the engine api alone runs"
  }
  assert {
    condition     = !contains(keys(local.engine_env), "VOD_ARCHIVE_BUCKET") && local.engine_archive_arn == null && !contains([for s in data.aws_iam_policy_document.engine.statement : s.sid], "VodArchiveObjects")
    error_message = "rehearsal: no archive bucket in the env, no grant on it"
  }
}

run "rehearsal_refused_with_the_file_manager_running" {
  command = plan
  variables {
    rehearsal = true
    hold      = ["cms", "cms-api", "cms-worker", "engine-worker"]
  }
  expect_failures = [terraform_data.preflight]
}

run "rehearsal_refused_with_an_engine_env_bucket" {
  command = plan
  variables {
    rehearsal  = true
    hold       = ["cms", "cms-api", "cms-worker", "engine-worker", "fm-api", "fm-worker", "fm-web"]
    engine_env = { CDN_DOWNLOAD_BASE = "https://vod.gkoi.com" }
  }
  expect_failures = [terraform_data.preflight]
}

run "rehearsal_refused_without_the_bucket" {
  command = plan
  variables {
    rehearsal = true
    hold      = ["cms", "cms-api", "cms-worker", "engine-worker", "fm-api", "fm-worker", "fm-web"]
  }
  override_data {
    target = data.terraform_remote_state.data_usw2
    values = { outputs = {} }
  }
  expect_failures = [terraform_data.preflight]
}

run "archive_needs_the_old_data_stack" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data_usw2
    values = { outputs = {} }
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

# ---------- secrets, environment, grants ----------

run "secrets" {
  command = apply
  assert {
    condition = (
      alltrue([for n in ["APP_SYNC_SECRET", "FILES_CLIENT_KEYS_SECRET"] : contains([for s in local.cms_server.secrets : s.name], n)]) &&
      alltrue([for c in [local.engine_api, local.engine_worker, local.engine_migrate] : contains([for s in c.secrets : s.name], "CONTROL_TOKEN_KEY")])
    )
    error_message = "the site carries both 1.1.8 secrets; CONTROL_TOKEN_KEY reaches the engine api, the worker AND the migrator"
  }
  assert {
    condition = (
      length(local.exec_apps.engine.secrets) == length(distinct(values(var.engine_secret_env))) + 1 &&
      length(local.exec_apps.cms.secrets) == length(distinct(concat(values(var.cms_server_secret_env), values(var.cms_nginx_secret_env)))) &&
      length(local.unknown_secret_refs) == 0
    )
    error_message = "the execution roles read exactly the referenced secrets (+ live-origin for the engine)"
  }
}

run "archive_env_and_grants" {
  command = apply
  assert {
    condition     = alltrue([for c in [local.engine_api, local.engine_worker] : contains([for e in c.environment : "${e.name}=${e.value}"], "VOD_ARCHIVE_BUCKET=gkoi-prod2-vod-archive-127214190346")])
    error_message = "the api and the worker carry the same VOD_ARCHIVE_BUCKET"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.engine.statement : s.resources if s.sid == "VodArchiveBucket"]) == toset(["arn:aws:s3:::gkoi-prod2-vod-archive-127214190346"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.resources if s.sid == "VodArchiveObjects"]) == toset(["arn:aws:s3:::gkoi-prod2-vod-archive-127214190346/*"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveBucket"]) == toset(["s3:ListBucket", "s3:GetBucketLocation"])
    )
    error_message = "the engine task roles: list on the archive bucket, objects under it"
  }
}

run "public_cdn_purge_env_and_grant" {
  command = apply
  assert {
    condition     = alltrue([for c in [local.fm_api, local.fm_worker] : contains([for e in c.environment : "${e.name}=${e.value}"], "PUBLIC_CDN_DISTRIBUTION_ID=E16YQ7HYLBQUPQ")])
    error_message = "the file server's api and worker carry the same PUBLIC_CDN_DISTRIBUTION_ID"
  }
  assert {
    condition = jsonencode([for s in data.aws_iam_policy_document.fm_worker_public_cdn[0].statement : { actions = s.actions, resources = s.resources }]) == jsonencode([{
      actions   = ["cloudfront:CreateInvalidation"]
      resources = ["arn:aws:cloudfront::127214190346:distribution/E16YQ7HYLBQUPQ"]
    }])
    error_message = "the purge right: CreateInvalidation on cdn.gkoi.com's distribution, nothing else"
  }
  assert {
    condition = (
      length(aws_iam_role_policy.fm_worker_public_cdn) == 1 &&
      aws_iam_role_policy.fm_worker_public_cdn[0].role == aws_iam_role.task["fm-worker"].id &&
      aws_iam_role.task["fm-worker"].id != aws_iam_role.task["fm-api"].id &&
      !strcontains(jsonencode(data.aws_iam_policy_document.fm.statement), "cloudfront:")
    )
    error_message = "the purge right is fm-worker's alone; the policy shared with fm-api has no CloudFront action"
  }
}

run "public_cdn_empty_means_no_grant" {
  command = plan
  variables {
    fm_public_cdn_distribution_id = ""
  }
  assert {
    condition     = length(aws_iam_role_policy.fm_worker_public_cdn) == 0 && local.fm_env.PUBLIC_CDN_DISTRIBUTION_ID == ""
    error_message = "no distribution = no purge right and an empty setting"
  }
}

run "worker_metrics_env" {
  command = apply
  assert {
    condition = alltrue([for kv in ["METRICS_CLOUDWATCH_NAMESPACE=${var.engine_metrics_namespace}", "METRICS_CLOUDWATCH_REGION=us-east-1", "VOD_BUILD_DIR=/scratch/vod-build"] :
      contains([for e in local.engine_worker.environment : "${e.name}=${e.value}"], kv)
    ]) && !contains([for e in local.engine_api.environment : e.name], "METRICS_CLOUDWATCH_NAMESPACE")
    error_message = "the worker alone publishes the gauge, in this region, in the namespace its role may use"
  }
  assert {
    condition     = alltrue(flatten([for f, cs in output.task_containers : [for c in cs : length(try(c.environment, [])) == length(distinct([for e in try(c.environment, []) : e.name]))]]))
    error_message = "no environment name twice in a container"
  }
}

run "bootstrap_email_set" {
  command = apply
  variables {
    fm_bootstrap_admin_email = "ops@example.invalid"
  }
  assert {
    condition     = contains([for e in local.fm_api.environment : e.name], "BOOTSTRAP_ADMIN_EMAIL")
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

run "bootstrap_email_bad_shape_refused" {
  command = plan
  variables {
    fm_bootstrap_admin_email = "o..ps@example.com"
  }
  expect_failures = [var.fm_bootstrap_admin_email]
}

run "scaler_grant_off_by_default" {
  command = plan
  assert {
    condition     = !var.engine_media_scaler && length(aws_iam_role_policy.engine_media_scaler) == 0
    error_message = "no scaler grant by default"
  }
}

run "scaler_grant_on" {
  command = plan
  variables {
    engine_media_scaler = true
  }
  assert {
    condition = length(aws_iam_role_policy.engine_media_scaler) == 1 && jsonencode({ for st in data.aws_iam_policy_document.engine_media_scaler[0].statement : st.sid => sort(st.actions) }) == jsonencode({
      MediaAsgRead  = ["autoscaling:DescribeAutoScalingGroups"]
      MediaAsgScale = ["autoscaling:SetDesiredCapacity", "autoscaling:TerminateInstanceInAutoScalingGroup"]
    })
    error_message = "describe, scale and terminate, nothing else"
  }
  assert {
    condition     = one([for st in data.aws_iam_policy_document.engine_media_scaler[0].statement : st.resources if st.sid == "MediaAsgScale"]) == toset(["arn:aws:autoscaling:*:127214190346:autoScalingGroup:*:autoScalingGroupName/gkoi-prod2-media-*"])
    error_message = "scale + terminate only on the media ASGs, every region"
  }
}

# ---------- the site's three services ----------

run "the_three_site_services" {
  command = apply
  assert {
    condition     = local.cms_frontend_containers_json == jsonencode(local.cms_web_containers.frontend) && [for c in local.cms_web_containers.frontend : c.name] == ["cache-init", "server", "nginx"] && !contains([for e in local.cms_web_containers.frontend[1].environment : e.name], "DB_POOL_SIZE")
    error_message = "cms runs the front end's containers, with the default pool"
  }
  assert {
    condition     = module.cms_api[0].service_name == "cms-api" && module.cms_worker[0].service_name == "cms-worker" && var.sizes["cms-api"].memory == 4096 && var.sizes["cms-worker"].memory == 4096 && output.cms_roles.roles.frontend.memory == 4096
    error_message = "three services at 4 GB"
  }
  assert {
    condition = (
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["DB_POOL_SIZE"] == "12" &&
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["NGINX_CACHE_DIR"] == "/data/nginx-cache" &&
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["PORT"] == "8090" &&
      !contains([for e in local.cms_web_containers.api[2].environment : e.name], "CMS_API_UPSTREAM")
    )
    error_message = "api: pool 12, its own page cache, port 8090, a sidecar that forwards to its own server"
  }
  assert {
    condition = (
      !contains([for e in local.cms_worker_server.environment : e.name], "NGINX_CACHE_DIR") &&
      length(local.cms_worker_server.portMappings) == 0 &&
      jsonencode(local.cms_worker_server.mountPoints) == jsonencode([{ sourceVolume = "content", containerPath = "/data/content", readOnly = false }]) &&
      local.cms_worker_server.dependsOn == null
    )
    error_message = "worker: no page cache, no port, /content rw"
  }
  assert {
    condition     = jsonencode(local.cms_server.secrets) == jsonencode(local.cms_web_containers.api[1].secrets) && jsonencode(local.cms_server.secrets) == jsonencode(local.cms_worker_server.secrets)
    error_message = "the same secrets on every role"
  }
}

run "split_refused_before_a_rule_routes_the_api_target_group" {
  command = plan
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://internal.example:3200", engine_url = "http://internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = false, api_paths = false, api_tg_routed = false }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "front_end_refused_at_2gb" {
  command = plan
  variables {
    cms_size = { cpu = 1024, memory = 2048 }
  }
  expect_failures = [terraform_data.preflight]
}

run "role_env_may_not_set_server_role" {
  command = plan
  variables {
    cms_role_env = { api = { SERVER_ROLE = "all" } }
  }
  expect_failures = [var.cms_role_env]
}

run "a_cms_key_in_sizes_is_refused" {
  command = plan
  variables {
    sizes = { cms = { cpu = 1024, memory = 2048 } }
  }
  expect_failures = [var.sizes]
}

run "the_site_switches_come_from_the_committed_file" {
  command = plan
  variables {
    cms_split           = null
    cms_frontend_role   = null
    cms_size            = null
    cms_worker_capacity = null
  }
  assert {
    condition = (
      local.cms_split == jsondecode(file("../site-roles.json")).split &&
      local.cms_frontend_role == jsondecode(file("../site-roles.json")).frontend_role &&
      jsonencode(local.cms_size) == jsonencode(jsondecode(file("../site-roles.json")).cms_size) &&
      jsonencode(local.cms_worker_capacity) == jsonencode(jsondecode(file("../site-roles.json")).worker)
    )
    error_message = "with the variables unset, envs/prod2/site-roles.json decides, and its step is one this stack accepts"
  }
}

# ---------- the release pins ----------

# A page-only release moved the front end (…20, sidecar …21) while the api and the worker stay on …10; the migrator runs
# the worker's pin. Every one of them, and no other site image, is looked up in this region's ECR.
run "per_service_pins" {
  command = apply
  variables {
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
  }
  assert {
    condition = (
      endswith(jsondecode(local.cms_frontend_containers_json)[1].image, "/cms-server@sha256:0000000000000000000000000000000000000000000000000000000000000020") &&
      endswith(jsondecode(local.cms_frontend_containers_json)[2].image, "/cms-nginx@sha256:0000000000000000000000000000000000000000000000000000000000000021") &&
      endswith(local.cms_web_containers.api[1].image, "/cms-server@sha256:0000000000000000000000000000000000000000000000000000000000000010") &&
      endswith(local.cms_web_containers.api[2].image, "/cms-nginx@sha256:0000000000000000000000000000000000000000000000000000000000000011") &&
      endswith(local.cms_worker_server.image, "/cms-server@sha256:0000000000000000000000000000000000000000000000000000000000000010") &&
      jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].image == local.cms_worker_server.image
    )
    error_message = "each role runs its own pin; the migrator the worker's"
  }
  assert {
    condition = [for r in keys(data.aws_ecr_image.replica) : r if startswith(r, "cms-")] == [
      "cms-nginx@sha256:0000000000000000000000000000000000000000000000000000000000000011",
      "cms-nginx@sha256:0000000000000000000000000000000000000000000000000000000000000021",
      "cms-server@sha256:0000000000000000000000000000000000000000000000000000000000000010",
      "cms-server@sha256:0000000000000000000000000000000000000000000000000000000000000020",
    ]
    error_message = "every role's digest is looked up"
  }
}

run "an_override_image_wins_for_every_role" {
  command = apply
  variables {
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
    images            = { cms-server = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
  assert {
    condition     = alltrue([for r in ["frontend", "api", "worker"] : endswith(local.cms_role_image[r]["cms-server"], "@sha256:1111111111111111111111111111111111111111111111111111111111111111")])
    error_message = "var.images overrides every role"
  }
}

run "pin_rule_full_release_ok" {
  command = plan
  variables {
    site_release_path = "tests/fixtures/aisolver-www.full.json"
  }
  assert {
    condition     = length(local.role_pin_problems) == 0
    error_message = "the pin rule: ${join("; ", local.role_pin_problems)}"
  }
}

run "pin_rule_full_release_with_a_stale_worker_refused" {
  command = plan
  variables {
    site_release_path = "tests/fixtures/aisolver-www.full-stale-worker.json"
  }
  expect_failures = [terraform_data.preflight]
}

run "pin_rule_page_only_with_api_and_worker_apart_refused" {
  command = plan
  variables {
    site_release_path = "tests/fixtures/aisolver-www.page-only-split-pins.json"
  }
  expect_failures = [terraform_data.preflight]
}

run "pin_rule_only_api_refused" {
  command = plan
  variables {
    site_release_path = "tests/fixtures/aisolver-www.only-api.json"
  }
  expect_failures = [terraform_data.preflight]
}
