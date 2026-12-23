# The names of envs/prod2/stats' outputs, less what stays there (repositories, CloudFront, DNS) or lives elsewhere (the
# secrets, the database bootstrap).

output "control" {
  description = "control-home.json as applied, and the tasks per service that follow from it (min = max)."
  value       = { home = local.control_home, idle_boot = local.idle_boot, hold = local.hold, capacity = local.capacity }

  # Here because an output's precondition stops the plan whatever the resources do.
  precondition {
    condition     = contains(["usw2", "use1"], local.control_home)
    error_message = "envs/prod2/control-home.json: home is usw2 or use1 (got \"${local.control_home}\")."
  }
  precondition {
    condition     = !contains(local.idle_boot, "statd")
    error_message = "envs/prod2/control-home.json: statd is never idle-booted (it needs the internet, and it is proven at the switch, S8)."
  }
  # A misspelt name in hold would START its service at the flip.
  precondition {
    condition     = length(setsubtract(concat(local.idle_boot, local.hold), ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "stats-app", "statd"])) == 0
    error_message = "envs/prod2/control-home.json: idle_boot or hold names a service that does not exist."
  }
  precondition {
    condition     = length(local.move_problems) == 0
    error_message = "SSM /gkoi/prod2/move/state (us-east-1) does not allow these services to run: ${join("; ", local.move_problems)}. stats-app needs db.stats = final; statd db.stats and efs.stats = final. Until then keep them in control-home.json's hold."
  }
  precondition {
    condition     = length(local.move_reparked) == 0
    error_message = "the new side of stats is live since ${coalesce(local.move_started, "?")}; remove it from hold first (held or parked: ${join(", ", local.move_reparked)}). This apply would put it back to 0 (marker started.stats in SSM /gkoi/prod2/move/state, written by gkoi-home-services)."
  }
}

output "listener_rule_table" {
  description = "priority → \"<hosts> [paths] [methods] [source] [secret×N] => <action>\" for this stack's rules on the public HTTPS listener (no secret value)."
  value       = local.listener_rule_table
}

output "internal_rule_table" {
  description = "The internal ALB's :8860 listener (statd → the app): priority → rule."
  value       = local.internal_rule_table
}

output "endpoints" {
  description = "The names and the ALB target groups."
  value = {
    origin                  = local.origin_fqdn
    admin                   = "https://${local.admin_fqdn}"
    statd_forward_url       = local.internal_url
    admin_source_restricted = length(local.admin_source_cidrs) > 0
    target_groups = {
      statd         = aws_lb_target_group.statd.arn
      statd_live    = aws_lb_target_group.statd_live.arn
      stats_app     = aws_lb_target_group.app.arn
      stats_app_int = aws_lb_target_group.app_internal.arn
    }
  }
}

output "services" {
  value = {
    statd     = { service = module.statd.service_name, family = module.statd.task_definition_family, running = local.capacity.statd > 0 }
    stats-app = { service = module.app.service_name, family = module.app.task_definition_family, running = local.capacity["stats-app"] > 0 }
  }
}

# --- for the tests and a reader (no secret: the config has none; the container JSON names secrets by ARN only) -------

output "statd_config" {
  value = local.statd_config
}

output "app_env" {
  value = local.app_env
}

output "container_definitions" {
  value = {
    statd     = jsonencode([local.statd_config_init, local.statd])
    stats-app = jsonencode([local.app_secrets_init, local.app])
  }
}

output "exec_secrets" {
  description = "Per execution role: the secret ARNs it may read."
  value       = { for k, e in local.exec : k => sort(e.secrets) }
}

# What this stack holds on objects OTHER stacks own — only additive resources of its own (tests/ pins it exactly).
output "shared_touch" {
  value = {
    "alb-sg ${local.alb_sg}"                    = sort([for k, r in aws_vpc_security_group_egress_rule.alb_to_stats : "egress ${r.from_port} -> ${k == "stats-app" ? "stats-app" : "statd"}"])
    "https-listener gkoi-prod2-alb:443"         = sort([for r in local.public_rules : "rule ${r.priority}"])
    "internal-alb ${data.aws_lb.internal.name}" = ["listener ${aws_lb_listener.internal_app.port}"]
    "internal-alb-sg ${local.internal_sg}"      = sort(["ingress ${aws_vpc_security_group_ingress_rule.internal_alb_from_statd.from_port} <- statd", "egress ${aws_vpc_security_group_egress_rule.internal_alb_to_app.from_port} -> stats-app"])
    "rds-stats-sg ${local.own_db_sg}"           = ["ingress ${aws_vpc_security_group_ingress_rule.rds_from_stats_own.from_port} <- stats-app"]
    "stats-efs-sg ${local.efs_sg}"              = ["ingress ${aws_vpc_security_group_ingress_rule.efs_from_statd.from_port} <- statd"]
  }
}

# The buffer disk (va-data's): what statd mounts, and that disk policy's Allow conditions.
output "efs" {
  value = {
    file_system_id   = local.data.stats_efs_id
    access_point_arn = local.data.stats_efs_access_point_arn
    allow_conditions = local.data.efs_allow_conditions
  }
}
