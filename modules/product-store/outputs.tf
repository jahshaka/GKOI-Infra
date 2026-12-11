output "db" {
  description = "The product RDS instance. master_secret_arn is null until the master is RDS-managed."
  value = {
    instance_id       = aws_db_instance.this.identifier
    endpoint          = aws_db_instance.this.address
    port              = aws_db_instance.this.port
    security_group_id = aws_security_group.pg.id
    master_secret_arn = var.managed_master ? try(aws_db_instance.this.master_user_secret[0].secret_arn, null) : null
  }
}

output "valkey" {
  description = "The product Valkey, or null when the product has none. member_clusters: the node ids, for per-member alarms (B4)."
  value = var.valkey ? {
    id                = aws_elasticache_replication_group.this[0].id
    secret_arn        = aws_secretsmanager_secret.valkey[0].arn
    security_group_id = aws_security_group.valkey[0].id
    member_clusters   = sort(tolist(aws_elasticache_replication_group.this[0].member_clusters))
  } : null
}

output "shape" {
  description = "What the stores admit and how they are built (rule sources, restore source, HA): read by the offline tests and the V1 / V7 checks. No secret."
  value = {
    db_snapshot_identifier = aws_db_instance.this.snapshot_identifier
    db_multi_az            = aws_db_instance.this.multi_az
    db_instance_class      = aws_db_instance.this.instance_class
    db_deletion_protection = aws_db_instance.this.deletion_protection
    db_skip_final_snapshot = aws_db_instance.this.skip_final_snapshot
    db_final_snapshot_id   = aws_db_instance.this.final_snapshot_identifier
    pg_ingress_sg_ids      = sort([for r in aws_vpc_security_group_ingress_rule.pg : r.referenced_security_group_id])
    valkey = var.valkey ? {
      snapshot_name              = aws_elasticache_replication_group.this[0].snapshot_name
      secret_recovery_days       = aws_secretsmanager_secret.valkey[0].recovery_window_in_days
      num_cache_clusters         = aws_elasticache_replication_group.this[0].num_cache_clusters
      automatic_failover_enabled = aws_elasticache_replication_group.this[0].automatic_failover_enabled
      multi_az_enabled           = aws_elasticache_replication_group.this[0].multi_az_enabled
      notification_topic_arn     = aws_elasticache_replication_group.this[0].notification_topic_arn
      ingress_sg_ids             = sort([for r in aws_vpc_security_group_ingress_rule.valkey_from_sg : r.referenced_security_group_id])
      ingress_cidrs              = sort([for r in aws_vpc_security_group_ingress_rule.valkey_from_cidr : r.cidr_ipv4])
    } : null
  }
}
