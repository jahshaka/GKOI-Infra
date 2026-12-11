# db-restore — the prod → RDS database move (P1 rehearsal, P3 engine + FM, P4 CMS). Its own stack (not compute):
# the compute plan stops in its preflight until every service image is released, and a restore must not wait on that.
#
#   tools/gkoi-db-dump <app>                 prod box → pg_dump -Fc → this box → s3://<transit>/<app>/<stamp>/<db>.dump
#   tools/gkoi-db-restore <app> <s3 key>     ecs run-task gkoi-prod2-db-restore-<app>: fetch (aws-cli) → restore (psql)
#
# One task definition per app, each with its OWN task role: that app's prefix in the transit bucket and that app's
# password secret only (an env override cannot reach another app). The RDS master (the RDS-managed secret) reaches only
# the restore container, through the shared execution role. Scripts: scripts/fetch.sh, scripts/restore.sh (inlined).
#
# The no-crossover split's one-off tasks (SPEC-PROD-NO-CROSSOVER-V1 B5b), one per product present in the data stack's
# product_db / product_valkey (none until a store exists): gkoi-prod2-db-prune-<p> (scripts/prune.sh) and
# gkoi-prod2-valkey-flush-<p> (scripts/valkey-flush.sh), each product with its OWN execution role. Still no compute
# state: product SGs come from network (B1), stores from data (B2), the app images from envs/prod2/releases/*.json.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/data/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "registry" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/registry/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  region = "us-west-2"
  net    = data.terraform_remote_state.network.outputs
  data   = data.terraform_remote_state.data.outputs
  repos  = data.terraform_remote_state.registry.outputs.repositories

  log_group  = "/gkoi/prod2/ecs/db-restore"
  master_arn = local.data.db_master_secret_arn

  # Secrets Manager appends "-" + 6 random characters to a secret's ARN.
  pw_secret_arn = { for app, a in var.apps : app => "arn:aws:secretsmanager:${local.region}:${var.account_id}:secret:${a.pw_secret}-??????" }

  image = {
    postgres = "${local.repos["ci-postgres"]}@${data.aws_ecr_image.postgres.image_digest}"
    aws_cli  = "${local.repos["ci-aws-cli"]}@${data.aws_ecr_image.aws_cli.image_digest}"
  }
}

data "aws_ecr_image" "postgres" {
  repository_name = "gkoi/ci-postgres"
  image_tag       = var.postgres_image_tag
}

data "aws_ecr_image" "aws_cli" {
  repository_name = "gkoi/ci-aws-cli"
  image_tag       = var.awscli_image_tag
}

# =================================================================================================================
# The transit bucket: private, SSE-S3, TLS only, objects expire after transit_days.
# =================================================================================================================

resource "aws_s3_bucket" "transit" {
  bucket = var.transit_bucket
}

resource "aws_s3_bucket_public_access_block" "transit" {
  bucket                  = aws_s3_bucket.transit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    id     = "expire-dumps"
    status = "Enabled"
    filter {}
    expiration {
      days = var.transit_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "transit" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.transit.arn, "${aws_s3_bucket.transit.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "transit" {
  bucket     = aws_s3_bucket.transit.id
  policy     = data.aws_iam_policy_document.transit.json
  depends_on = [aws_s3_bucket_public_access_block.transit]
}

resource "aws_cloudwatch_log_group" "restore" {
  name              = local.log_group
  retention_in_days = 30
}

# =================================================================================================================
# Roles (/gkoi/)
# =================================================================================================================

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

# Execution: pull the two mirrors, write the log group, inject the RDS master user/password into "restore".
resource "aws_iam_role" "exec" {
  name               = "gkoi-prod2-exec-db-restore"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "exec" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "EcrPullMirrors"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-postgres", "arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-aws-cli"]
  }
  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.restore.arn}:*"]
  }
  statement {
    sid       = "RdsMasterSecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [local.master_arn]
  }
}

resource "aws_iam_role_policy" "exec" {
  name   = "ecs-execution"
  role   = aws_iam_role.exec.id
  policy = data.aws_iam_policy_document.exec.json
}

# Task, one per app: its dump prefix (read) and its password secret (read; write only with allow_generate_password).
resource "aws_iam_role" "task" {
  for_each           = var.apps
  name               = "gkoi-prod2-task-db-restore-${each.key}"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "task" {
  for_each = var.apps

  statement {
    sid       = "ListOwnPrefix"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.transit.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${each.key}/*"]
    }
  }
  statement {
    sid       = "ReadOwnDumps"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.transit.arn}/${each.key}/*"]
  }
  statement {
    sid       = "ReadOwnPassword"
    actions   = ["secretsmanager:DescribeSecret", "secretsmanager:GetSecretValue"]
    resources = [local.pw_secret_arn[each.key]]
  }
  dynamic "statement" {
    for_each = var.allow_generate_password ? [1] : []
    content {
      sid       = "FillOwnPassword"
      actions   = ["secretsmanager:PutSecretValue"]
      resources = [local.pw_secret_arn[each.key]]
    }
  }
  dynamic "statement" {
    for_each = var.allow_generate_password ? [1] : []
    content {
      sid       = "RandomPassword"
      actions   = ["secretsmanager:GetRandomPassword"]
      resources = ["*"]
    }
  }
}

resource "aws_iam_role_policy" "task" {
  for_each = var.apps
  name     = "db-restore"
  role     = aws_iam_role.task[each.key].id
  policy   = data.aws_iam_policy_document.task[each.key].json
}

# =================================================================================================================
# Task definitions gkoi-prod2-db-restore-<app>: fetch (one shot, must exit 0) → restore (essential: its exit = the task's)
# =================================================================================================================

locals {
  awslogs = { for app in keys(var.apps) : app => {
    logDriver = "awslogs"
    options = {
      awslogs-group         = aws_cloudwatch_log_group.restore.name
      awslogs-region        = local.region
      awslogs-stream-prefix = app # streams: <app>/<container>/<task id>
    }
  } }

  containers = { for app, a in var.apps : app => [
    {
      name             = "fetch"
      image            = local.image.aws_cli
      essential        = false
      entryPoint       = ["/bin/bash", "-c"]
      command          = [file("${path.module}/scripts/fetch.sh")]
      environment      = [for k, v in { APP = app, BUCKET = aws_s3_bucket.transit.id, PW_SECRET_ID = a.pw_secret, GENERATE_PASSWORD = "0", WORK = "/work" } : { name = k, value = v }]
      mountPoints      = [{ sourceVolume = "work", containerPath = "/work", readOnly = false }]
      logConfiguration = local.awslogs[app]
    },
    {
      name       = "restore"
      image      = local.image.postgres
      essential  = true
      entryPoint = ["/bin/sh", "-c"]
      command    = [file("${path.module}/scripts/restore.sh")]
      dependsOn  = [{ containerName = "fetch", condition = "SUCCESS" }]
      environment = [for k, v in {
        DB_NAME       = a.db
        DB_ROLE       = a.role
        PGHOST        = local.data.db_endpoint
        PGPORT        = tostring(local.data.db_port)
        PGSSLMODE     = "require"
        DB_LC_COLLATE = var.db_lc_collate
        DB_LC_CTYPE   = var.db_lc_ctype
        WORK          = "/work"
      } : { name = k, value = v }]
      secrets = [
        { name = "PGUSER", valueFrom = "${local.master_arn}:username::" },
        { name = "PGPASSWORD", valueFrom = "${local.master_arn}:password::" },
      ]
      mountPoints      = [{ sourceVolume = "work", containerPath = "/work", readOnly = false }]
      logConfiguration = local.awslogs[app]
    },
  ] }
}

resource "aws_ecs_task_definition" "restore" {
  for_each                 = var.apps
  family                   = "gkoi-prod2-db-restore-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.exec.arn
  task_role_arn            = aws_iam_role.task[each.key].arn
  container_definitions    = jsonencode(local.containers[each.key])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  volume {
    name = "work" # task storage: gone with the task (the dump and the password file never outlive it)
  }

  tags = { Name = "gkoi-prod2-db-restore-${each.key}", service = "db-restore" }
}

# =================================================================================================================
# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B5b): per product, a prune task (its new Postgres), a flush task
# (its new Valkey) and its OWN execution role. A product appears here only once the data stack holds its store, so
# an apply before any store exists adds nothing. stats is not here: its prune task lives in the stats stack (B6).
# =================================================================================================================

locals {
  # product -> the app whose database, role, password and image it carries (trial = the rehearsal copy of fm).
  split_app    = { cms = "cms", engine = "engine", fm = "fm", trial = "fm" }
  split_own_db = { cms = 2, engine = 0, fm = 1, trial = 1 }
  # app -> its OWN image for the flush (ioredis resolves from that image's WORKDIR).
  split_image_name = { cms = "cms-server", engine = "engine-api", fm = "fm-api" }

  product_db     = local.data.product_db
  product_valkey = local.data.product_valkey
  product_sg_ids = local.net.product_task_security_group_ids

  prune_products = toset([for p in keys(local.split_app) : p if contains(keys(local.product_db), p)])
  flush_products = toset([for p in local.prune_products : p if contains(keys(local.product_valkey), p)])
  split_apps     = toset([for p in local.prune_products : local.split_app[p]])

  # [shared tasks SG, the product's own task SG] (trial: fm's). null when network has none: a precondition stops the plan.
  split_sg = { for p in local.prune_products : p => lookup(local.product_sg_ids, local.split_app[p], null) }
  split_network = { for p in local.prune_products : p => {
    subnets        = local.net.home_private_subnet_ids
    securityGroups = [local.net.ecs_tasks_security_group_id, local.split_sg[p]]
    assignPublicIp = "DISABLED"
  } }

  # The app images, read the way compute reads them (envs/prod2/releases/<repo>.json, pinned by digest).
  release_refs = merge([
    for f in fileset("${path.module}/../releases", "*.json") : {
      for name, img in jsondecode(file("${path.module}/../releases/${f}")).images : name => img.digest
    }
  ]...)
  flush_image = { for p in local.flush_products : p => {
    name   = local.split_image_name[local.split_app[p]]
    digest = lookup(local.release_refs, local.split_image_name[local.split_app[p]], null)
  } }
  flush_image_ref = { for p, i in local.flush_image : p => (
    i.digest == null ? "UNRESOLVED/gkoi/${i.name}" :
    "${lookup(local.repos, i.name, "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com/gkoi/${i.name}")}@${i.digest}"
  ) }

  # Exactly what each product's execution role may read: the old master, its own new master (once RDS manages it), its
  # app password, and (with a flush task) the old shared Valkey secret and its own. Nothing of another product.
  split_secret_arns = { for p in local.prune_products : p => compact([
    local.master_arn,
    local.product_db[p].master_secret_arn,
    data.aws_secretsmanager_secret.split_app_pw[local.split_app[p]].arn,
    contains(local.flush_products, p) ? local.data.valkey_secret_arn : null,
    contains(local.flush_products, p) ? local.product_valkey[p].secret_arn : null,
  ]) }
  split_pull_repos = { for p in local.prune_products : p => concat(
    ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-postgres"],
    contains(local.flush_products, p) ? ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/${local.flush_image[p].name}"] : [],
  ) }
}

# The app password secrets' full ARNs (an ECS valueFrom needs the full ARN; var.apps holds names). Read only for the
# apps a present product needs.
data "aws_secretsmanager_secret" "split_app_pw" {
  for_each = local.split_apps
  name     = var.apps[each.key].pw_secret
}

resource "aws_iam_role" "split_exec" {
  for_each           = local.prune_products
  name               = "gkoi-prod2-exec-db-split-${each.key}"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
  tags               = { product = each.key }
}

resource "aws_iam_role_policy" "split_exec" {
  for_each = local.prune_products
  name     = "ecs-execution"
  role     = aws_iam_role.split_exec[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "EcrPullOwnImages"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = local.split_pull_repos[each.key]
      },
      { Sid = "OwnLogs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.restore.arn}:*" },
      { Sid = "OwnSecrets", Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = local.split_secret_arns[each.key] },
    ]
  })
}

# gkoi-prod2-db-prune-<p>: scripts/prune.sh. MODE is given at run time (none here: a bare run does nothing).
resource "aws_ecs_task_definition" "prune" {
  for_each                 = local.prune_products
  family                   = "gkoi-prod2-db-prune-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.split_exec[each.key].arn
  container_definitions = jsonencode([{
    name       = "prune"
    image      = local.image.postgres
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [file("${path.module}/scripts/prune.sh")]
    environment = [for k, v in {
      PRODUCT    = each.key
      PGHOST_OLD = local.data.db_endpoint
      PGPORT_OLD = tostring(local.data.db_port)
      PGHOST_NEW = local.product_db[each.key].endpoint
      PGPORT     = tostring(local.product_db[each.key].port)
      PGSSLMODE  = "require"
      KEEP_DB    = var.apps[local.split_app[each.key]].db
      KEEP_ROLE  = var.apps[local.split_app[each.key]].role
    } : { name = k, value = v }]
    secrets = concat(
      [
        { name = "OLD_MASTER_USER", valueFrom = "${local.master_arn}:username::" },
        { name = "OLD_MASTER_PASSWORD", valueFrom = "${local.master_arn}:password::" },
      ],
      local.product_db[each.key].master_secret_arn == null ? [] : [
        { name = "NEW_MASTER_USER", valueFrom = "${local.product_db[each.key].master_secret_arn}:username::" },
        { name = "NEW_MASTER_PASSWORD", valueFrom = "${local.product_db[each.key].master_secret_arn}:password::" },
      ],
      [{ name = "APP_PASSWORD", valueFrom = data.aws_secretsmanager_secret.split_app_pw[local.split_app[each.key]].arn }],
    )
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.restore.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "prune-${each.key}" # streams: prune-<p>/prune/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { Name = "gkoi-prod2-db-prune-${each.key}", service = "db-split", product = each.key }

  lifecycle {
    precondition {
      condition     = local.split_sg[each.key] != null
      error_message = "db-prune-${each.key}: network has no product task SG for ${local.split_app[each.key]} (apply envs/prod2/network with SPEC-PROD-NO-CROSSOVER-V1 B1 first)."
    }
  }
}

# gkoi-prod2-valkey-flush-<p>: scripts/valkey-flush.sh in the product's own app image. MODE is given at run time.
resource "aws_ecs_task_definition" "flush" {
  for_each                 = local.flush_products
  family                   = "gkoi-prod2-valkey-flush-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.split_exec[each.key].arn
  container_definitions = jsonencode([{
    name       = "flush"
    image      = local.flush_image_ref[each.key]
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [file("${path.module}/scripts/valkey-flush.sh")]
    environment = [for k, v in {
      PRODUCT = each.key
      OWN_DB  = tostring(local.split_own_db[each.key])
    } : { name = k, value = v }]
    secrets = [
      { name = "OLD_URL", valueFrom = "${local.data.valkey_secret_arn}:url::" },
      { name = "NEW_URL", valueFrom = "${local.product_valkey[each.key].secret_arn}:url::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.restore.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "flush-${each.key}" # streams: flush-<p>/flush/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { Name = "gkoi-prod2-valkey-flush-${each.key}", service = "db-split", product = each.key }

  lifecycle {
    precondition {
      condition     = local.flush_image[each.key].digest != null
      error_message = "valkey-flush-${each.key}: no ${local.flush_image[each.key].name} image in envs/prod2/releases/*.json."
    }
    precondition {
      condition     = local.split_sg[each.key] != null
      error_message = "valkey-flush-${each.key}: network has no product task SG for ${local.split_app[each.key]} (apply envs/prod2/network with SPEC-PROD-NO-CROSSOVER-V1 B1 first)."
    }
  }
}

# What tools/gkoi-db-restore (and the split runs) need to start a task (no secret in it). networks.<family> is that
# task's own run-task network (B5b): the restore families keep the shared tasks SG until B8; a prune / flush family
# gets [shared tasks SG, its product's task SG]. The single top-level subnets / securityGroups pair is removed (rule 10).
resource "aws_ssm_parameter" "run_config" {
  name = "/gkoi/prod2/db-restore/run-config"
  type = "String"
  value = jsonencode({
    cluster        = var.cluster_name
    bucket         = aws_s3_bucket.transit.id
    log_group      = aws_cloudwatch_log_group.restore.name
    families       = { for k, t in aws_ecs_task_definition.restore : k => t.family }
    prune_families = { for k, t in aws_ecs_task_definition.prune : k => t.family }
    flush_families = { for k, t in aws_ecs_task_definition.flush : k => t.family }
    networks = merge(
      { for k, t in aws_ecs_task_definition.restore : t.family => {
        subnets        = local.net.home_private_subnet_ids
        securityGroups = [local.net.ecs_tasks_security_group_id]
        assignPublicIp = "DISABLED"
      } },
      { for k, t in aws_ecs_task_definition.prune : t.family => local.split_network[k] },
      { for k, t in aws_ecs_task_definition.flush : t.family => local.split_network[k] },
    )
  })
}
