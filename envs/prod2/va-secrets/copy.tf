# TEMPORARY (removed after the bake: SPEC-PROD-MOVE-TO-VIRGINIA-V3 G4 row 1): the secret that keeps the OLD engine Valkey
# address, and the tasks that carry the values us-west-2 → us-east-1. Delete this file, scripts/ and the "may_be_empty",
# "built" and "temporary" parts of names.json together.
#
# One task definition and one task role per group. A role reads only its own group's us-west-2 names and writes only its
# own group's us-east-1 names; it also reads those us-east-1 names back (to compare) and its product's new
# gkoi/prod2/<product>/valkey (to build the new Redis URL). The execution role is shared and may read no secret.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "aws_ecr_image" "aws_cli" {
  repository_name = "gkoi/ci-aws-cli"
  image_tag       = var.aws_cli_image_tag
}

locals {
  net        = data.terraform_remote_state.network.outputs
  old_region = "us-west-2"
  log_group  = "/gkoi/prod2/ecs/move-secrets"
  image      = "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com/gkoi/ci-aws-cli@${data.aws_ecr_image.aws_cli.image_digest}"

  # A temporary secret belongs to the group that holds its source.
  temporary = { for g, names in local.names.groups : g => { for t, s in local.names.temporary : t => s if contains(names, s) } }
  valkey    = { for g, names in local.names.groups : g => [for n in names : local.names.built[n] if contains(keys(local.names.built), n)] }

  # What a task does, one word per secret: copy|<us-east-1 name>|<us-west-2 name>, optional|… (the same, but it may be empty
  # on both sides: names.json's may_be_empty) or built|<name>|<us-east-1 valkey secret>.
  rows = { for g, names in local.names.groups : g => concat(
    [for n in names : contains(keys(local.names.built), n) ? "built|${n}|${local.names.built[n]}" : "${contains(local.names.may_be_empty, n) ? "optional" : "copy"}|${n}|${n}"],
    [for t, s in local.temporary[g] : "copy|${t}|${s}"],
  ) }

  # Secrets Manager appends "-" and six characters to the name in an ARN.
  arn_old = "arn:aws:secretsmanager:${local.old_region}:${var.account_id}:secret:"
  arn_new = "arn:aws:secretsmanager:${local.region}:${var.account_id}:secret:"
  copy_policy = { for g, names in local.names.groups : g => {
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid      = "ReadOld"
          Effect   = "Allow"
          Action   = ["secretsmanager:GetSecretValue"]
          Resource = [for n in names : "${local.arn_old}${n}-??????"]
        },
        {
          Sid      = "WriteNew"
          Effect   = "Allow"
          Action   = ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue"]
          Resource = [for n in concat(names, keys(local.temporary[g])) : "${local.arn_new}${n}-??????"]
        },
      ],
      [for v in local.valkey[g] : {
        Sid      = "ReadNewValkey"
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = ["${local.arn_new}${v}-??????"]
      }],
    )
  } }

  assume_ecs_tasks = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:ecs:${local.region}:${var.account_id}:*" }
      }
    }]
  })
}

resource "aws_secretsmanager_secret" "temporary" {
  for_each                = local.names.temporary
  name                    = each.key
  description             = "TEMPORARY: a byte-exact copy of us-west-2 ${each.value}. Put by tools/gkoi-move-secrets, never by Terraform."
  recovery_window_in_days = local.recovery_days
}

output "temporary_secret_arns" {
  description = "The move's temporary secrets, name → ARN (the engine's OLD Valkey address, for va-move's key carry)."
  value       = { for n, s in aws_secretsmanager_secret.temporary : n => s.arn }
}

resource "aws_cloudwatch_log_group" "copy" {
  name              = local.log_group
  retention_in_days = 30
}

# =================================================================================================================
# Its own security group: the product groups are closed to the outside until the switch. HTTPS only, nothing comes in.
# =================================================================================================================

resource "aws_security_group" "copy" {
  name        = "gkoi-prod2-move-secrets"
  description = "The secret copy tasks: HTTPS out, nothing in"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-move-secrets" }
}

resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.copy.id
  description       = "HTTPS: Secrets Manager in both regions, ECR, logs"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# =================================================================================================================
# Roles (/gkoi/; global names, so with -use1)
# =================================================================================================================

resource "aws_iam_role" "exec" {
  name               = "gkoi-prod2-exec-move-secrets-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_ecs_tasks
}

resource "aws_iam_role_policy" "exec" {
  name = "ecs-execution"
  role = aws_iam_role.exec.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "EcrAuth", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "EcrPullAwsCli"
        Effect   = "Allow"
        Action   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = "arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-aws-cli"
      },
      {
        Sid      = "OwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${local.region}:${var.account_id}:log-group:${local.log_group}:*"
      },
    ]
  })
}

resource "aws_iam_role" "copy" {
  for_each           = local.names.groups
  name               = "gkoi-prod2-task-move-secrets-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_ecs_tasks
  tags               = { group = each.key }
}

resource "aws_iam_role_policy" "copy" {
  for_each = local.names.groups
  name     = "copy-own-group"
  role     = aws_iam_role.copy[each.key].id
  policy   = jsonencode(local.copy_policy[each.key])
}

# =================================================================================================================
# The tasks. MODE (check | copy) is given at run time by tools/gkoi-move-secrets; a bare run does nothing.
# =================================================================================================================

resource "aws_ecs_task_definition" "copy" {
  for_each                 = local.names.groups
  family                   = "gkoi-prod2-move-secrets-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.exec.arn
  task_role_arn            = aws_iam_role.copy[each.key].arn
  container_definitions = jsonencode([{
    name       = "copy"
    image      = local.image
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [file("${path.module}/scripts/copy-secrets.sh")]
    environment = [
      { name = "CONTROL_HOME", value = local.control_home },
      { name = "ROWS", value = join(" ", local.rows[each.key]) },
      { name = "TARGET_REGION", value = local.region },
    ]
    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.copy.name
        awslogs-region        = local.region
        awslogs-stream-prefix = each.key # streams: <group>/copy/<task id>
      }
    }
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { group = each.key }
}

# What tools/gkoi-move-secrets needs to start a task (no secret in it).
resource "aws_ssm_parameter" "run_config" {
  name = "/gkoi/prod2/move-secrets/run-config"
  type = "String"
  value = jsonencode({
    home           = local.control_home
    target_region  = local.region
    cluster_arn    = local.net.cluster_arn
    log_group      = aws_cloudwatch_log_group.copy.name
    families       = { for g, t in aws_ecs_task_definition.copy : g => t.family }
    subnets        = local.net.home_private_subnet_ids
    security_group = aws_security_group.copy.id
  })

  lifecycle {
    precondition {
      condition     = strcontains(local.net.cluster_arn, ":ecs:${local.region}:")
      error_message = "va-network's cluster_arn is not in us-east-1."
    }
  }
}
