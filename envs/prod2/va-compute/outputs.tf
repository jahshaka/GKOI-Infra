output "cluster_name" {
  description = "va-network's cluster, passed on for the stacks that read this one."
  value       = local.net.cluster_name
}

output "cluster_arn" {
  value = local.net.cluster_arn
}

output "services" {
  description = "service name → task-definition family (the ECS service names inside cluster gkoi-prod2)."
  value = merge(
    {
      (module.cms.service_name)           = module.cms.task_definition_family
      (module.engine_api.service_name)    = module.engine_api.task_definition_family
      (module.engine_worker.service_name) = module.engine_worker.task_definition_family
      (module.fm_api.service_name)        = module.fm_api.task_definition_family
      (module.fm_worker.service_name)     = module.fm_worker.task_definition_family
    },
    { for m in module.fm_web : m.service_name => m.task_definition_family },
    { for m in module.cms_api : m.service_name => m.task_definition_family },
    { for m in module.cms_worker : m.service_name => m.task_definition_family },
  )
}

output "cms_roles" {
  description = "The site's three roles as applied (SPEC-SITE-ROLES-V1): the switches, per role its service, SERVER_ROLE, the site commit and the images it runs (release pins), and the task size. No secret."
  value = {
    split         = local.cms_split
    frontend_role = local.cms_frontend_role
    roles = {
      frontend = { service = "cms", server_role = local.cms_frontend_role, commit = local.cms_role_commit.frontend, images = local.cms_role_image.frontend, cpu = local.cms_size.cpu, memory = local.cms_size.memory }
      api      = local.cms_split ? { service = "cms-api", server_role = "api", commit = local.cms_role_commit.api, images = local.cms_role_image.api, cpu = var.sizes["cms-api"].cpu, memory = var.sizes["cms-api"].memory } : null
      worker   = local.cms_split ? { service = "cms-worker", server_role = "worker", commit = local.cms_role_commit.worker, images = local.cms_role_image.worker, cpu = var.sizes["cms-worker"].cpu, memory = var.sizes["cms-worker"].memory } : null
    }
    migrate_image = local.cms_role_image.worker["cms-server"]
  }
}

output "migrate_task_families" {
  description = "Run ONE before the matching service update: ecs run-task --cluster gkoi-prod2 --launch-type FARGATE --task-definition <family> --network-configuration (run_task_network_by_app.<app>: cms-migrate → cms, engine-migrate → engine, fm-migrate → fm)."
  value       = { for k, t in aws_ecs_task_definition.migrate : k => t.family }
}

output "run_task_network" {
  description = "The awsvpcConfiguration a one-off run-task needs (the services' own subnets + SG, no public IP)."
  value = {
    subnets        = local.subnets
    securityGroups = local.tasks_sg
    assignPublicIp = "DISABLED"
  }
}

# SPEC-PROD-NO-CROSSOVER-V1 B3. A one-off task's SGs are given at run-task, not in its task definition: each app's
# migrator (and the ops psql task, B5a) is RUN with its own entry, so it reaches that app's own instance after the switch.
output "run_task_network_by_app" {
  description = "Per app (cms, engine, fm): the awsvpcConfiguration for its one-off run-task — the services' subnets, [shared tasks SG, the app's product SG], no public IP."
  value = { for p, sgs in local.app_sgs : p => {
    subnets        = local.subnets
    securityGroups = sgs
    assignPublicIp = "DISABLED"
  } }
}

output "app_db" {
  description = "Per app (cms, engine, fm): the Postgres it uses as applied ({ host, port }: its own store). No secret."
  value       = local.app_db
}

output "secrets_to_fill" {
  description = "Every Secrets Manager entry of the three apps (made by va-secrets): name → ARN. Each needs a value before the first task starts."
  value       = { for k, s in data.aws_secretsmanager_secret.app : s.name => s.arn }
}

output "execution_role_arns" {
  value = { for k, r in aws_iam_role.exec : k => r.arn }
}

output "task_role_arns" {
  value = { for k, r in aws_iam_role.task : k => r.arn }
}

output "images" {
  description = "The image each task runs (repo@digest or repo:tag)."
  value       = local.image
}

# Compared with envs/prod2/compute's in tests/same-as-compute.tftest.hcl; delete it with that stack.
output "task_containers" {
  description = "Task family (without gkoi-prod2-) → its container definitions as given to ECS: images, plain environment, secret ARNs. No secret value."
  value = merge(
    {
      cms           = jsondecode(local.cms_frontend_containers_json)
      cms-api       = local.cms_web_containers.api
      cms-worker    = [local.cms_worker_server]
      engine-api    = [for c in [local.engine_api, local.engine_edge] : c if c != null]
      engine-worker = [local.engine_worker]
      fm-api        = [local.fm_api]
      fm-worker     = [local.fm_worker]
    },
    { for k, t in local.migrate_tasks : k => [t.container] },
  )
}

output "rehearsal" {
  description = "The rehearsal switch as applied: on/off, the engine's S3_BUCKET, the services NOT parked (the rehearsal stack's driver checks it)."
  value = {
    enabled       = var.rehearsal
    engine_bucket = local.engine_bucket
    running       = sort([for n, p in local.is_parked : n if !p && (n != "fm-web" || var.fm_web_enabled) && (!contains(["cms-api", "cms-worker"], n) || local.cms_split)])
  }
}
