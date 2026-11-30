output "repositories" {
  description = "name → repository URL: push the War Room's images here (README \"Apply order\" step 2)."
  value       = { for k, r in aws_ecr_repository.stats : k => r.repository_url }
}

output "stage" {
  value = { stage = var.stage, parked = var.parked }
}

# The rest exists only with stage = "full" (null before).
output "secrets_to_fill" {
  description = "Every Secrets Manager entry this stack created EMPTY: name → ARN. Put a value in each (no trailing newline) before the bootstrap and the unpark."
  value       = try(module.stack[0].secrets_to_fill, null)
}

output "db_bootstrap" {
  description = "The one-off database bootstrap: its task family, roles, log group, run-config parameter and the exact run-task request (no secret in it)."
  value       = try(module.stack[0].db_bootstrap, null)
}

output "listener_rule_table" {
  description = "priority → \"<hosts> [paths] [methods] [source] [secret×N] => <action>\" for this stack's rules on the public HTTPS listener (no secret value)."
  value       = try(module.stack[0].listener_rule_table, null)
}

output "internal_rule_table" {
  description = "The internal ALB's :8860 listener (statd → the app): priority → rule."
  value       = try(module.stack[0].internal_rule_table, null)
}

output "endpoints" {
  description = "The names, the CloudFront distribution and the ALB target groups."
  value       = try(module.stack[0].endpoints, null)
}

output "services" {
  value = try(module.stack[0].services, null)
}
