# Two read-only probes (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B11), one-off tasks in the new VPC:
#   gkoi-prod2-move-s3-probe     scripts/s3-probe.mjs: list + read one object of the two live buckets (us-west-2)
#   gkoi-prod2-move-fm-orphans   scripts/fm-orphans.mjs: what the file server's hourly sweep WOULD delete, judged by the
#                                database named at run time with DB_SIDE=old|new. It deletes nothing and has no right to.
# Both run in the file server's worker image at the PROD pin: it has Node, the S3 client and the database client.

locals {
  probe_log_group = "/gkoi/prod2/ecs/move-probes"
  probe_image     = "${local.ecr}/gkoi/fm-worker@${data.aws_ecr_image.fm_worker.image_digest}"

  probes = {
    s3-probe = {
      script = "s3-probe.mjs"
      env = {
        BUCKETS   = join(" ", [var.files_bucket, var.recordings_bucket])
        S3_REGION = local.old_region
      }
      secrets = {}
      statements = [
        { Sid = "ListBothBuckets", Effect = "Allow", Action = "s3:ListBucket", Resource = [for b in [var.files_bucket, var.recordings_bucket] : "arn:aws:s3:::${b}"] },
        { Sid = "ReadObjects", Effect = "Allow", Action = "s3:GetObject", Resource = [for b in [var.files_bucket, var.recordings_bucket] : "arn:aws:s3:::${b}/*"] },
      ]
    }
    fm-orphans = {
      script = "fm-orphans.mjs"
      env = {
        S3_BUCKET = var.files_bucket
        S3_REGION = local.old_region
        DB_NAME   = var.databases["fm"].db
        DB_ROLE   = var.databases["fm"].role
        HOST_OLD  = "${local.old.product_db["fm"].endpoint}:${local.old.product_db["fm"].port}"
        HOST_NEW  = "${local.new.product_db["fm"].endpoint}:${local.new.product_db["fm"].port}"
        PGSSLMODE = "require"
      }
      # The same role and password on both sides.
      secrets = { APP_PASSWORD = data.aws_secretsmanager_secret.app_pw["fm"].arn }
      statements = [
        { Sid = "ListTheBucket", Effect = "Allow", Action = "s3:ListBucket", Resource = ["arn:aws:s3:::${var.files_bucket}"] },
        { Sid = "SeeUploadsInProgress", Effect = "Allow", Action = "s3:ListMultipartUploadParts", Resource = ["arn:aws:s3:::${var.files_bucket}/*"] },
      ]
    }
  }
}

# A missing replica stops the plan here, not the task.
data "aws_ecr_image" "fm_worker" {
  repository_name = "gkoi/fm-worker"
  image_digest    = jsondecode(file("${path.module}/../releases/filemanager.json")).images["fm-worker"].digest
}

resource "aws_cloudwatch_log_group" "probes" {
  name              = local.probe_log_group
  retention_in_days = 30
}

# --- the network path: HTTPS out (the buckets are in us-west-2, so through the NAT), the file server's two databases ---

resource "aws_security_group" "probes" {
  name        = "gkoi-prod2-move-probes"
  description = "TEMPORARY (va-move): the read-only probes. HTTPS and Postgres out; nothing in."
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-move-probes" }
}

resource "aws_vpc_security_group_egress_rule" "probes" {
  for_each = {
    https        = { port = 443, cidr = "0.0.0.0/0" }
    old-postgres = { port = 5432, cidr = local.old_cidr }
    new-postgres = { port = 5432, cidr = local.new_cidr }
  }
  security_group_id = aws_security_group.probes.id
  description       = "TEMPORARY (va-move): ${each.key}"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

# The OLD database already admits the new private subnets (db.tf).
resource "aws_vpc_security_group_ingress_rule" "probes_new_fm_pg" {
  security_group_id            = local.new.product_db["fm"].security_group_id
  description                  = "TEMPORARY (va-move): Postgres from the orphan count"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.probes.id
}

# --- roles ---

resource "aws_iam_role" "probe_exec" {
  for_each           = local.probes
  name               = "gkoi-prod2-exec-move-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_ecs_tasks
}

resource "aws_iam_role_policy" "probe_exec" {
  for_each = local.probes
  name     = "ecs-execution"
  role     = aws_iam_role.probe_exec[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      { Sid = "EcrAuth", Effect = "Allow", Action = ["ecr:GetAuthorizationToken"], Resource = ["*"] },
      {
        Sid      = "EcrPull"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/fm-worker"]
      },
      {
        Sid      = "OwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = ["arn:aws:logs:${local.region}:${var.account_id}:log-group:${local.probe_log_group}:*"]
      },
      ], [for arn in values(each.value.secrets) :
      { Sid = "OwnSecret", Effect = "Allow", Action = ["secretsmanager:GetSecretValue"], Resource = [arn] }
    ])
  })
}

resource "aws_iam_role" "probe_task" {
  for_each           = local.probes
  name               = "gkoi-prod2-task-move-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_ecs_tasks
}

resource "aws_iam_role_policy" "probe_task" {
  for_each = local.probes
  name     = "read-only"
  role     = aws_iam_role.probe_task[each.key].id
  policy   = jsonencode({ Version = "2012-10-17", Statement = each.value.statements })
}

# --- tasks ---

resource "aws_ecs_task_definition" "probe" {
  for_each                 = local.probes
  family                   = "gkoi-prod2-move-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  # Written out from the names, so that a run of the db tests (which mock no ARN of these) is still valid.
  execution_role_arn = "arn:aws:iam::${var.account_id}:role/gkoi/${aws_iam_role.probe_exec[each.key].name}"
  task_role_arn      = "arn:aws:iam::${var.account_id}:role/gkoi/${aws_iam_role.probe_task[each.key].name}"
  container_definitions = jsonencode([{
    name        = "probe"
    image       = local.probe_image
    essential   = true
    entryPoint  = ["node", "--input-type=module", "-e"] # package names resolve from the image's /app
    command     = [file("${path.module}/scripts/${each.value.script}")]
    environment = [for k, v in each.value.env : { name = k, value = v }]
    secrets     = [for k, v in each.value.secrets : { name = k, valueFrom = v }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.probes.name
        awslogs-region        = local.region
        awslogs-stream-prefix = each.key # streams: <probe>/probe/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }
}
