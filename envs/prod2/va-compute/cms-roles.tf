# THE SITE'S THREE ROLES (GKOIBuilder SPEC-SITE-ROLES-V1 §6, amended 2026-12-18 §12: three ECS services, 1 / 1 / 1;
# docs/runbooks/SITE-ROLES-PROD-SWITCH.md). One server image, three services:
#
#   HERE ONLY STEP E EXISTS: the preflight refuses a `cms` without SERVER_ROLE=frontend (unset = `all` = a second worker).
#   The branches for the steps before it are envs/prod2/compute's, kept so that the two files still compare.
#
#   cms         the FRONT END (pages, admin, the page JSON). Until STEP D it stays exactly today's task: SERVER_ROLE unset
#               (= all: serves everything, holds the timers lock), 1 vCPU / 2 GB — the switches below do not touch it.
#   cms-api     SERVER_ROLE=api + the same nginx sidecar; edge-alb's target group cms-api (port 8080, the sidecar).
#   cms-worker  SERVER_ROLE=worker, no sidecar, no target group: /health on its own port (8090), an ECS container
#               health check; the only role besides `all` that may take the timers lock.
#
# Shared by the three (the site's needs, docs/AWS-EDGE.md "Roles"): the same env and secrets (cms_server_env +
# cms_server_secret_env), the product SG, the EFS content mount READ-WRITE (uploads land on the front end AND the api
# role; the worker encodes, copies and makes posters), the execution role exec-cms and the task role task-cms (that role
# is only "EFS through the access point + ECS Exec" — every role needs both, nothing to take away), the log groups
# /gkoi/prod2/ecs/cms-server and cms-nginx (one stream PREFIX per service, below: a Logs Insights query reads every role
# in one group, e.g. the sidecar's `api paths sha256` beside the server's `servicePathsSha256`).
#
# Per role (cms_role_env): SERVER_ROLE; DB_POOL_SIZE front end 10 (the default), api 12 (4 go-live slots), worker 8; the
# worker has no NGINX_CACHE_DIR (no page cache of its own; the site still ANNOUNCES purges from it — F6).
#
# THE SIDECAR in each web task forwards EVERY path to its own task's server: CMS_API_UPSTREAM is not set (the sidecar's
# entrypoint then writes no /etc/nginx/roles files and site.conf's `map $uri $cms_role_upstream { default cms_app; … }`
# sends everything to CMS_UPSTREAM = 127.0.0.1:8090). That is right for both web tasks: the ALB sends the front-end
# task only front-end paths and the api task only api paths. No cross-task map exists.
#
# MEMORY (operator 2026-12-18: 2 vCPU / 4 GB per task). Node 20 sizes V8's heap from the memory it is given: DEV's
# measurement (aisolver-www docs/AWS-EDGE.md "Roles: the performance findings", c00325e5) — under a 2 GiB limit a 1 GiB
# heap with a 16 MB young generation; at 4 GiB the ≈ 2 GiB heap with the 32 MB young generation the uncapped one process
# has (the same scavenges and full collections). Today's cms task (1 vCPU / 2 GB, no container limit) is the 2 GiB case.
# So: NO hard `memory` on any container (the server sees the task's 4 GiB), NO NODE_OPTIONS (a --max-old-space-size
# under ≈ 2 GiB brings the small young generation back); soft `memoryReservation`s only — server 512 (its measured RSS
# is ≈ 170–270 MB), nginx 128 — so nginx's share is named and the rest is the server's. cache-init is a one-shot.

locals {
  cms_frontend_split = local.cms_frontend_role == "frontend"

  cms_role_env = { for r in local.cms_roles : r => merge(
    r == "worker" ? { for k, v in local.cms_server_env : k => v if k != "NGINX_CACHE_DIR" } : local.cms_server_env,
    lookup(var.cms_role_env, r, {}),
    { SERVER_ROLE = r },
  ) }
  cms_role_env_list = { for r, m in local.cms_role_env : r => [for k in sort(keys(m)) : { name = k, value = m[k] }] }

  # awslogs stream prefix per service and container (the front end keeps today's three).
  cms_role_log_prefix = {
    frontend = { cache-init = "cache-init", server = "cms-server", nginx = "cms-nginx" }
    api      = { cache-init = "cms-api-cache-init", server = "cms-api-server", nginx = "cms-api-nginx" }
    worker   = { server = "cms-worker" }
  }
  cms_role_log = { for r, m in local.cms_role_log_prefix : r => { for c, p in m : c => {
    logDriver = "awslogs"
    options   = merge(local.awslogs[c == "server" ? "cms-server" : "cms-nginx"].options, { awslogs-stream-prefix = p })
  } } }

  # A web task of the split shape: cache-init + the server of that role + the sidecar.
  cms_web_containers = { for r in ["frontend", "api"] : r => [
    merge(local.cms_cache_init, { image = local.cms_role_image[r]["cms-nginx"], logConfiguration = local.cms_role_log[r]["cache-init"] }),
    merge(local.cms_server, {
      image             = local.cms_role_image[r]["cms-server"]
      environment       = local.cms_role_env_list[r]
      memoryReservation = 512
      logConfiguration  = local.cms_role_log[r].server
    }),
    merge(local.cms_nginx, {
      image             = local.cms_role_image[r]["cms-nginx"]
      memoryReservation = 128
      logConfiguration  = local.cms_role_log[r].nginx
    }),
  ] }

  # The cms service's containers: the split front end at STEP D; before it EXACTLY today's three (only the image is
  # named through the frontend pin, which is today's digest until a release moves it — tests/site-roles.tftest.hcl).
  cms_frontend_containers_json = local.cms_frontend_split ? jsonencode(local.cms_web_containers.frontend) : jsonencode([
    merge(local.cms_cache_init, { image = local.cms_role_image.frontend["cms-nginx"] }),
    merge(local.cms_server, { image = local.cms_role_image.frontend["cms-server"] }),
    merge(local.cms_nginx, { image = local.cms_role_image.frontend["cms-nginx"] }),
  ])

  cms_worker_server = merge(local.cms_server, {
    image             = local.cms_role_image.worker["cms-server"]
    portMappings      = []
    environment       = local.cms_role_env_list.worker
    mountPoints       = [{ sourceVolume = "content", containerPath = "/data/content", readOnly = false }]
    dependsOn         = null
    memoryReservation = 512
    logConfiguration  = local.cms_role_log.worker.server
  })

  # What each site service REALLY runs with, read from its container definitions. Unset = `all`: the process would take the
  # timers lock beside the worker, or lead on a database that is not PROD's.
  site_server_role = { for s, containers in {
    cms        = jsondecode(local.cms_frontend_containers_json)
    cms-api    = local.cms_web_containers.api
    cms-worker = [local.cms_worker_server]
  } : s => try(one([for e in one([for c in containers : c.environment if c.name == "server"]) : e.value if e.name == "SERVER_ROLE"]), null) }
  site_role_problems = [
    for s, r in { cms = "frontend", cms-api = "api", cms-worker = "worker" } :
    "${s} has ${local.site_server_role[s] == null ? "none" : coalesce(local.site_server_role[s], "an empty one")}, needs ${r}" if local.site_server_role[s] != r
  ]
}

module "cms_api" {
  source       = "../../../modules/ecs-service"
  count        = local.cms_split ? 1 : 0
  name         = "cms-api"
  cluster_arn  = local.net.cluster_arn
  cluster_name = local.net.cluster_name

  cpu    = var.sizes["cms-api"].cpu
  memory = var.sizes["cms-api"].memory

  container_definitions = jsonencode(local.cms_web_containers.api)
  efs_volumes = {
    content = {
      file_system_id  = local.data.efs_id
      access_point_id = local.data.efs_cms_content_access_point_id
    }
  }
  scratch_volumes = ["nginx-cache"]

  execution_role_arn = aws_iam_role.exec["cms"].arn
  task_role_arn      = aws_iam_role.task["cms"].arn
  subnet_ids         = local.subnets
  security_group_ids = local.app_sgs["cms"]

  load_balancer = {
    target_group_arn = try(local.tg["cms-api"].arn, "UNRESOLVED-cms-api-target-group") # the preflight stops a plan without it
    container_name   = "nginx"
    container_port   = 8080
  }
  health_check_grace_period_seconds = 300 # as cms: every role migrates under the migrator lock before it listens

  # Scale it in edge-alb's services["cms-api"] (min / max), as every load-balanced service.
  min_capacity          = local.is_parked["cms-api"] ? 0 : try(local.tg["cms-api"].min_capacity, 1)
  max_capacity          = local.is_parked["cms-api"] ? 0 : try(local.tg["cms-api"].max_capacity, 1)
  cpu_target_percent    = var.cpu_target_percent
  wait_for_steady_state = var.wait_for_steady_state || var.cms_roll_order_wait

  depends_on = [terraform_data.preflight]
}

module "cms_worker" {
  source       = "../../../modules/ecs-service"
  count        = local.cms_split ? 1 : 0
  name         = "cms-worker"
  cluster_arn  = local.net.cluster_arn
  cluster_name = local.net.cluster_name

  cpu    = var.sizes["cms-worker"].cpu
  memory = var.sizes["cms-worker"].memory

  container_definitions = jsonencode([local.cms_worker_server])
  efs_volumes = {
    content = {
      file_system_id  = local.data.efs_id
      access_point_id = local.data.efs_cms_content_access_point_id
    }
  }

  execution_role_arn = aws_iam_role.exec["cms"].arn
  task_role_arn      = aws_iam_role.task["cms"].arn
  subnet_ids         = local.subnets
  security_group_ids = local.app_sgs["cms"]

  # No load balancer: ECS judges the task by the container health check (/health on 8090). A deploy surges (100 / 200):
  # the new worker boots, polls the timers lock every 2 s and arms nothing until the old one has drained and exited.
  min_capacity          = local.is_parked["cms-worker"] ? 0 : local.cms_worker_capacity.min
  max_capacity          = local.is_parked["cms-worker"] ? 0 : local.cms_worker_capacity.max
  cpu_target_percent    = var.cpu_target_percent
  wait_for_steady_state = var.wait_for_steady_state || var.cms_roll_order_wait

  depends_on = [terraform_data.preflight]
}
