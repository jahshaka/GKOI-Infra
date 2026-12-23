# Stage 1 — data: EFS for the CMS content and each product's OWN stores (SPEC-PROD-NO-CROSSOVER-V1: RDS PostgreSQL 16
# per product, Valkey for cms / engine / fm; modules/product-store), plus two buckets.
#
# The OLD SHARED stores — RDS gkoi-prod2-pg and ElastiCache gkoi-prod2-valkey, with their subnet / parameter groups,
# SGs and rules (the Singapore peer rule included), the gkoi/prod2/valkey secret and var.valkey_peer_cidrs — were
# retired on 2026-12-18 (docs/runbooks/RETIRE-OLD-SHARED-STORES.md). Their final snapshots are kept outside Terraform:
# gkoi-prod2-pg-final-split-20261218 (manual, before the retirement) + gkoi-prod2-pg-final (taken by the delete), and
# ElastiCache gkoi-prod2-valkey-final-split-20261218. Only their three log groups stay below, until their 30-day
# retention has run out (remove on or after 2027-01-17).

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

  # Where the control plane lives: envs/prod2/control-home.json, unless the variable is set (tests). At use1 (the move to
  # Virginia, SPEC-PROD-MOVE-TO-VIRGINIA-V3 rule 5d) this disk is the OLD copy and admits no task.
  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home
}

# =================================================================================================================
# The retired shared stores' log groups, kept until their retention has run out (remove on or after 2027-01-17).
# =================================================================================================================

resource "aws_cloudwatch_log_group" "pg" {
  for_each          = toset(["postgresql", "upgrade"])
  name              = "/aws/rds/instance/gkoi-prod2-pg/${each.key}"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "valkey_slow" {
  name              = "/gkoi/prod2/valkey/slow-log"
  retention_in_days = 30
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

  lifecycle {
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home is usw2 or use1 (any other value would drop the disk's NFS rule)."
    }
  }
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_tasks" {
  count                        = local.control_home == "usw2" ? 1 : 0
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
  count                        = var.efs_admits_cms_sg && local.control_home == "usw2" ? 1 : 0
  security_group_id            = aws_security_group.efs.id
  description                  = "NFS from the cms product tasks"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = local.net.product_task_security_group_ids["cms"]
}

# =================================================================================================================
# Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2): each product's OWN Postgres (and Valkey for the three apps),
# created EMPTY (revision 5, R5.2 Stage A) and filled by the one-time copy of 2026-12-17 (its tasks were retired with
# the shared stores on 2026-12-18). Nothing exists until an entry of var.products has create = true.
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

  # Created EMPTY (R5.2): the master user name the shared instance had, an RDS-managed password.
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
  # The engine store ALWAYS takes every peered edge VPC (Singapore included): the media boxes' REDIS_URL is the engine's.
  valkey_peer_cidrs = each.key == "engine" ? values(local.net.edge_cidrs) : []
  # The usw2 home media box (same VPC: an SG reference), engine only (audit M1; was the media stack's B7 rule).
  valkey_peer_sg_ids     = each.key == "engine" ? compact([try(data.terraform_remote_state.media.outputs.boxes.usw2.security_group_id, null)]) : []
  notification_topic_arn = local.any_valkey_on ? data.aws_sns_topic.alerts[0].arn : null

  secret_recovery_days = var.secret_recovery_days
}
