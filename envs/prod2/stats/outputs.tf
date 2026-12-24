output "repositories" {
  description = "name → repository URL: push the War Room's images here."
  value       = { for k, r in aws_ecr_repository.stats : k => r.repository_url }
}

# va-stats puts this value in its own listener rules, so CloudFront's one header opens its load balancer.
output "origin_lock" {
  description = "The X-Origin-Verify value CloudFront sends (SENSITIVE; null before stage = full)."
  value       = try(module.stack[0].origin_lock, null)
  sensitive   = true
}

# The rest exists only with stage = "full" (null before).
output "matchd_key_secrets" {
  description = "The old us-west-2 key secrets, name → ARN (no value)."
  value       = try(module.stack[0].matchd_key_secrets, null)
}

output "endpoints" {
  description = "The names and the CloudFront distribution."
  value       = try(module.stack[0].endpoints, null)
}
