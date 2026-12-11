output "secrets_to_fill" {
  description = "Every Secrets Manager entry created EMPTY: name → ARN."
  value       = { for k, s in aws_secretsmanager_secret.stats : s.name => s.arn }
}

output "db_bootstrap" {
  value = {
    family             = aws_ecs_task_definition.bootstrap.family
    execution_role_arn = aws_iam_role.exec["stats-db-bootstrap"].arn
    task_role_arn      = null # none: the container has no AWS credentials
    log_group          = aws_cloudwatch_log_group.stats["stats-db-bootstrap"].name
    run_config         = aws_ssm_parameter.bootstrap_run_config.name
    run_task_request   = jsonencode(local.bootstrap_run_task)
  }
}

output "listener_rule_table" {
  value = local.listener_rule_table
}

output "internal_rule_table" {
  value = local.internal_rule_table
}

output "endpoints" {
  value = {
    public                  = "https://${local.public_fqdn}"
    origin                  = local.origin_fqdn
    admin                   = "https://${local.admin_fqdn}"
    cloudfront_id           = aws_cloudfront_distribution.stats.id
    cloudfront_domain       = aws_cloudfront_distribution.stats.domain_name
    statd_forward_url       = local.internal_url
    admin_source_restricted = length(local.admin_source_cidrs) > 0
    cloudfront = {
      aliases = sort(tolist(aws_cloudfront_distribution.stats.aliases))
      # header NAMES only (the value is the origin secret)
      origins       = nonsensitive([for o in aws_cloudfront_distribution.stats.origin : { domain = o.domain_name, protocol = o.custom_origin_config[0].origin_protocol_policy, headers = sort([for h in o.custom_header : h.name]) }])
      ordered_paths = [for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.path_pattern]
      ordered = { for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.path_pattern => {
        methods               = join(",", sort(b.allowed_methods))
        origin_request_policy = b.origin_request_policy_id
        cache_policy          = b.cache_policy_id
      } }
      default_methods          = sort(aws_cloudfront_distribution.stats.default_cache_behavior[0].allowed_methods)
      default_cache_policy     = aws_cloudfront_distribution.stats.default_cache_behavior[0].cache_policy_id
      viewer_protocol_policies = distinct(concat([aws_cloudfront_distribution.stats.default_cache_behavior[0].viewer_protocol_policy], [for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.viewer_protocol_policy]))
    }
    dns = sort(concat([for r in aws_route53_record.public : "${r.name} ${r.type} alias"], [for r in aws_route53_record.alb_host : "${r.name} ${r.type} alias"]))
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

# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6): where stats points, the new 5432 rules, the prune task and
# the tasks per service. No secret value (secret ARNs only). tests/no-crossover.tftest.hcl pins it.
output "no_crossover" {
  value = {
    db_home              = var.db_home
    db_endpoint          = local.db_home.endpoint
    bootstrap_pghost     = one([for e in jsondecode(aws_ecs_task_definition.bootstrap.container_definitions)[0].environment : e.value if e.name == "PGHOST"])
    bootstrap_master_arn = local.db_home.master_secret_arn
    to_rds_own           = { for k, r in aws_vpc_security_group_egress_rule.to_rds_own : k => { from = r.security_group_id, to = r.referenced_security_group_id, port = r.from_port } }
    rds_from_stats_own   = { for k, r in aws_vpc_security_group_ingress_rule.rds_from_stats_own : k => { on = r.security_group_id, from = r.referenced_security_group_id, port = r.from_port } }
    capacity             = local.capacity
    prune = length(aws_ecs_task_definition.prune) == 0 ? null : {
      family             = aws_ecs_task_definition.prune[0].family
      execution_role_arn = aws_iam_role.exec["stats-db-prune"].arn
      container          = jsondecode(aws_ecs_task_definition.prune[0].container_definitions)[0]
      run_config_name    = aws_ssm_parameter.prune_run_config[0].name
      run_config         = jsondecode(aws_ssm_parameter.prune_run_config[0].value)
    }
  }
}

# For the tests (no secret: the config has none; the container JSON names secrets by ARN only).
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
    bootstrap = aws_ecs_task_definition.bootstrap.container_definitions
  }
}

output "exec_secrets" {
  description = "Per execution role: the secret ARNs it may read."
  value       = { for k, e in local.exec : k => sort(e.secrets) }
}

# What this stack holds on objects OTHER stacks own — only additive resources of its own (tests/ pins it exactly).
output "shared_touch" {
  value = merge({
    "alb-sg ${local.alb_sg}"                    = sort([for k, r in aws_vpc_security_group_egress_rule.alb_to_stats : "egress ${r.from_port} -> ${k == "stats-app" ? "stats-app" : "statd"}"])
    "https-listener gkoi-prod2-alb:443"         = sort(concat(["certificate ${aws_acm_certificate.alb.domain_name}"], [for r in local.public_rules : "rule ${r.priority}"]))
    "internal-alb ${data.aws_lb.internal.name}" = ["listener ${aws_lb_listener.internal_app.port}"]
    "internal-alb-sg ${local.internal_sg}"      = sort(["ingress ${aws_vpc_security_group_ingress_rule.internal_alb_from_statd.from_port} <- statd", "egress ${aws_vpc_security_group_egress_rule.internal_alb_to_app.from_port} -> stats-app"])
    "rds-sg ${local.rds_sg}"                    = sort([for k, r in aws_vpc_security_group_ingress_rule.rds_from_stats : "ingress ${r.from_port} <- ${k}"])
    },
    # The stats OWN instance SG (the data stack's, B2): only once product_db.stats exists (B6).
    { for k, r in aws_vpc_security_group_ingress_rule.rds_from_stats_own : "rds-stats-sg ${local.own_db_sg}" => "ingress ${r.from_port} <- ${k}"... },
  )
}

# The buffer's file-system policy: the Allow's conditions (tests/ pins the access-point lock).
output "efs" {
  value = {
    access_point_arn = aws_efs_access_point.statd.arn
    allow_conditions = local.efs_allow_conditions
  }
}
