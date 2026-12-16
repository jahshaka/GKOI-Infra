# Roles (/gkoi/, the runner may only touch that path). Execution roles: pull their own image(s), write their own log
# group, GetSecretValue on exactly the secrets their containers name. Task roles: statd only (EFS through its access
# point); the app and the bootstrap have NONE (their containers make no AWS call). No ECS Exec anywhere.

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
  exec = merge(local.exec_always, local.exec_split)

  # The split's copy task (SPEC-PROD-NO-CROSSOVER-V1 revision 5), only once product_db.stats exists: ci-postgres, the
  # bootstrap log group, and exactly the NEW (own) master and DB_PASSWORD. Never the OLD master: the copy reaches the
  # shared instance only as stats_app, read-only.
  exec_split = { for k, v in {
    stats-db-copy = {
      repos   = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-postgres"]
      logs    = [aws_cloudwatch_log_group.stats["stats-db-bootstrap"].arn]
      secrets = compact([local.own_master_secret_arn, local.secret_arn["DB_PASSWORD"]])
    }
  } : k => v if local.own_db != null }

  exec_always = {
    statd = {
      repos   = [var.repos["statd"].arn]
      logs    = [aws_cloudwatch_log_group.stats["statd"].arn]
      secrets = [for n in local.statd_secret_names : local.secret_arn[n]]
    }
    stats-app = {
      repos   = [var.repos["stats-app"].arn]
      logs    = [aws_cloudwatch_log_group.stats["stats-app"].arn]
      secrets = [for n in ["FORWARD_KEY", "DB_PASSWORD", "ADMIN_INITIAL_PASSWORD"] : local.secret_arn[n]]
    }
    # The bootstrap: the RDS-managed MASTER secret of the db_home instance (to create the role + database) and the
    # stats_app password it sets.
    stats-db-bootstrap = {
      repos   = ["arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/ci-postgres"]
      logs    = [aws_cloudwatch_log_group.stats["stats-db-bootstrap"].arn]
      secrets = compact([local.db_home.master_secret_arn, local.secret_arn["DB_PASSWORD"]])
    }
  }
}

resource "aws_iam_role" "exec" {
  for_each           = local.exec
  name               = "gkoi-prod2-exec-${each.key}"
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
  name               = "gkoi-prod2-task-statd"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "statd_task" {
  statement {
    sid       = "EfsBuffer"
    actions   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    resources = [aws_efs_file_system.stats.arn]
    condition {
      test     = "StringEquals"
      variable = "elasticfilesystem:AccessPointArn"
      values   = [aws_efs_access_point.statd.arn]
    }
  }
}

resource "aws_iam_role_policy" "statd_task" {
  name   = "statd-buffer"
  role   = aws_iam_role.statd_task.id
  policy = data.aws_iam_policy_document.statd_task.json
}
