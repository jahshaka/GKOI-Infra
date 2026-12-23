# Roles (/gkoi/, the runner may only touch that path). IAM is global, so every name ends in -use1: the us-west-2 roles
# of envs/prod2/stats exist beside these. Execution roles: pull their own image, write their own log group,
# GetSecretValue on exactly the secrets their containers name. Task roles: statd only (EFS through its access point);
# the app has NONE (it makes no AWS call). No ECS Exec anywhere.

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

locals {
  exec = {
    statd = {
      repos   = [local.repo_arn["statd"]]
      logs    = [aws_cloudwatch_log_group.stats["statd"].arn]
      secrets = [for n in local.statd_secret_names : local.secret_arn[n]]
    }
    stats-app = {
      repos   = [local.repo_arn["stats-app"]]
      logs    = [aws_cloudwatch_log_group.stats["stats-app"].arn]
      secrets = [for n in ["FORWARD_KEY", "DB_PASSWORD", "ADMIN_INITIAL_PASSWORD"] : local.secret_arn[n]]
    }
  }
}

resource "aws_iam_role" "exec" {
  for_each           = local.exec
  name               = "gkoi-prod2-exec-${each.key}-use1"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "exec" {
  for_each = local.exec
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "EcrPullOwnImages"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = each.value.repos
  }
  statement {
    sid       = "OwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = [for a in each.value.logs : "${a}:*"]
  }
  statement {
    sid       = "OwnSecrets"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = sort(each.value.secrets)
  }
}

resource "aws_iam_role_policy" "exec" {
  for_each = local.exec
  name     = "ecs-execution"
  role     = aws_iam_role.exec[each.key].id
  policy   = data.aws_iam_policy_document.exec[each.key].json
}

# statd's task role: the buffer EFS through its access point only (the volume uses IAM authorization).
resource "aws_iam_role" "statd_task" {
  name               = "gkoi-prod2-task-statd-use1"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "statd_task" {
  statement {
    sid       = "EfsBuffer"
    actions   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    resources = [local.data.stats_efs_arn]
    condition {
      test     = "StringEquals"
      variable = "elasticfilesystem:AccessPointArn"
      values   = [local.data.stats_efs_access_point_arn]
    }
  }
}

resource "aws_iam_role_policy" "statd_task" {
  name   = "statd-buffer"
  role   = aws_iam_role.statd_task.id
  policy = data.aws_iam_policy_document.statd_task.json
}
