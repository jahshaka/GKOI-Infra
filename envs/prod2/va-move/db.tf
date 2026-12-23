# The database and Valkey tasks (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10), run one at a time by tools/gkoi-move-db:
#   gkoi-prod2-move-db-<cms|engine|fm|stats>   scripts/restore.sh + scripts/copy.sh: the product's database, OLD → NEW
#   gkoi-prod2-move-valkey-<cms|engine|fm>     scripts/valkey-keys.sh: the engine's one key; empty a NEW store
# One product = its own security group and its own execution roles, which read only that product's secrets. No task role:
# the scripts make no AWS call. MODE comes at run time: a bare run does nothing.

locals {
  products        = toset(keys(var.databases))
  valkey_products = toset(["cms", "engine", "fm"]) # stats has no Valkey

  log_group = "/gkoi/prod2/ecs/move-db"

  # Without the comment lines: an ECS task definition may not exceed 64 KiB (no line of the SQL inside starts with "#").
  copy_command = join("\n", [
    for l in split("\n", join("\n", [file("${path.module}/scripts/restore.sh"), file("${path.module}/scripts/copy.sh")])) : l
    if !startswith(trimspace(l), "#")
  ])
  valkey_command = join("\n", [for l in split("\n", file("${path.module}/scripts/valkey-keys.sh")) : l if !startswith(trimspace(l), "#")])

  # The engine image is the pinned release, by digest.
  engine_api_digest = jsondecode(file("${path.module}/../releases/mikaido.json")).images["engine-api"].digest

  # Exactly what each role may read. NOT the OLD master: OLD is reached as the app role only.
  copy_secrets = { for p in local.products : p => [data.aws_secretsmanager_secret.app_pw[p].arn, local.new.product_db[p].master_secret_arn] }
  valkey_secrets = { for p in local.valkey_products : p => concat(
    [local.new.product_valkey[p].secret_arn],
    p == "engine" ? [data.aws_secretsmanager_secret.engine_old_url.arn] : [],
  ) }
}

data "aws_ecr_image" "postgres" {
  repository_name = "gkoi/ci-postgres"
  image_tag       = var.postgres_image_tag
}

# A missing replica stops the plan here, not the task.
data "aws_ecr_image" "engine_api" {
  repository_name = "gkoi/engine-api"
  image_digest    = local.engine_api_digest
}

# The us-east-1 copies, by name (va-secrets makes them).
data "aws_secretsmanager_secret" "app_pw" {
  for_each = var.databases
  name     = each.value.pw_secret
}

data "aws_secretsmanager_secret" "engine_old_url" {
  name = var.engine_old_redis_url_secret
}

resource "aws_cloudwatch_log_group" "db" {
  name              = local.log_group
  retention_in_days = 30
}

# =================================================================================================================
# The network path. The product task groups stay closed to the outside until the switch, so each product gets a group of
# its own here: out to the two sides' stores and to HTTPS inside us-east-1, nothing in.
# =================================================================================================================

resource "aws_security_group" "db" {
  for_each    = local.products
  name        = "gkoi-prod2-move-db-${each.key}"
  description = "TEMPORARY: the ${each.key} copy tasks. Out to the old and new stores; nothing in."
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-move-db-${each.key}" }
}

locals {
  old_cidr = local.net.edge_cidrs["usw2"] # the old home's VPC
  new_cidr = local.net.home_cidr

  # "<product> <what>" → one egress rule.
  db_egress = merge(
    { for p in local.products : "${p} old-postgres" => { product = p, port = 5432, cidr = local.old_cidr } },
    { for p in local.products : "${p} new-postgres" => { product = p, port = 5432, cidr = local.new_cidr } },
    { for p in local.products : "${p} https" => { product = p, port = 443, cidr = local.new_cidr } },
    { for p in local.valkey_products : "${p} new-valkey" => { product = p, port = 6379, cidr = local.new_cidr } },
    { "engine old-valkey" = { product = "engine", port = 6379, cidr = local.old_cidr } },
  )
}

resource "aws_vpc_security_group_egress_rule" "db" {
  for_each          = local.db_egress
  security_group_id = aws_security_group.db[each.value.product].id
  description       = "TEMPORARY: ${each.key}"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

resource "aws_vpc_security_group_egress_rule" "db_s3" {
  for_each          = local.products
  security_group_id = aws_security_group.db[each.key].id
  description       = "TEMPORARY: ${each.key} S3 in us-east-1 (image layers)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.s3.id
}

# --- in: the NEW stores admit their own product's copy group ---

resource "aws_vpc_security_group_ingress_rule" "new_pg" {
  for_each                     = local.products
  security_group_id            = local.new.product_db[each.key].security_group_id
  description                  = "TEMPORARY (va-move): Postgres from the ${each.key} copy tasks"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.db[each.key].id
}

resource "aws_vpc_security_group_ingress_rule" "new_valkey" {
  for_each                     = local.valkey_products
  security_group_id            = local.new.product_valkey[each.key].security_group_id
  description                  = "TEMPORARY (va-move): Valkey from the ${each.key} copy tasks"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = aws_security_group.db[each.key].id
}

# --- in: the OLD stores (us-west-2) admit the new private subnets. A group cannot be named across regions, so any task in
# those subnets gets a TCP answer from them; the password decides, and each task holds only its own product's. ---

locals {
  old_store_sgs = merge(
    { for p in local.products : "pg-${p}" => { sg = local.old.product_db[p].security_group_id, port = 5432 } },
    { "valkey-engine" = { sg = local.old.product_valkey["engine"].security_group_id, port = 6379 } },
  )
  old_ingress = merge([for name, s in local.old_store_sgs : {
    for cidr in local.net.home_private_cidrs : "${name} ${cidr}" => { sg = s.sg, port = s.port, cidr = cidr }
  }]...)
}

resource "aws_vpc_security_group_ingress_rule" "old" {
  provider          = aws.usw2
  for_each          = local.old_ingress
  security_group_id = each.value.sg
  description       = "TEMPORARY (va-move): the copy tasks in us-east-1"
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  cidr_ipv4         = each.value.cidr
}

# =================================================================================================================
# Roles (/gkoi/; global names, so with -use1)
# =================================================================================================================

locals {
  # "db-<p>" / "valkey-<p>" → the image it pulls and the secrets it reads.
  exec = merge(
    { for p in local.products : "db-${p}" => { product = p, repo = "gkoi/ci-postgres", secrets = local.copy_secrets[p] } },
    { for p in local.valkey_products : "valkey-${p}" => { product = p, repo = "gkoi/engine-api", secrets = local.valkey_secrets[p] } },
  )
}

resource "aws_iam_role" "db_exec" {
  for_each           = local.exec
  name               = "gkoi-prod2-exec-move-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_ecs_tasks
  tags               = { product = each.value.product }
}

resource "aws_iam_role_policy" "db_exec" {
  for_each = local.exec
  name     = "ecs-execution"
  role     = aws_iam_role.db_exec[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "EcrPull"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = "arn:aws:ecr:${local.region}:${var.account_id}:repository/${each.value.repo}"
      },
      {
        Sid      = "OwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${local.region}:${var.account_id}:log-group:${local.log_group}:*"
      },
      { Sid = "OwnSecrets", Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = each.value.secrets },
    ]
  })
}

# =================================================================================================================
# The tasks
# =================================================================================================================

resource "aws_ecs_task_definition" "copy" {
  for_each                 = local.products
  family                   = "gkoi-prod2-move-db-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.db_exec["db-${each.key}"].arn
  container_definitions = jsonencode([{
    name       = "copy"
    image      = "${local.ecr}/gkoi/ci-postgres@${data.aws_ecr_image.postgres.image_digest}"
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [local.copy_command]
    environment = [for k, v in {
      PRODUCT      = each.key
      CONTROL_HOME = local.control_home
      DB_NAME      = var.databases[each.key].db
      DB_ROLE      = var.databases[each.key].role
      PGHOST_OLD   = local.old.product_db[each.key].endpoint
      PGPORT_OLD   = tostring(local.old.product_db[each.key].port)
      PGHOST_NEW   = local.new.product_db[each.key].endpoint
      PGPORT_NEW   = tostring(local.new.product_db[each.key].port)
      PGSSLMODE    = "require"
      WORK         = "/work"
    } : { name = k, value = v }]
    secrets = [
      { name = "APP_PASSWORD", valueFrom = data.aws_secretsmanager_secret.app_pw[each.key].arn },
      { name = "NEW_MASTER_USER", valueFrom = "${local.new.product_db[each.key].master_secret_arn}:username::" },
      { name = "NEW_MASTER_PASSWORD", valueFrom = "${local.new.product_db[each.key].master_secret_arn}:password::" },
    ]
    mountPoints = [{ sourceVolume = "work", containerPath = "/work", readOnly = false }]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.db.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "db-${each.key}" # streams: db-<p>/copy/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  volume {
    name = "work" # the task's own storage: the dump goes with the task
  }

  tags = { product = each.key }

  lifecycle {
    # The script refuses the same (copy.sh: guard_host); here the plan already stops.
    precondition {
      condition     = startswith(local.new.product_db[each.key].endpoint, "gkoi-prod2-pg-${each.key}.") && endswith(local.new.product_db[each.key].endpoint, ".${local.region}.rds.amazonaws.com")
      error_message = "${each.key}: the NEW database is not gkoi-prod2-pg-${each.key} in ${local.region}."
    }
    precondition {
      condition     = startswith(local.old.product_db[each.key].endpoint, "gkoi-prod2-pg-${each.key}.") && endswith(local.old.product_db[each.key].endpoint, ".${local.old_region}.rds.amazonaws.com")
      error_message = "${each.key}: the OLD database is not gkoi-prod2-pg-${each.key} in ${local.old_region}."
    }
  }
}

resource "aws_ecs_task_definition" "valkey" {
  for_each                 = local.valkey_products
  family                   = "gkoi-prod2-move-valkey-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = tostring(var.task_size.cpu)
  memory                   = tostring(var.task_size.memory)
  execution_role_arn       = aws_iam_role.db_exec["valkey-${each.key}"].arn
  container_definitions = jsonencode([{
    name       = "keys"
    image      = "${local.ecr}/gkoi/engine-api@${data.aws_ecr_image.engine_api.image_digest}"
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [local.valkey_command]
    environment = [
      { name = "CONTROL_HOME", value = local.control_home },
      { name = "PRODUCT", value = each.key },
    ]
    secrets = concat(
      [{ name = "NEW_URL", valueFrom = "${local.new.product_valkey[each.key].secret_arn}:url::" }],
      each.key == "engine" ? [{ name = "OLD_URL", valueFrom = data.aws_secretsmanager_secret.engine_old_url.arn }] : [],
    )
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.db.name
        awslogs-region        = local.region
        awslogs-stream-prefix = "valkey-${each.key}" # streams: valkey-<p>/keys/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { product = each.key }
}

# What tools/gkoi-move-db needs to start a task (no secret in it).
resource "aws_ssm_parameter" "db_run_config" {
  name = "/gkoi/prod2/move/db-run-config"
  type = "String"
  value = jsonencode({
    home            = local.control_home
    target_region   = local.region
    cluster_arn     = local.net.cluster_arn
    log_group       = aws_cloudwatch_log_group.db.name
    subnets         = local.net.home_private_subnet_ids
    security_groups = { for p, sg in aws_security_group.db : p => sg.id }
    families = {
      copy = { for p, t in aws_ecs_task_definition.copy : p => t.family }
      keys = { for p, t in aws_ecs_task_definition.valkey : p => t.family }
    }
    hosts = {
      old = { for p in local.products : p => "${local.old.product_db[p].endpoint}:${local.old.product_db[p].port}" }
      new = { for p in local.products : p => "${local.new.product_db[p].endpoint}:${local.new.product_db[p].port}" }
    }
  })

  lifecycle {
    precondition {
      condition     = strcontains(local.net.cluster_arn, ":ecs:${local.region}:")
      error_message = "va-network's cluster_arn is not in ${local.region}."
    }
  }
}
