# Offline checks of the site's three services (cms-roles.tf; GKOIBuilder SPEC-SITE-ROLES-V1 §6) — mock provider: no AWS
# call, no state. From envs/prod2/compute:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/compute hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/site-roles.tftest.hcl'
# The steps are docs/runbooks/SITE-ROLES-PROD-SWITCH.md's. THE ADD-ONLY PROOF of step A: with cms_split on and cms still
# "all", the cms service's container JSON is byte-for-byte the pre-roles expression and its size is unchanged.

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

# Today (edge-alb without cms-api): nothing of the roles; the cms task is exactly the pre-roles one.
run "defaults_change_nothing" {
  command = apply
  assert {
    condition     = local.cms_frontend_containers_json == jsonencode([local.cms_cache_init, local.cms_server, local.cms_nginx])
    error_message = "cms keeps today's three containers, byte for byte"
  }
  assert {
    condition     = length(module.cms_api) == 0 && length(module.cms_worker) == 0 && local.cms_size.cpu == 1024 && local.cms_size.memory == 2048
    error_message = "no api / worker service; cms stays 1 vCPU / 2 GB"
  }
  assert {
    condition     = !contains([for e in local.cms_server.environment : e.name], "SERVER_ROLE")
    error_message = "cms has no SERVER_ROLE (= all)"
  }
  assert {
    condition     = alltrue([for r in ["frontend", "api", "worker"] : local.cms_role_image[r]["cms-server"] == local.image["cms-server"] && local.cms_role_image[r]["cms-nginx"] == local.image["cms-nginx"]]) && jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].image == local.image["cms-server"]
    error_message = "the committed release file pins every role (and the migrator) to its top-level images"
  }
}

# STEP A (A4): cms-api + cms-worker beside cms; cms untouched.
run "step_a_adds_two_services_cms_untouched" {
  command = apply
  variables {
    cms_split = true
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = local.cms_frontend_containers_json == jsonencode([local.cms_cache_init, local.cms_server, local.cms_nginx]) && local.cms_size.memory == 2048
    error_message = "ADD-ONLY: cms's containers and size are exactly today's"
  }
  assert {
    condition     = length(module.cms_api) == 1 && length(module.cms_worker) == 1 && module.cms_api[0].service_name == "cms-api" && module.cms_worker[0].service_name == "cms-worker"
    error_message = "the two new services"
  }
  assert {
    condition     = var.sizes["cms-api"].cpu == 2048 && var.sizes["cms-api"].memory == 4096 && var.sizes["cms-worker"].cpu == 2048 && var.sizes["cms-worker"].memory == 4096
    error_message = "2 vCPU / 4 GB each (operator 2026-12-18)"
  }
  assert {
    condition = (
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["SERVER_ROLE"] == "api" &&
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["DB_POOL_SIZE"] == "12" &&
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["NGINX_CACHE_DIR"] == "/data/nginx-cache" &&
      { for e in local.cms_web_containers.api[1].environment : e.name => e.value }["PORT"] == "8090"
    )
    error_message = "api server: SERVER_ROLE=api, DB_POOL_SIZE 12 (4 go-live slots), its own page cache dir, port 8090"
  }
  assert {
    condition     = [for c in local.cms_web_containers.api : c.name] == ["cache-init", "server", "nginx"] && !contains([for e in local.cms_web_containers.api[2].environment : e.name], "CMS_API_UPSTREAM")
    error_message = "api task = cache-init + server + the sidecar, which has no CMS_API_UPSTREAM (it forwards every path to its own server)"
  }
  assert {
    condition     = local.cms_web_containers.api[1].memoryReservation == 512 && local.cms_web_containers.api[2].memoryReservation == 128 && !contains(keys(local.cms_web_containers.api[1]), "memory") && !contains(keys(local.cms_web_containers.api[2]), "memory")
    error_message = "soft reservations only (server 512, nginx 128): no hard limit, the server sees the task's 4 GiB"
  }
  assert {
    condition     = local.cms_web_containers.api[1].logConfiguration.options["awslogs-group"] == "/gkoi/prod2/ecs/cms-server" && local.cms_web_containers.api[1].logConfiguration.options["awslogs-stream-prefix"] == "cms-api-server" && local.cms_web_containers.api[2].logConfiguration.options["awslogs-stream-prefix"] == "cms-api-nginx"
    error_message = "api logs: the cms groups, their own stream prefixes"
  }
  assert {
    condition = (
      { for e in local.cms_worker_server.environment : e.name => e.value }["SERVER_ROLE"] == "worker" &&
      !contains([for e in local.cms_worker_server.environment : e.name], "NGINX_CACHE_DIR") &&
      length(local.cms_worker_server.portMappings) == 0 &&
      jsonencode(local.cms_worker_server.mountPoints) == jsonencode([{ sourceVolume = "content", containerPath = "/data/content", readOnly = false }]) &&
      local.cms_worker_server.healthCheck.command == local.cms_server.healthCheck.command &&
      local.cms_worker_server.logConfiguration.options["awslogs-stream-prefix"] == "cms-worker" &&
      local.cms_worker_server.dependsOn == null
    )
    error_message = "worker: SERVER_ROLE=worker, no page cache, no port, /content rw, the /health container check, its own stream prefix"
  }
  assert {
    condition     = jsonencode(local.cms_server.secrets) == jsonencode(local.cms_web_containers.api[1].secrets) && jsonencode(local.cms_server.secrets) == jsonencode(local.cms_worker_server.secrets)
    error_message = "the same secrets on every role"
  }
  assert {
    condition     = contains(keys(output.services), "cms-api") && contains(keys(output.services), "cms-worker") && output.cms_roles.roles.api.service == "cms-api" && output.cms_roles.roles.frontend.server_role == "all"
    error_message = "outputs list the new services; the front end is still all"
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker"])
    error_message = "the running list names the two new services"
  }
}

run "split_refused_before_a_rule_routes_the_api_target_group" {
  command = plan
  variables {
    cms_split = true
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = false, api_paths = false, api_tg_routed = false }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "split_refused_without_the_api_target_group" {
  command = plan
  variables {
    cms_split = true
  }
  expect_failures = [terraform_data.preflight]
}

# STEP D: cms becomes the front end (2 vCPU / 4 GB, SERVER_ROLE=frontend); the api paths are already on.
run "step_d_front_end" {
  command = apply
  variables {
    cms_split         = true
    cms_frontend_role = "frontend"
    cms_size          = { cpu = 2048, memory = 4096 }
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = true, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = local.cms_frontend_containers_json == jsonencode(local.cms_web_containers.frontend) && local.cms_frontend_containers_json != jsonencode([local.cms_cache_init, local.cms_server, local.cms_nginx])
    error_message = "cms runs the front end's containers"
  }
  assert {
    condition     = { for e in local.cms_web_containers.frontend[1].environment : e.name => e.value }["SERVER_ROLE"] == "frontend" && !contains([for e in local.cms_web_containers.frontend[1].environment : e.name], "DB_POOL_SIZE")
    error_message = "front end: SERVER_ROLE=frontend, the default pool"
  }
  assert {
    condition     = local.cms_web_containers.frontend[1].logConfiguration.options["awslogs-stream-prefix"] == "cms-server" && local.cms_web_containers.frontend[2].logConfiguration.options["awslogs-stream-prefix"] == "cms-nginx" && local.cms_web_containers.frontend[0].logConfiguration.options["awslogs-stream-prefix"] == "cache-init"
    error_message = "the front end keeps today's stream prefixes"
  }
  assert {
    condition     = output.cms_roles.roles.frontend.server_role == "frontend" && output.cms_roles.roles.frontend.memory == 4096
    error_message = "output: the front end at 4 GB"
  }
}

run "front_end_refused_at_2gb" {
  command = plan
  variables {
    cms_split         = true
    cms_frontend_role = "frontend"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = true, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "front_end_refused_before_the_api_paths_move" {
  command = plan
  variables {
    cms_split         = true
    cms_frontend_role = "frontend"
    cms_size          = { cpu = 2048, memory = 4096 }
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "front_end_refused_without_the_split" {
  command = plan
  variables {
    cms_frontend_role = "frontend"
    cms_size          = { cpu = 2048, memory = 4096 }
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = true, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# Per-SERVICE pins: a page-only release moved the front end (…20) while the api and the worker stay on …10; the
# migrator runs the worker's pin.
run "per_service_pins" {
  command = apply
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition = (
      endswith(local.cms_role_image.frontend["cms-server"], "@sha256:0000000000000000000000000000000000000000000000000000000000000020") &&
      endswith(local.cms_role_image.frontend["cms-nginx"], "@sha256:0000000000000000000000000000000000000000000000000000000000000021") &&
      endswith(local.cms_role_image.api["cms-server"], "@sha256:0000000000000000000000000000000000000000000000000000000000000010") &&
      endswith(local.cms_role_image.worker["cms-server"], "@sha256:0000000000000000000000000000000000000000000000000000000000000010")
    )
    error_message = "each role runs its own pin"
  }
  assert {
    condition     = jsondecode(local.cms_frontend_containers_json)[1].image == local.cms_role_image.frontend["cms-server"] && local.cms_web_containers.api[1].image == local.cms_role_image.api["cms-server"] && local.cms_web_containers.api[2].image == local.cms_role_image.api["cms-nginx"] && local.cms_worker_server.image == local.cms_role_image.worker["cms-server"]
    error_message = "the task definitions carry the role pins (server + sidecar as a pair)"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.migrate["cms-migrate"].container_definitions)[0].image == local.cms_role_image.worker["cms-server"] && output.cms_roles.roles.api.commit == "c1" && output.cms_roles.roles.frontend.commit == "c2"
    error_message = "the migrator runs the worker's pin; the outputs name each role's commit"
  }
}

run "an_override_image_wins_for_every_role" {
  command = apply
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
    images            = { cms-server = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = alltrue([for r in ["frontend", "api", "worker"] : endswith(local.cms_role_image[r]["cms-server"], "@sha256:1111111111111111111111111111111111111111111111111111111111111111")])
    error_message = "var.images overrides every role"
  }
}

run "parking_the_worker_refuses_the_front_end_role" {
  command = plan
  variables {
    cms_split         = true
    cms_frontend_role = "frontend"
    parked_services   = ["cms-worker"]
    cms_size          = { cpu = 2048, memory = 4096 }
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = true, api_tg_routed = true }
      }
    }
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

# ---------- THE PIN RULE (audit of c5cab21, B1; compute main.tf) ----------

# A full release (only = all): every pin = the top level.
run "pin_rule_full_release_ok" {
  command = plan
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.full.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = length(local.role_pin_problems) == 0
    error_message = "the pin rule: ${join("; ", local.role_pin_problems)}"
  }
}

# B1: a full release whose worker pin is older than the top level (a merged old roles block) — the migrator would run old code.
run "pin_rule_full_release_with_a_stale_worker_refused" {
  command = plan
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.full-stale-worker.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# A page-only release (only = frontend): the front end = the top level, api = worker.
run "pin_rule_page_only_ok" {
  command = plan
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = length(local.role_pin_problems) == 0
    error_message = "the pin rule: ${join("; ", local.role_pin_problems)}"
  }
}

# only = frontend, but the api and the worker run different code.
run "pin_rule_page_only_with_api_and_worker_apart_refused" {
  command = plan
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.page-only-split-pins.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# S1: the only partial release is page-only.
run "pin_rule_only_api_refused" {
  command = plan
  variables {
    cms_split         = true
    site_release_path = "tests/fixtures/aisolver-www.only-api.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# B1: before the split no pin may differ from the top level (it would roll cms to the old pin).
run "pin_rule_before_the_split_page_only_refused" {
  command = plan
  variables {
    cms_split         = false
    site_release_path = "tests/fixtures/aisolver-www.page-only.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

# Before the split a full release's pins (all = the top level) are fine.
run "pin_rule_before_the_split_full_ok" {
  command = plan
  variables {
    cms_split         = false
    site_release_path = "tests/fixtures/aisolver-www.full.json"
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://i.example:3200", engine_url = "http://i.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = false, api_tg_routed = true }
      }
    }
  }
  assert {
    condition     = length(local.role_pin_problems) == 0
    error_message = "the pin rule: ${join("; ", local.role_pin_problems)}"
  }
}

# The switches come from envs/prod2/site-roles.json when the variables are unset (null) — whatever step the file is at
# (edge-alb's state here is the switch fully on, so every step's file passes the preflight).
run "the_switches_come_from_the_committed_file" {
  command = plan
  variables {
    cms_split           = null
    cms_frontend_role   = null
    cms_size            = null
    cms_worker_capacity = null
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
        private_services = { files_url = "http://internal-gkoi-prod2-engine-internal.example:3200", engine_url = "http://internal-gkoi-prod2-engine-internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = true, api_paths = true, api_tg_routed = true }
      }
    }
  }
  assert {
    condition = (
      local.cms_split == jsondecode(file("../site-roles.json")).split &&
      local.cms_frontend_role == jsondecode(file("../site-roles.json")).frontend_role &&
      jsonencode(local.cms_size) == jsonencode(jsondecode(file("../site-roles.json")).cms_size) &&
      jsonencode(local.cms_worker_capacity) == jsonencode(jsondecode(file("../site-roles.json")).worker)
    )
    error_message = "with the variables unset, the split, the role, the size and the worker bounds are envs/prod2/site-roles.json's"
  }
}

run "a_cms_key_in_sizes_is_refused" {
  command = plan
  variables {
    sizes = { cms = { cpu = 1024, memory = 2048 } }
  }
  expect_failures = [var.sizes]
}
