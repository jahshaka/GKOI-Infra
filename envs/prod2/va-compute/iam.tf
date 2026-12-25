# Roles (path /gkoi/). One EXECUTION role per app (pull its own images, write its own log groups, read exactly the
# secrets its containers reference) and one TASK role per service (what the running code may call).
# IAM is global: the suffix -use1 kept these apart from the old us-west-2 stack's roles (removed 2026-12-24).

locals {
  ecr_arn = "arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi"
  log_arn = "arn:aws:logs:${local.region}:${var.account_id}:log-group:/gkoi/prod2/ecs"

  exec_apps = {
    cms = {
      repos   = ["cms-server", "cms-nginx"]
      logs    = ["cms-server", "cms-nginx", "cms-migrate"]
      secrets = [for k in distinct(concat(values(var.cms_server_secret_env), values(var.cms_nginx_secret_env))) : local.secret_arn[k]]
    }
    engine = {
      repos   = ["engine-api", "engine-worker", "engine-edge"]
      logs    = ["engine-api", "engine-edge", "engine-worker", "engine-migrate"]
      secrets = concat([for k in distinct(values(var.engine_secret_env)) : local.secret_arn[k]], [data.aws_secretsmanager_secret.live_origin.arn])
    }
    fm = {
      repos   = ["fm-api", "fm-worker", "fm-web"]
      logs    = ["fm-api", "fm-worker", "fm-web", "fm-migrate"]
      secrets = [for k in distinct(values(var.fm_secret_env)) : local.secret_arn[k]]
    }
  }
}

data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:aws:ecs:${local.region}:${var.account_id}:*"]
    }
  }
}

# --- execution roles ---------------------------------------------------------------------------------------------

resource "aws_iam_role" "exec" {
  for_each           = local.exec_apps
  name               = "gkoi-prod2-exec-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "exec" {
  for_each = local.exec_apps

  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "EcrPullOwnRepos"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [for r in each.value.repos : "${local.ecr_arn}/${r}"]
  }
  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [for g in each.value.logs : "${local.log_arn}/${g}:*"]
  }
  statement {
    sid       = "OwnSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = each.value.secrets
  }
}

resource "aws_iam_role_policy" "exec" {
  for_each = local.exec_apps
  name     = "ecs-execution"
  role     = aws_iam_role.exec[each.key].id
  policy   = data.aws_iam_policy_document.exec[each.key].json
}

# --- task roles --------------------------------------------------------------------------------------------------

locals {
  task_roles = toset(["cms", "engine-api", "engine-worker", "fm-api", "fm-worker", "fm-web", "migrate"])

  # Rehearsal: the scratch bucket ONLY — the live recordings bucket is neither configured nor writable then.
  vod_buckets = var.rehearsal ? [local.engine_bucket] : distinct(concat([var.engine_vod_bucket], var.engine_extra_vod_buckets))
  # Rehearsal: no right on the live vod.gkoi.com distribution.
  vod_distribution_ids = var.rehearsal ? [] : var.engine_cloudfront_distribution_ids
  # 1.1.8 P7: the archive bucket's ARN (null in rehearsal mode or before data has it — the preflight refuses the latter).
  engine_archive_arn = var.rehearsal || local.vod_archive_bucket == null ? null : "arn:aws:s3:::${local.vod_archive_bucket}"

  # Before this side is the home its database is empty or a copy, and the buckets are PROD's: the engine's and the file
  # manager's roles then only list and read. (Aborting a multipart upload throws its parts away: a delete too.)
  s3_locked = local.at_home ? [] : ["s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload"]
}

resource "aws_iam_role" "task" {
  for_each           = local.task_roles
  name               = "gkoi-prod2-task-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# ECS Exec (the rehearsal's shell into a task): every task role.
data "aws_iam_policy_document" "exec_command" {
  statement {
    sid = "EcsExec"
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "exec_command" {
  for_each = local.task_roles
  name     = "ecs-exec"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.exec_command.json
}

# CMS: the content file system, through its access point only.
data "aws_iam_policy_document" "cms" {
  statement {
    sid       = "EfsContent"
    actions   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    resources = [local.data.efs_arn]
    condition {
      test     = "StringEquals"
      variable = "elasticfilesystem:AccessPointArn"
      values   = [local.data.efs_cms_content_access_point_arn]
    }
  }
}

resource "aws_iam_role_policy" "cms" {
  name   = "cms-content"
  role   = aws_iam_role.task["cms"].id
  policy = data.aws_iam_policy_document.cms.json
}

# Engine api + worker: the recordings buckets (D3: no static keys — the SDK default chain = this role), the VOD
# distribution's invalidations, and the A7 metric namespace. In rehearsal mode: the scratch bucket only, no invalidation.
data "aws_iam_policy_document" "engine" {
  statement {
    sid       = "VodBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
    resources = [for b in local.vod_buckets : "arn:aws:s3:::${b}"]
  }
  statement {
    sid = "VodObjects"
    actions = [for a in [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ] : a if !contains(local.s3_locked, a)]
    resources = [for b in local.vod_buckets : "arn:aws:s3:::${b}/*"]
  }
  # 1.1.8 P7: the private archive of deleted recordings (the worker's server-side copy in and out, its list, the erase;
  # the api's reads). Absent in rehearsal mode (no VOD_ARCHIVE_BUCKET then) and until the data stack has the bucket.
  dynamic "statement" {
    for_each = local.engine_archive_arn == null ? [] : [1]
    content {
      sid       = "VodArchiveBucket"
      actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
      resources = [local.engine_archive_arn]
    }
  }
  dynamic "statement" {
    for_each = local.engine_archive_arn == null ? [] : [1]
    content {
      sid       = "VodArchiveObjects"
      actions   = [for a in ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"] : a if !contains(local.s3_locked, a)]
      resources = ["${local.engine_archive_arn}/*"]
    }
  }
  dynamic "statement" {
    for_each = length(local.vod_distribution_ids) > 0 ? [1] : []
    content {
      sid       = "VodInvalidation"
      actions   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
      resources = [for d in local.vod_distribution_ids : "arn:aws:cloudfront::${var.account_id}:distribution/${d}"]
    }
  }
  statement {
    sid       = "Metrics"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "cloudwatch:namespace"
      values   = [var.engine_metrics_namespace]
    }
  }
}

resource "aws_iam_role_policy" "engine" {
  for_each = toset(["engine-api", "engine-worker"])
  name     = "engine-media"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.engine.json
}

# File manager api + worker: the assets bucket (presigns are signed with this role's session keys).
data "aws_iam_policy_document" "fm" {
  statement {
    sid       = "AssetsBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads", "s3:GetBucketCors"]
    resources = ["arn:aws:s3:::${var.fm_assets_bucket}"]
  }
  statement {
    sid = "AssetsObjects"
    actions = [for a in [
      "s3:GetObject",
      "s3:PutObject",
      "s3:DeleteObject",
      "s3:AbortMultipartUpload",
      "s3:ListMultipartUploadParts",
    ] : a if !contains(local.s3_locked, a)]
    resources = ["arn:aws:s3:::${var.fm_assets_bucket}/*"]
  }
}

resource "aws_iam_role_policy" "fm" {
  for_each = toset(["fm-api", "fm-worker"])
  name     = "fm-assets"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.fm.json
}

# SPEC-DOWNLOAD-SPEED-WINS-V1 B4.1: the purge of withdrawn public files. fm-api only records it in the database;
# fm-worker alone sends it, so fm-worker alone has the right.
data "aws_iam_policy_document" "fm_worker_public_cdn" {
  count = var.fm_public_cdn_distribution_id == "" ? 0 : 1
  statement {
    sid       = "PublicCdnInvalidation"
    actions   = ["cloudfront:CreateInvalidation"]
    resources = ["arn:aws:cloudfront::${var.account_id}:distribution/${var.fm_public_cdn_distribution_id}"]
  }
}

resource "aws_iam_role_policy" "fm_worker_public_cdn" {
  count  = var.fm_public_cdn_distribution_id == "" ? 0 : 1
  name   = "fm-public-cdn"
  role   = aws_iam_role.task["fm-worker"].id
  policy = data.aws_iam_policy_document.fm_worker_public_cdn[0].json
}

# SPEC-MEDIA-MULTI-SERVER-V1 §2.5: the engine worker's media scaler (MEDIA_SCALER=dry-run|on) sets the media ASGs'
# desired count and terminates a drained box with decrement — every media region (resource ARN pattern; the media
# stack names them gkoi-prod2-media-<key>). Describe* takes no resource-level permission. OFF until engine_media_scaler.
data "aws_iam_policy_document" "engine_media_scaler" {
  count = var.engine_media_scaler ? 1 : 0
  statement {
    sid       = "MediaAsgRead"
    actions   = ["autoscaling:DescribeAutoScalingGroups"]
    resources = ["*"]
  }
  statement {
    sid       = "MediaAsgScale"
    actions   = ["autoscaling:SetDesiredCapacity", "autoscaling:TerminateInstanceInAutoScalingGroup"]
    resources = ["arn:aws:autoscaling:*:${var.account_id}:autoScalingGroup:*:autoScalingGroupName/gkoi-prod2-media-*"]
  }
}

resource "aws_iam_role_policy" "engine_media_scaler" {
  count  = var.engine_media_scaler ? 1 : 0
  name   = "engine-media-scaler"
  role   = aws_iam_role.task["engine-worker"].id
  policy = data.aws_iam_policy_document.engine_media_scaler[0].json
}
