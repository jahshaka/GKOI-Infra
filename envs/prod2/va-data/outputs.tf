# The names of envs/prod2/data's outputs, so the copied stacks read them unchanged (its two bucket outputs stay there),
# plus what va-stats and va-move need.

# --- The CMS content disk ----------------------------------------------------------------------------------------

output "efs_id" {
  value = aws_efs_file_system.cms.id
}

output "efs_arn" {
  value = aws_efs_file_system.cms.arn
}

output "efs_cms_content_access_point_id" {
  value = aws_efs_access_point.cms_content.id
}

output "efs_cms_content_access_point_arn" {
  value = aws_efs_access_point.cms_content.arn
}

output "efs_security_group_id" {
  description = "The CMS disk's group (va-move adds its temporary copy rule to it)."
  value       = aws_security_group.efs.id
}

# --- statd's buffer disk (va-stats mounts it and adds NFS from statd's group; va-move fills it) ---------------------

output "stats_efs_id" {
  value = aws_efs_file_system.stats.id
}

output "stats_efs_arn" {
  value = aws_efs_file_system.stats.arn
}

output "stats_efs_access_point_id" {
  value = aws_efs_access_point.statd.id
}

output "stats_efs_access_point_arn" {
  value = aws_efs_access_point.statd.arn
}

output "stats_efs_security_group_id" {
  value = aws_security_group.stats_efs.id
}

output "efs_allow_conditions" {
  description = "The STATS disk policy's Allow conditions (the access-point lock), for va-stats' `efs` output."
  value       = local.efs_allow_conditions
}

# --- Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2) -------------------------------------------------------------

output "product_db" {
  description = "Per created product: { instance_id, endpoint, port, security_group_id, master_secret_arn (null until RDS-managed) }."
  value       = { for k, m in module.store : k => m.db }
}

output "product_valkey" {
  description = "Per created product with a Valkey (not stats): { id, secret_arn, security_group_id, member_clusters }."
  value       = { for k, m in module.store : k => m.valkey if m.valkey != null }
}
