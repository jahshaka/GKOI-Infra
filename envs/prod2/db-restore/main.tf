# db-restore — the no-crossover split's one-off tasks (SPEC-PROD-NO-CROSSOVER-V1 revision 5, R5.3). Its own stack (not
# compute): it reads only the network, data and registry states, so a copy never waits on the compute preflight.
#
# Per product present in the data stack's product_db (cms, engine, fm; stats has its own in the stats stack), none
# until a store exists:
#   gkoi-prod2-db-copy-<p>        scripts/restore.sh (the library) + scripts/copy.sh, MODE = copy | trial | settings |
#                                 verify | reset | reach: the product's OWN database, OLD shared instance → its own NEW
#                                 instance (dump as the app role, restore as the NEW master, same app password).
#   gkoi-prod2-valkey-keys-engine scripts/valkey-keys.sh in the engine's own image, MODE = check | copy-keys: the two
#                                 engine keys, OLD shared Valkey db 0 → the NEW engine Valkey.
# Each with its OWN execution role (its secrets and images only; no task role: the scripts make no AWS call). Run by
# tools/gkoi-db-split through /gkoi/prod2/db-restore/run-config.
#
# REMOVED in revision 5 (old paths go): the snapshot-era prune / flush tasks, and the 2026-11 Lightsail → RDS restore
# tasks gkoi-prod2-db-restore-<app> (fetch + restore with the SHARED instance's master and --drop-first: one run could
# wipe a live database; their source, the Lightsail boxes, was retired 2026-11-17) with their roles, fetch.sh and
# tools/gkoi-db-restore. The transit bucket stays (its own removal is a separate decision: it may still hold dumps
# until they expire after transit_days).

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

  log_group = "/gkoi/prod2/ecs/db-restore"

  image = {
    postgres = "${local.repos["ci-postgres"]}@${data.aws_ecr_image.postgres.image_digest}"
  }
}

data "aws_ecr_image" "postgres" {
  repository_name = "gkoi/ci-postgres"
  image_tag       = var.postgres_image_tag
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

# =================================================================================================================
# The split's tasks (revision 5): per product, a copy task with its OWN execution role; for the engine also the Valkey
# key carry with its own role. A product appears here only once the data stack holds its store, so an apply before any
# store exists adds nothing.
# =================================================================================================================

locals {
  # product -> its app in var.apps (the database, role and password secret it carries).
  split_products = ["cms", "engine", "fm"]
  # Where each product's database lives NOW: envs/prod2/db-home.json, the same switch compute, stats and ops read (var.db_home
  # overrides it for the offline tests only). It reaches each copy task as DB_HOME and the run-config as homes; with "own"
  # the task refuses copy / trial / settings / ready / reset (audit M3): after the switch only verify, reach, fence, unfence.
  db_home       = var.db_home != null ? var.db_home : { for p in local.split_products : p => jsondecode(file("${path.module}/../db-home.json"))[p] }
  copy_products = toset([for p in local.split_products : p if contains(keys(local.data.product_db), p)])
  keys_on       = contains(keys(local.data.product_valkey), "engine")

  product_db     = local.data.product_db
  product_valkey = local.data.product_valkey
  product_sg_ids = local.net.product_task_security_group_ids

  # [shared tasks SG (reaches the OLD stores), the product's own task SG (reaches its NEW stores)]. null when network
  # has none: a precondition stops the plan.
  split_sg = { for p in local.split_products : p => lookup(local.product_sg_ids, p, null) }
  split_network = { for p in local.split_products : p => {
    subnets        = local.net.home_private_subnet_ids
    securityGroups = [local.net.ecs_tasks_security_group_id, local.split_sg[p]]
    assignPublicIp = "DISABLED"
  } }

  # The engine image, read the way compute reads it (envs/prod2/releases/<repo>.json, pinned by digest).
  release_refs = merge([
    for f in fileset("${path.module}/../releases", "*.json") : {
      for name, img in jsondecode(file("${path.module}/../releases/${f}")).images : name => img.digest
    }
  ]...)
  keys_image_digest = lookup(local.release_refs, "engine-api", null)
  keys_image_ref = (local.keys_image_digest == null ? "UNRESOLVED/gkoi/engine-api" :
  "${lookup(local.repos, "engine-api", "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com/gkoi/engine-api")}@${local.keys_image_digest}")

  # Exactly what each copy role may read: the product's NEW master and its app password. NOT the OLD master: the
  # task reaches the shared instance only as the app role (copy.sh), so it cannot write there as anyone else.
  copy_secret_arns = { for p in local.copy_products : p => compact([
    local.product_db[p].master_secret_arn,
    data.aws_secretsmanager_secret.split_app_pw[p].arn,
  ]) }
  # The key carry: the OLD shared Valkey URL secret and the engine's own; nothing else.
  keys_secret_arns = local.keys_on ? [data.aws_secretsmanager_secret.engine_redis_url[0].arn, local.product_valkey["engine"].secret_arn] : []

  # restore.sh (the library) + copy.sh, WITHOUT their comment lines: an ECS task definition may not exceed 64 KiB, and
  # the scripts with their comments are ~62 KB as JSON (the SQL inside holds no line that starts with "#").
  copy_command = join("\n", [for l in split("\n", join("\n", [file("${path.module}/scripts/restore.sh"), file("${path.module}/scripts/copy.sh")])) : l if !startswith(trimspace(l), "#")])
}

# The app password secrets' full ARNs (an ECS valueFrom needs the full ARN; var.apps holds names). Read only for the
# products present.
data "aws_secretsmanager_secret" "split_app_pw" {
  for_each = local.copy_products
  name     = var.apps[each.key].pw_secret
}

# The URL the ENGINE itself uses today (gkoi/prod2/engine/REDIS_URL, written by the orchestrator; it carries the db
# number, "/0"): the key carry's OLD side reads the same URL, so the db number is never assumed (audit N9). Once C2
# writes the new store's URL there, OLD = NEW and copy-keys refuses.
data "aws_secretsmanager_secret" "engine_redis_url" {
  count = local.keys_on ? 1 : 0
  name  = var.engine_redis_url_secret
}

resource "aws_iam_role" "split_exec" {
  for_each           = local.copy_products
  name               = "gkoi-prod2-exec-db-split-${each.key}"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
  tags               = { product = each.key }
}

resource "aws_iam_role_policy" "split_exec" {
  for_each = local.copy_products
  name     = "ecs-execution"
  role     = aws_iam_role.split_exec[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "EcrPullPostgres"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-postgres"]
      },
      { Sid = "OwnLogs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.restore.arn}:*" },
      { Sid = "OwnSecrets", Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = local.copy_secret_arns[each.key] },
    ]
  })
}

# gkoi-prod2-db-copy-<p>: scripts/restore.sh + scripts/copy.sh. MODE is given at run time (none here: a bare run does
# nothing). The dump lives on the task's own storage (volume "work") and is gone with the task.
resource "aws_ecs_task_definition" "copy" {
  for_each                 = local.copy_products
  family                   = "gkoi-prod2-db-copy-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.split_exec[each.key].arn
  container_definitions = jsonencode([{
    name       = "copy"
    image      = local.image.postgres
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [local.copy_command]
    environment = [for k, v in {
      PRODUCT    = each.key
      DB_HOME    = local.db_home[each.key]
      DB_NAME    = var.apps[each.key].db
      DB_ROLE    = var.apps[each.key].role
      PGHOST_OLD = local.data.db_endpoint
      PGPORT_OLD = tostring(local.data.db_port)
      PGHOST_NEW = local.product_db[each.key].endpoint
      PGPORT_NEW = tostring(local.product_db[each.key].port)
      PGSSLMODE  = "require"
      WORK       = "/work"
    } : { name = k, value = v }]
    secrets = [
      { name = "APP_PASSWORD", valueFrom = data.aws_secretsmanager_secret.split_app_pw[each.key].arn },
      { name = "NEW_MASTER_USER", valueFrom = "${local.product_db[each.key].master_secret_arn}:username::" },
      { name = "NEW_MASTER_PASSWORD", valueFrom = "${local.product_db[each.key].master_secret_arn}:password::" },
    ]
    mountPoints = [{ sourceVolume = "work", containerPath = "/work", readOnly = false }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.restore.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "copy-${each.key}" # streams: copy-<p>/copy/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  volume {
    name = "work" # task storage: gone with the task (the dump and the password file never outlive it)
  }

  tags = { Name = "gkoi-prod2-db-copy-${each.key}", service = "db-split", product = each.key }

  lifecycle {
    precondition {
      condition     = local.split_sg[each.key] != null
      error_message = "db-copy-${each.key}: network has no product task SG for ${each.key} (apply envs/prod2/network with SPEC-PROD-NO-CROSSOVER-V1 B1 first)."
    }
    precondition {
      condition     = local.product_db[each.key].master_secret_arn != null
      error_message = "db-copy-${each.key}: the data stack's product_db.${each.key} has no master_secret_arn (the store is created with an RDS-managed master; apply envs/prod2/data first)."
    }
    precondition {
      condition     = lower(local.product_db[each.key].endpoint) != lower(local.data.db_endpoint)
      error_message = "db-copy-${each.key}: the NEW endpoint is the OLD shared instance's; refusing."
    }
    precondition {
      condition     = contains(["shared", "own"], local.db_home[each.key])
      error_message = "db-copy-${each.key}: envs/prod2/db-home.json must say \"shared\" or \"own\" for ${each.key}."
    }
  }
}

resource "aws_iam_role" "keys_exec" {
  count              = local.keys_on ? 1 : 0
  name               = "gkoi-prod2-exec-db-split-engine-keys"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
  tags               = { product = "engine" }
}

resource "aws_iam_role_policy" "keys_exec" {
  count = local.keys_on ? 1 : 0
  name  = "ecs-execution"
  role  = aws_iam_role.keys_exec[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "EcrPullEngineApi"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/engine-api"]
      },
      { Sid = "OwnLogs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.restore.arn}:*" },
      { Sid = "ValkeyUrls", Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = local.keys_secret_arns },
    ]
  })
}

# gkoi-prod2-valkey-keys-engine: scripts/valkey-keys.sh in the engine's own image. MODE is given at run time.
resource "aws_ecs_task_definition" "keys" {
  count                    = local.keys_on ? 1 : 0
  family                   = "gkoi-prod2-valkey-keys-engine"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.keys_exec[0].arn
  container_definitions = jsonencode([{
    name        = "keys"
    image       = local.keys_image_ref
    essential   = true
    entryPoint  = ["/bin/sh", "-c"]
    command     = [file("${path.module}/scripts/valkey-keys.sh")]
    environment = [{ name = "PRODUCT", value = "engine" }]
    secrets = [
      { name = "OLD_URL", valueFrom = data.aws_secretsmanager_secret.engine_redis_url[0].arn },
      { name = "NEW_URL", valueFrom = "${local.product_valkey["engine"].secret_arn}:url::" },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.restore.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "keys-engine" # streams: keys-engine/keys/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { Name = "gkoi-prod2-valkey-keys-engine", service = "db-split", product = "engine" }

  lifecycle {
    precondition {
      condition     = local.keys_image_digest != null
      error_message = "valkey-keys-engine: no engine-api image in envs/prod2/releases/*.json."
    }
    precondition {
      condition     = local.split_sg["engine"] != null
      error_message = "valkey-keys-engine: network has no product task SG for engine (apply envs/prod2/network with SPEC-PROD-NO-CROSSOVER-V1 B1 first)."
    }
  }
}

# What tools/gkoi-db-split needs to start a task (no secret in it). networks.<family> is that task's own run-task
# network: [shared tasks SG, its product's task SG].
resource "aws_ssm_parameter" "run_config" {
  name = "/gkoi/prod2/db-restore/run-config"
  type = "String"
  value = jsonencode({
    cluster       = var.cluster_name
    log_group     = aws_cloudwatch_log_group.restore.name
    copy_families = { for k, t in aws_ecs_task_definition.copy : k => t.family }
    homes         = local.db_home
    keys_families = { for t in aws_ecs_task_definition.keys : "engine" => t.family }
    networks = merge(
      { for k, t in aws_ecs_task_definition.copy : t.family => local.split_network[k] },
      { for t in aws_ecs_task_definition.keys : t.family => local.split_network["engine"] },
    )
  })
}
