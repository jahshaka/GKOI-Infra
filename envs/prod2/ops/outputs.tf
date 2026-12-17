output "task_families" {
  value = { for k, t in aws_ecs_task_definition.psql : k => t.family }
}

output "execution_role_arn" {
  description = "The ONE role a caller must be allowed to iam:PassRole (iam/gkoi-orchestrator-ops.json). There is no task role."
  value       = aws_iam_role.exec.arn
}

output "log_group" {
  value = aws_cloudwatch_log_group.psql.name
}

output "run_config_parameter" {
  value = aws_ssm_parameter.run_config.name
}

output "image" {
  value = local.image
}

output "homes" {
  description = "Audit M4: per app, its home (envs/prod2/db-home.json) and the host its psql task uses (always equal: the plan refuses otherwise). The runbook reads it after each part's ops apply."
  value       = { for app in keys(var.apps) : app => { home = local.db_home[app], pghost = local.app_db[app].host } }
}
