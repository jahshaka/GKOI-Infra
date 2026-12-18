# Stage 1 — data: RDS PostgreSQL 16 (single-AZ, operator ruling), ElastiCache Valkey (one node, noeviction per G3,
# TLS + auth token), EFS for the CMS content. Only the ECS tasks' SG (from the network stack) reaches any of them.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

# The media stack's state, read ONLY for the usw2 home box's security group (audit M1): the engine's own Valkey admits it
# from THIS stack, created together with the engine store, so the box reaches the new Valkey with no media apply (the
# spokes come in by peer CIDR, below). The media stack no longer holds a rule on the engine store. defaults: a state
# without boxes (no media box) adds no rule.
data "terraform_remote_state" "media" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/media/terraform.tfstate"
    region = "us-west-2"
  }
  defaults = {
    boxes = {}
  }
}

locals {
  net      = data.terraform_remote_state.network.outputs
  tasks_sg = local.net.ecs_tasks_security_group_id
  db_id    = "gkoi-prod2-pg"
}

# =================================================================================================================
# RDS PostgreSQL 16
# =================================================================================================================

resource "aws_db_subnet_group" "pg" {
  name       = "gkoi-prod2-pg"
  subnet_ids = local.net.home_private_subnet_ids
}

resource "aws_security_group" "pg" {
  name        = "gkoi-prod2-pg"
  description = "RDS Postgres: 5432 from the ECS tasks only"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-pg" }
}

resource "aws_vpc_security_group_ingress_rule" "pg_from_tasks" {
  security_group_id            = aws_security_group.pg.id
  description                  = "Postgres from the ECS tasks"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = local.tasks_sg
}

resource "aws_db_parameter_group" "pg16" {
  name        = "gkoi-prod2-pg16"
  family      = "postgres16"
  description = "GKOI prod2: TLS required, slow-statement and lock logging"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
    # 2026-12-17: recorded in state as pending-reboot (how it was first applied); named here so a data apply (the
    # no-crossover stores) shows NO change on the shared instance's parameter group. Same value either way.
    apply_method = "pending-reboot"
  }
  parameter {
    name  = "log_min_duration_statement"
    value = tostring(var.db_log_min_duration_ms)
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
    name         = "log_autovacuum_min_duration"
    value        = "10000"
    apply_method = "pending-reboot" # as recorded in state (see rds.force_ssl above)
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

resource "aws_db_instance" "pg" {
  identifier     = local.db_id
  engine         = "postgres"
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  allocated_storage     = var.db_allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  # Databases (cms / engine / fm) and their owner roles are created by the restore (P1 rehearsal), not here.
  username                    = var.db_master_username
  manage_master_user_password = true

  db_subnet_group_name   = aws_db_subnet_group.pg.name
  vpc_security_group_ids = [aws_security_group.pg.id]
  publicly_accessible    = false
  multi_az               = var.db_multi_az
  parameter_group_name   = aws_db_parameter_group.pg16.name
  ca_cert_identifier     = "rds-ca-rsa2048-g1"

  backup_retention_period    = var.db_backup_retention_days
  backup_window              = var.db_backup_window
  maintenance_window         = var.db_maintenance_window
  copy_tags_to_snapshot      = true
  auto_minor_version_upgrade = true
  apply_immediately          = false

  # RETIRE STEP 1 (docs/runbooks/RETIRE-OLD-SHARED-STORES.md): protection off in its own apply, so the next apply can
  # delete the instance. The delete still takes a FINAL snapshot (gkoi-prod2-pg-final, below) beside the manual
  # gkoi-prod2-pg-final-split-20261218 taken before the retirement; both are kept, neither is managed here.
  deletion_protection       = false
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.db_id}-final"

  enabled_cloudwatch_logs_exports = ["postgresql", "upgrade"]

  tags = { Name = local.db_id }

  depends_on = [aws_cloudwatch_log_group.pg]
}

# =================================================================================================================
# ElastiCache Valkey (one node)
# =================================================================================================================

resource "aws_elasticache_subnet_group" "valkey" {
  name       = "gkoi-prod2-valkey"
  subnet_ids = local.net.home_private_subnet_ids
}

resource "aws_security_group" "valkey" {
  name        = "gkoi-prod2-valkey"
  description = "Valkey: 6379 from the ECS tasks only"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-valkey" }
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_tasks" {
  security_group_id            = aws_security_group.valkey.id
  description                  = "Valkey from the ECS tasks"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = local.tasks_sg
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_peers" {
  for_each          = toset(var.valkey_peer_cidrs != null ? var.valkey_peer_cidrs : values(local.net.edge_cidrs))
  security_group_id = aws_security_group.valkey.id
  description       = "Valkey from a peered VPC"
  ip_protocol       = "tcp"
  from_port         = 6379
  to_port           = 6379
  cidr_ipv4         = each.value
}

resource "aws_elasticache_parameter_group" "valkey" {
  name        = "gkoi-prod2-valkey"
  family      = var.valkey_parameter_family
  description = "GKOI prod2: noeviction (G3, REDIS_REQUIRE_NOEVICTION)"

  parameter {
    name  = "maxmemory-policy"
    value = "noeviction"
  }
}

# Printable, no '@', '"' or '/': alphanumerics only, so it also needs no escaping inside a URL.
resource "random_password" "valkey_auth" {
  length  = 64
  special = false
}

resource "aws_cloudwatch_log_group" "valkey_slow" {
  name              = "/gkoi/prod2/valkey/slow-log"
  retention_in_days = 30
}

resource "aws_elasticache_replication_group" "valkey" {
  replication_group_id = "gkoi-prod2-valkey"
  description          = "GKOI prod2 Valkey (engine + FM, separate db/prefix)"
  engine               = "valkey"
  engine_version       = var.valkey_engine_version
  node_type            = var.valkey_node_type
  port                 = 6379

  num_cache_clusters         = 1
  automatic_failover_enabled = false
  multi_az_enabled           = false

  parameter_group_name = aws_elasticache_parameter_group.valkey.name
  subnet_group_name    = aws_elasticache_subnet_group.valkey.name
  security_group_ids   = [aws_security_group.valkey.id]

  at_rest_encryption_enabled = true
  transit_encryption_enabled = true
  auth_token                 = random_password.valkey_auth.result

  snapshot_retention_limit   = 1
  snapshot_window            = "09:00-10:00"
  maintenance_window         = "tue:12:00-tue:13:00"
  auto_minor_version_upgrade = true
  apply_immediately          = false

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.valkey_slow.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }
}

resource "aws_secretsmanager_secret" "valkey" {
  name                    = "gkoi/prod2/valkey"
  description             = "Valkey auth token + TLS connection URL (rediss://). Managed by Terraform (data stack)."
  recovery_window_in_days = var.secret_recovery_days
}

resource "aws_secretsmanager_secret_version" "valkey" {
  secret_id = aws_secretsmanager_secret.valkey.id
  secret_string = jsonencode({
    auth_token = random_password.valkey_auth.result
    host       = aws_elasticache_replication_group.valkey.primary_endpoint_address
    port       = 6379
    tls        = true
    url        = "rediss://:${random_password.valkey_auth.result}@${aws_elasticache_replication_group.valkey.primary_endpoint_address}:6379"
  })
}

# =================================================================================================================
# EFS — the CMS content (uid/gid 33 = www-data)
# =================================================================================================================

resource "aws_efs_file_system" "cms" {
  creation_token   = "gkoi-prod2-cms"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = var.efs_throughput_mode
  tags             = { Name = "gkoi-prod2-cms" }
}

resource "aws_efs_backup_policy" "cms" {
  file_system_id = aws_efs_file_system.cms.id
  backup_policy {
    status = var.efs_backup ? "ENABLED" : "DISABLED"
  }
}

resource "aws_security_group" "efs" {
  name        = "gkoi-prod2-efs"
  description = "EFS: NFS from the ECS tasks only"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-efs" }
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_tasks" {
  security_group_id            = aws_security_group.efs.id
  description                  = "NFS from the ECS tasks"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = local.tasks_sg
}

resource "aws_efs_mount_target" "cms" {
  count           = length(local.net.home_private_subnet_ids)
  file_system_id  = aws_efs_file_system.cms.id
  subnet_id       = local.net.home_private_subnet_ids[count.index]
  security_groups = [aws_security_group.efs.id]
}

resource "aws_efs_access_point" "cms_content" {
  file_system_id = aws_efs_file_system.cms.id

  posix_user {
    uid = 33
    gid = 33
  }

  root_directory {
    path = "/cms-content"
    creation_info {
      owner_uid   = 33
      owner_gid   = 33
      permissions = "0755"
    }
  }

  tags = { Name = "gkoi-prod2-cms-content" }
}

# TLS only; mounts only through a mount target. (No ClientRootAccess: clients act as the access point's uid 33.)
data "aws_iam_policy_document" "efs" {
  statement {
    sid     = "MountViaTargets"
    effect  = "Allow"
    actions = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_efs_file_system.cms.arn]
    condition {
      test     = "Bool"
      variable = "elasticfilesystem:AccessedViaMountTarget"
      values   = ["true"]
    }
  }
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_efs_file_system.cms.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_efs_file_system_policy" "cms" {
  file_system_id = aws_efs_file_system.cms.id
  policy         = data.aws_iam_policy_document.efs.json
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_cms_tasks" {
  count                        = var.efs_admits_cms_sg ? 1 : 0
  security_group_id            = aws_security_group.efs.id
  description                  = "NFS from the cms product tasks"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = local.net.product_task_security_group_ids["cms"]
}

# =================================================================================================================
# Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2): each product's OWN Postgres (and Valkey for the three apps),
# created EMPTY beside the shared stores (revision 5, R5.2 Stage A); each product's own database is copied in later by
# db-restore's gkoi-prod2-db-copy-<product> (stats: the stats stack's copy task). Nothing exists until an entry of
# var.products has create = true. The shared stores above are NOT touched here; B8 removes them after the soak.
# =================================================================================================================

locals {
  # Fixed per product (D1 = A2, D3).
  product_valkey_keys = toset(["cms", "engine", "fm"])
  product_admit_default = {
    cms    = "cms"
    engine = "engine"
    fm     = "fm"
    stats  = "none" # its rules live in the stats stack (B6)
  }

  products_on   = { for k, p in var.products : k => p if p.create }
  product_admit = { for k, p in var.products : k => coalesce(p.admit, local.product_admit_default[k]) }

  # Only these groups get the alerts topic read, so a plan with no store reads nothing new.
  any_valkey_on = length(setintersection(keys(local.products_on), local.product_valkey_keys)) > 0
}

data "aws_sns_topic" "alerts" {
  count = local.any_valkey_on ? 1 : 0
  name  = var.alerts_topic_name
}

module "store" {
  source   = "../../../modules/product-store"
  for_each = local.products_on

  name       = each.key
  vpc_id     = local.net.home_vpc_id
  subnet_ids = local.net.home_private_subnet_ids

  admit_sg_ids = local.product_admit[each.key] == "none" ? [] : [local.net.product_task_security_group_ids[local.product_admit[each.key]]]

  # Created EMPTY (R5.2): the shared instance's master user name, an RDS-managed password.
  master_username       = var.db_master_username
  deletion_protection   = each.value.deletion_protection
  instance_class        = "db.t4g.small"
  allocated_storage     = each.value.allocated_storage
  max_allocated_storage = var.db_max_allocated_storage
  multi_az              = true
  engine_version        = var.db_engine_version
  log_min_duration_ms   = var.db_log_min_duration_ms
  backup_retention_days = var.db_backup_retention_days
  backup_window         = var.db_backup_window
  maintenance_window    = var.db_maintenance_window

  valkey                  = contains(local.product_valkey_keys, each.key)
  valkey_node_type        = "cache.t4g.small"
  valkey_replicas         = 1
  valkey_engine_version   = var.valkey_engine_version
  valkey_parameter_family = var.valkey_parameter_family
  # The engine store ALWAYS takes every peered edge VPC (Singapore included once enabled); it never reads
  # var.valkey_peer_cidrs, which only feeds the OLD shared SG above. The usw2 media box comes from the media stack (B7).
  valkey_peer_cidrs = each.key == "engine" ? values(local.net.edge_cidrs) : []
  # The usw2 home media box (same VPC: an SG reference), engine only (audit M1; was the media stack's B7 rule).
  valkey_peer_sg_ids     = each.key == "engine" ? compact([try(data.terraform_remote_state.media.outputs.boxes.usw2.security_group_id, null)]) : []
  notification_topic_arn = local.any_valkey_on ? data.aws_sns_topic.alerts[0].arn : null

  secret_recovery_days = var.secret_recovery_days
}
