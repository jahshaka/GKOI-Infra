output "transit_bucket" {
  value = aws_s3_bucket.transit.id
}

output "task_families" {
  value = { for k, t in aws_ecs_task_definition.restore : k => t.family }
}

output "log_group" {
  value = aws_cloudwatch_log_group.restore.name
}

output "run_config_parameter" {
  value = aws_ssm_parameter.run_config.name
}

output "images" {
  value = local.image
}

output "split_task_families" {
  description = "The no-crossover split's one-off tasks per product present in the data stack (SPEC-PROD-NO-CROSSOVER-V1 B5b): prune (Postgres) and flush (Valkey). Empty until a store exists."
  value = {
    prune = { for k, t in aws_ecs_task_definition.prune : k => t.family }
    flush = { for k, t in aws_ecs_task_definition.flush : k => t.family }
  }
}

output "split_exec_role_arns" {
  description = "Per product: its own execution role for the prune / flush tasks (no task role: the scripts make no AWS call)."
  value       = { for k, r in aws_iam_role.split_exec : k => r.arn }
}
