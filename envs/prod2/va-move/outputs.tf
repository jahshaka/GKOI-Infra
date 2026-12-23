output "state_parameter" {
  description = "The SSM parameter (us-east-1) with the move's markers."
  value       = aws_ssm_parameter.state.name
}

# --- The database and Valkey tasks (db.tf) -----------------------------------------------------------------------

output "db_tasks" {
  description = "tools/gkoi-move-db's task families, its run config and its log group."
  value = {
    copy       = { for p, t in aws_ecs_task_definition.copy : p => t.family }
    keys       = { for p, t in aws_ecs_task_definition.valkey : p => t.family }
    run_config = aws_ssm_parameter.db_run_config.name
    log_group  = aws_cloudwatch_log_group.db.name
  }
}

output "db_old_side_rules" {
  description = "Every rule this stack adds to the OLD side: \"<store> <source>\" → port."
  value       = { for k, r in local.old_ingress : k => r.port }
}

# --- The disk copies (efs.tf) ------------------------------------------------------------------------------------

output "efs_tasks" {
  description = "tools/gkoi-move-efs's DataSync tasks (us-east-1), its run config and its log group. No task once home = use1."
  value = {
    tasks      = { for d, t in aws_datasync_task.efs : d => t.arn }
    run_config = aws_ssm_parameter.efs_run_config.name
    log_group  = aws_cloudwatch_log_group.efs.name
  }
}

# --- The probes (probes.tf) --------------------------------------------------------------------------------------

output "probe_run_task" {
  description = "Per probe the request for `aws ecs run-task --region us-east-1 --cli-input-json`. Log: /gkoi/prod2/ecs/move-probes, stream <probe>/probe/<task id>."
  value = { for name, side in { s3-probe = "", fm-orphans-old = "old", fm-orphans-new = "new" } : name => jsonencode(merge(
    {
      cluster        = local.net.cluster_arn
      taskDefinition = aws_ecs_task_definition.probe[side == "" ? "s3-probe" : "fm-orphans"].family
      launchType     = "FARGATE"
      networkConfiguration = { awsvpcConfiguration = {
        subnets        = local.net.home_private_subnet_ids
        securityGroups = [aws_security_group.probes.id]
        assignPublicIp = "DISABLED"
      } }
    },
    side == "" ? {} : { overrides = { containerOverrides = [{ name = "probe", environment = [{ name = "DB_SIDE", value = side }] }] } },
  )) }
}
