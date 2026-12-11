# One product's OWN stores on prod (SPEC-PROD-NO-CROSSOVER-V1 B2): an RDS PostgreSQL 16 instance and, when `valkey`,
# a Valkey replication group, each RESTORED from a snapshot of the shared stores (D6: hard stop, snapshot restore)
# and never created empty. Each has its own security group (admitting only the product task SG, plus the engine
# Valkey peers), parameter group, subnet group and log groups. The shapes copy the shared stores in
# envs/prod2/data/main.tf (aws_db_instance.pg, aws_elasticache_replication_group.valkey) except where the spec says.

terraform {
  required_version = ">= 1.9.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

locals {
  db_id     = "gkoi-prod2-pg-${var.name}"
  valkey_id = "gkoi-prod2-valkey-${var.name}"
  n_valkey  = var.valkey ? 1 : 0
}

# =================================================================================================================
# RDS PostgreSQL 16
# =================================================================================================================

resource "aws_db_subnet_group" "this" {
  name       = local.db_id
  subnet_ids = var.subnet_ids
}

resource "aws_security_group" "pg" {
  name        = local.db_id
  description = "RDS Postgres ${var.name}: 5432 from the ${var.name} product tasks only"
  vpc_id      = var.vpc_id
  tags        = { Name = local.db_id }
}

resource "aws_vpc_security_group_ingress_rule" "pg" {
  for_each                     = toset(var.admit_sg_ids)
  security_group_id            = aws_security_group.pg.id
  description                  = "Postgres from the ${var.name} product tasks"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = each.value
}

# A copy of the shared gkoi-prod2-pg16 group's 7 parameters.
resource "aws_db_parameter_group" "this" {
  name        = "gkoi-prod2-pg16-${var.name}"
  family      = "postgres16"
  description = "GKOI prod2 ${var.name}: TLS required, slow-statement and lock logging"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = tostring(var.log_min_duration_ms)
  }
  parameter {
    name  = "log_lock_waits"
    value = "1"
  }
  parameter {
    name  = "log_temp_files"
    value = "10240" # kB: log temp files over 10 MB
  }
  parameter {
    name  = "log_autovacuum_min_duration"
    value = "10000"
  }
  parameter {
    name  = "log_connections"
    value = "1"
  }
  parameter {
    name  = "log_disconnections"
    value = "1"
  }

  lifecycle {
    create_before_destroy = true
  }
}

# Pre-created so the retention is ours (RDS would create them with "never expire").
resource "aws_cloudwatch_log_group" "pg" {
  for_each          = toset(["postgresql", "upgrade"])
  name              = "/aws/rds/instance/${local.db_id}/${each.key}"
  retention_in_days = 30
}

resource "aws_db_instance" "this" {
  identifier     = local.db_id
  engine         = "postgres"
  engine_version = var.engine_version
  instance_class = var.instance_class

  # Restored, never empty. The databases, roles, app passwords and the master USERNAME come from the snapshot
  # (username is never set here: it is ForceNew). The prune task (db-restore, B5b) then drops the foreign databases.
  snapshot_identifier = var.snapshot_identifier

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  # [unverified] that RDS accepts this on a snapshot restore (spec 6.2 step 2). null = leave the snapshot password.
  manage_master_user_password = var.managed_master ? true : null

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.pg.id]
  publicly_accessible    = false
  multi_az               = var.multi_az
  parameter_group_name   = aws_db_parameter_group.this.name
  ca_cert_identifier     = "rds-ca-rsa2048-g1"

  backup_retention_period    = var.backup_retention_days
  backup_window              = var.backup_window
  maintenance_window         = var.maintenance_window
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  apply_immediately          = false

  # On for every store; the rehearsal turns it off for trial in one apply before removing it (spec 6.2 step 7).
  deletion_protection = var.deletion_protection
  # A product keeps its final snapshot on removal; trial skips it, so a second rehearsal never collides on the name.
  skip_final_snapshot       = var.skip_final_snapshot
  final_snapshot_identifier = var.skip_final_snapshot ? null : "${local.db_id}-final"

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  tags = { Name = local.db_id }

  lifecycle {
    # A later edit of the snapshot name must never replace a live instance.
    ignore_changes = [snapshot_identifier]

    precondition {
      condition     = var.snapshot_identifier != null && try(length(var.snapshot_identifier) > 0, false)
      error_message = "product-store ${var.name}: snapshot_identifier is required; a store is never created empty."
    }
  }

  depends_on = [aws_cloudwatch_log_group.pg]
}

# =================================================================================================================
# ElastiCache Valkey (primary + replicas), only when var.valkey
# =================================================================================================================

resource "aws_elasticache_subnet_group" "this" {
  count      = local.n_valkey
  name       = local.valkey_id
  subnet_ids = var.subnet_ids
}

resource "aws_security_group" "valkey" {
  count       = local.n_valkey
  name        = local.valkey_id
  description = "Valkey ${var.name}: 6379 from the ${var.name} product tasks and its listed peers only"
  vpc_id      = var.vpc_id
  tags        = { Name = local.valkey_id }
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_sg" {
  for_each                     = var.valkey ? toset(concat(var.admit_sg_ids, var.valkey_peer_sg_ids)) : toset([])
  security_group_id            = aws_security_group.valkey[0].id
  description                  = "Valkey ${var.name} from an admitted security group"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = each.value
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_cidr" {
  for_each          = var.valkey ? toset(var.valkey_peer_cidrs) : toset([])
  security_group_id = aws_security_group.valkey[0].id
  description       = "Valkey ${var.name} from a peered VPC"
  ip_protocol       = "tcp"
  from_port         = 6379
  to_port           = 6379
  cidr_ipv4         = each.value
}

resource "aws_elasticache_parameter_group" "this" {
  count       = local.n_valkey
  name        = local.valkey_id
  family      = var.valkey_parameter_family
  description = "GKOI prod2 ${var.name}: noeviction (G3, REDIS_REQUIRE_NOEVICTION)"

  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }
}

# Printable, no '@', '"' or '/': alphanumerics only, so it also needs no escaping inside a URL.
resource "random_password" "valkey_auth" {
  count   = local.n_valkey
  length  = 64
  special = false
}

resource "aws_cloudwatch_log_group" "valkey_slow" {
  count             = local.n_valkey
  name              = "/gkoi/prod2/valkey-${var.name}/slow-log"
  retention_in_days = 30
}

resource "aws_elasticache_replication_group" "this" {
  count                = local.n_valkey
  replication_group_id = local.valkey_id
  description          = "GKOI prod2 Valkey (${var.name} only)"
  engine               = "valkey"
  engine_version       = var.valkey_engine_version
  node_type            = var.valkey_node_type
  port                 = 6379

  # Restored from the shared node final snapshot; the foreign db numbers are flushed afterwards (B5b).
  snapshot_name = var.valkey_snapshot_name

  num_cache_clusters         = 1 + var.valkey_replicas
  automatic_failover_enabled = var.valkey_replicas > 0
  multi_az_enabled           = var.valkey_replicas > 0

  parameter_group_name = aws_elasticache_parameter_group.this[0].name
  subnet_group_name    = aws_elasticache_subnet_group.this[0].name
  security_group_ids   = [aws_security_group.valkey[0].id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  # [unverified] that ElastiCache takes a new auth token on a snapshot restore (spec 6.2 step 2).
  auth_token = random_password.valkey_auth[0].result

  # Failover is not silent: ElastiCache publishes its events (failover, node replaced) here.
  notification_topic_arn = var.notification_topic_arn

  snapshot_retention_limit   = 1
  snapshot_window            = "09:00-10:00"
  maintenance_window         = "tue:12:00-tue:13:00"
  auto_minor_version_upgrade = true
  apply_immediately          = false

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.valkey_slow[0].name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }

  lifecycle {
    # A later edit of the snapshot name must never replace a live group.
    ignore_changes = [snapshot_name]

    precondition {
      condition     = var.valkey_snapshot_name != null && try(length(var.valkey_snapshot_name) > 0, false)
      error_message = "product-store ${var.name}: valkey_snapshot_name is required when valkey; a store is never created empty."
    }
  }
}

resource "aws_secretsmanager_secret" "valkey" {
  count                   = local.n_valkey
  name                    = "gkoi/prod2/${var.name}/valkey"
  description             = "Valkey ${var.name} auth token + TLS connection URL (rediss://, no db number). Managed by Terraform (data stack, product-store)."
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret_version" "valkey" {
  count     = local.n_valkey
  secret_id = aws_secretsmanager_secret.valkey[0].id
  secret_string = jsonencode({
    auth_token = random_password.valkey_auth[0].result
    host       = aws_elasticache_replication_group.this[0].primary_endpoint_address
    port       = 6379
    tls        = true
    url        = "rediss://:${random_password.valkey_auth[0].result}@${aws_elasticache_replication_group.this[0].primary_endpoint_address}:6379"
  })
}
