# The old shared stores' outputs (db_instance_id, db_endpoint, db_port, db_master_secret_arn, db_security_group_id,
# valkey_id, valkey_primary_endpoint, valkey_secret_arn, valkey_security_group_id) were removed with those stores on
# 2026-12-18; no stack reads them any more (compute, ops, stats, observability, media and db-restore were applied first).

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

# --- Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2): the ONLY stores; read by compute, ops, stats, observability --

output "product_db" {
  description = "Per created product: { instance_id, endpoint, port, security_group_id, master_secret_arn (null until RDS-managed) }."
  value       = { for k, m in module.store : k => m.db }
}

output "product_valkey" {
  description = "Per created product with a Valkey (not stats): { id, secret_arn, security_group_id, member_clusters }."
  value       = { for k, m in module.store : k => m.valkey if m.valkey != null }
}
