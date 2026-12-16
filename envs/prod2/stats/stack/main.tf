# The stats stack's body: data sources, names, log groups, the EMPTY secrets, statd's buffer on its own EFS.
# network.tf = the security groups; alb.tf = the target groups, the listener rules 500–509, the ALB certificate and
# the internal :8860 listener; edge.tf = CloudFront + DNS; iam.tf = the roles; services.tf = the two services;
# bootstrap.tf = the one-off database bootstrap.

locals {
  region = "us-west-2"
  net    = var.net
  edge   = var.edge
  data   = var.data

  public_fqdn = "${var.public_host}.${var.zone_name}"
  origin_fqdn = "${var.origin_host}.${var.zone_name}"
  admin_fqdn  = "${var.admin_host}.${var.zone_name}"

  statd_port      = 8997 # matchd's push, the browser's /v1/collect, /healthz, /metrics
  statd_live_port = 8998 # GKOI Live's intake only (+ /healthz): its own listener and runtime since statd 0.5.0
  app_port        = 8860 # the app: /v1/ingest (statd only), the admin pages + API, /healthz, /readyz

  cluster_name = var.compute.cluster_name
  cluster_arn  = var.compute.cluster_arn
  subnets      = local.net.home_private_subnet_ids

  ecr_host = "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com"
  image = {
    statd     = "${var.repos["statd"].url}@${data.aws_ecr_image.statd.image_digest}"
    stats-app = "${var.repos["stats-app"].url}@${data.aws_ecr_image.app.image_digest}"
    postgres  = "${local.ecr_host}/gkoi/ci-postgres@${data.aws_ecr_image.postgres.image_digest}"
  }

  log_group = { for n in ["statd", "stats-app", "stats-db-bootstrap"] : n => "/gkoi/prod2/ecs/${n}" }
}

# --- images: each tag resolved to its digest at plan time (a missing image stops the plan, by name) --------------

data "aws_ecr_image" "statd" {
  repository_name = var.repos["statd"].name
  image_tag       = var.statd_image_tag
}

data "aws_ecr_image" "app" {
  repository_name = var.repos["stats-app"].name
  image_tag       = var.stats_app_image_tag
}

data "aws_ecr_image" "postgres" {
  repository_name = "gkoi/ci-postgres"
  image_tag       = var.postgres_image_tag
}

# --- what this stack reads but never changes -------------------------------------------------------------------

data "aws_route53_zone" "this" {
  name         = var.zone_name
  private_zone = false
}

# The existing internal ALB (edge-alb's gkoi-prod2-engine-internal): this stack adds ONE listener (:8860) to it and
# two SG rules to its SG — nothing else on it changes.
data "aws_lb" "internal" {
  name = "gkoi-prod2-engine-internal"
}

# The public ALB's subnets: statd trusts CloudFront-Viewer-Address only from a peer inside them (statd.json
# proxy_peers). The statd SG admits only the ALB's SG, so these are the ALB's nodes.
data "aws_subnet" "public" {
  for_each = toset(local.net.home_public_subnet_ids)
  id       = each.value
}

# =================================================================================================================
# Log groups (the observability stack's list does not name these)
# =================================================================================================================

resource "aws_cloudwatch_log_group" "stats" {
  for_each          = local.log_group
  name              = each.value
  retention_in_days = var.log_retention_days
}

# =================================================================================================================
# Secrets: created EMPTY (no version — no value is ever in Terraform state, as compute's). The operator puts each
# value WITHOUT a trailing newline (README "Secrets to fill"). A task whose secret is empty does not start.
# =================================================================================================================

locals {
  secret_names = concat(
    [
      "FORWARD_KEY",            # statd ↔ app (statd's forward.key_file = the app's STATS_FORWARD_KEY_FILE)
      "GKOI_LIVE_KEY_CURRENT",  # gksk_gkoilive_… built into the shipped GKOI Live build
      "GKOI_LIVE_KEY_NEXT",     # gksk_gkoilive_… for the next build (rotation)
      "ADMIN_INITIAL_PASSWORD", # STATS_ADMIN_PASSWORD (12+ characters; the first sign-in replaces it)
      "DB_PASSWORD",            # the stats_app role's password (the bootstrap sets it; the app reads it as a file)
    ],
    [for r in var.statd_regions : "MATCHD_KEY_${r}"], # 64 hex each: the SAME bytes as that region's matchd key_file
    # a new region's key, created first and filled before statd reads it (statd_regions_staged; never in statd's task)
    [for r in var.statd_regions_staged : "MATCHD_KEY_${r}"],
  )
}

resource "aws_secretsmanager_secret" "stats" {
  for_each                = toset(local.secret_names)
  name                    = "gkoi/prod2/stats/${each.value}"
  description             = "GKOI prod2 stats ${each.value} (an ECS secret). The value is put by the orchestrator, never by Terraform."
  recovery_window_in_days = 7
}

locals {
  secret_arn = { for k, s in aws_secretsmanager_secret.stats : k => s.arn }
}

# =================================================================================================================
# statd's buffer: its OWN EFS file system (not the CMS one), encrypted, private subnets, NFS from statd's SG only,
# backups OFF (the buffer is transient — the database is the record and is backed up), an access point at uid/gid
# 1000, mode 0700 (the image's user `statd`).
# =================================================================================================================

resource "aws_efs_file_system" "stats" {
  creation_token   = "gkoi-prod2-stats"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "elastic" # pay per GB moved: a ≤ 1.5 GB buffer that is near-empty in normal running
  tags             = { Name = "gkoi-prod2-stats" }
}

resource "aws_efs_backup_policy" "stats" {
  file_system_id = aws_efs_file_system.stats.id
  backup_policy {
    status = "DISABLED"
  }
}

resource "aws_efs_mount_target" "stats" {
  count           = length(local.subnets)
  file_system_id  = aws_efs_file_system.stats.id
  subnet_id       = local.subnets[count.index]
  security_groups = [aws_security_group.efs.id]
}

resource "aws_efs_access_point" "statd" {
  file_system_id = aws_efs_file_system.stats.id

  posix_user {
    uid = 1000
    gid = 1000
  }

  root_directory {
    path = "/statd"
    creation_info {
      owner_uid   = 1000
      owner_gid   = 1000
      permissions = "0700"
    }
  }

  tags = { Name = "gkoi-prod2-statd-buffer" }
}

# TLS only; mounts only through a mount target AND only through statd's access point (a mount without it — which would
# act as root at the file system's root — is refused). No ClientRootAccess.
locals {
  efs_allow_conditions = [
    { test = "Bool", variable = "elasticfilesystem:AccessedViaMountTarget", values = ["true"] },
    { test = "StringEquals", variable = "elasticfilesystem:AccessPointArn", values = [aws_efs_access_point.statd.arn] },
  ]
}

data "aws_iam_policy_document" "efs" {
  statement {
    sid     = "MountViaTargetsThroughStatdAccessPoint"
    effect  = "Allow"
    actions = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_efs_file_system.stats.arn]
    dynamic "condition" {
      for_each = local.efs_allow_conditions
      content {
        test     = condition.value.test
        variable = condition.value.variable
        values   = condition.value.values
      }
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
    resources = [aws_efs_file_system.stats.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_efs_file_system_policy" "stats" {
  file_system_id = aws_efs_file_system.stats.id
  policy         = data.aws_iam_policy_document.efs.json
}
