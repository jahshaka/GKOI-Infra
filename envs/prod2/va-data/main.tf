# va-data — the control plane's stores in us-east-1 (GKOIBuilder SPEC-PROD-MOVE-TO-VIRGINIA-V3 B4). Copied from
# envs/prod2/data without its buckets (they stay in us-west-2) and the retired shared stores' log groups: each product's
# OWN Postgres 16 and Valkey (modules/product-store; stats has no Valkey) and the CMS content disk. The stats disk is in
# stats-efs.tf. The names are those of us-west-2: they are regional.
#
# Everything is created EMPTY (the move's copy tasks filled it on 2026-12-23). While envs/prod2/control-home.json says usw2
# the stack can be destroyed (no deletion protection, secrets deleted at once); at use1 it is protected.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-network/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  net = data.terraform_remote_state.network.outputs

  # Where the control plane lives: envs/prod2/control-home.json, unless the variable is set (tests).
  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home
  is_home      = local.control_home == "use1"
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
  description = "EFS: NFS from the cms product tasks only"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-efs" }

  lifecycle {
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home is usw2 or use1 (any other value would leave the live stores unprotected)."
    }
  }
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

# The disk's only rule. The shared ECS task SG (every product carries it) is NOT admitted, unlike in us-west-2.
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
# created EMPTY. Nothing exists until an entry of var.products has create = true.
# =================================================================================================================

locals {
  # Fixed per product (D1 = A2, D3).
  product_valkey_keys = toset(["cms", "engine", "fm"])
  product_admit_default = {
    cms    = "cms"
    engine = "engine"
    fm     = "fm"
    stats  = "none" # its rules live in the va-stats stack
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

  # Created EMPTY: the master user name the us-west-2 instances have, an RDS-managed password.
  master_username       = var.db_master_username
  deletion_protection   = local.is_home && each.value.deletion_protection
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
  # The engine store takes all FIVE media VPCs by CIDR (the boxes' REDIS_URL is the engine's). No box lives in this VPC,
  # so no security-group reference to a box: us-west-2's comes in by its CIDR like the others.
  valkey_peer_cidrs      = each.key == "engine" ? values(local.net.edge_cidrs) : []
  valkey_peer_sg_ids     = []
  notification_topic_arn = local.any_valkey_on ? data.aws_sns_topic.alerts[0].arn : null

  secret_recovery_days = local.is_home ? var.secret_recovery_days : 0
}
