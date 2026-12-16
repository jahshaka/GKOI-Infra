output "transit_bucket" {
  value = aws_s3_bucket.transit.id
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
  description = "The split's one-off tasks per product present in the data stack (SPEC-PROD-NO-CROSSOVER-V1 revision 5): copy (Postgres, per product) and keys (the engine's Valkey keys). Empty until a store exists."
  value = {
    copy = { for k, t in aws_ecs_task_definition.copy : k => t.family }
    keys = { for t in aws_ecs_task_definition.keys : "engine" => t.family }
  }
}

output "split_exec_role_arns" {
  description = "Per product: its own execution role for the copy task; engine-keys: the key carry's (no task role: the scripts make no AWS call)."
  value       = merge({ for k, r in aws_iam_role.split_exec : k => r.arn }, { for r in aws_iam_role.keys_exec : "engine-keys" => r.arn })
}
