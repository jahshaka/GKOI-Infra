# The ONE-OFF database bootstrap (SPEC-STATS-ON-AWS-V1 §0 B1): ops-psql runs as an APP role, never the master, and
# db-restore needs a dump — so this stack owns its own task that makes the `stats_app` role and the `stats` database
# on the shared RDS instance (scripts/db-bootstrap.sh; idempotent). Run once after the secrets hold values, before the
# unpark (README "Apply order"). The caller needs iam/gkoi-orchestrator-stats-bootstrap.json (repo root).
#
# Its execution role reads TWO secrets: the RDS-managed master (to create the role and the database) and
# gkoi/prod2/stats/DB_PASSWORD (the password it gives stats_app — the same value the app reads). NO task role: the
# container has no AWS credentials. Its own SG (out to RDS + HTTPS only); RDS admits it by a separate rule.

resource "aws_ecs_task_definition" "bootstrap" {
  family                   = "gkoi-prod2-stats-db-bootstrap"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.exec["stats-db-bootstrap"].arn

  container_definitions = jsonencode([{
    name      = "bootstrap"
    image     = local.image["postgres"]
    essential = true
    user      = "postgres" # the image's uid 70
    # Not read-only: the shell may put its here-documents in /tmp (a one-off task with no ingress; as ops-psql).
    entryPoint = ["/bin/sh", "-c"]
    command    = [file("${path.module}/../scripts/db-bootstrap.sh")]
    environment = [for k, v in {
      PGHOST     = local.data.db_endpoint
      PGPORT     = tostring(local.data.db_port)
      PGDATABASE = "postgres"
      PGSSLMODE  = "require" # rds.force_ssl=1; as ops-psql / db-restore
      HOME       = "/tmp"
    } : { name = k, value = v }]
    secrets = [
      { name = "PGUSER", valueFrom = "${local.data.db_master_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${local.data.db_master_secret_arn}:password::" },
      { name = "STATS_APP_PASSWORD", valueFrom = local.secret_arn["DB_PASSWORD"] },
    ]
    logConfiguration = merge(local.awslogs["stats-db-bootstrap"], {
      options = merge(local.awslogs["stats-db-bootstrap"].options, { awslogs-stream-prefix = "bootstrap" })
    })
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { Name = "gkoi-prod2-stats-db-bootstrap", service = "stats-db-bootstrap" }
}

locals {
  bootstrap_network = {
    subnets        = local.subnets
    securityGroups = [aws_security_group.bootstrap.id]
    assignPublicIp = "DISABLED"
  }
  # The exact ecs run-task request (no secret in it): the latest ACTIVE revision of the family.
  bootstrap_run_task = {
    cluster              = local.cluster_name
    taskDefinition       = aws_ecs_task_definition.bootstrap.family
    launchType           = "FARGATE"
    count                = 1
    networkConfiguration = { awsvpcConfiguration = local.bootstrap_network }
  }
}

# What the caller needs to start the task (iam/gkoi-orchestrator-stats-bootstrap.json grants ssm:GetParameter on it).
resource "aws_ssm_parameter" "bootstrap_run_config" {
  name = "/gkoi/prod2/stats/db-bootstrap-run-config"
  type = "String"
  value = jsonencode({
    cluster        = local.cluster_name
    family         = aws_ecs_task_definition.bootstrap.family
    log_group      = aws_cloudwatch_log_group.stats["stats-db-bootstrap"].name
    log_stream     = "bootstrap/bootstrap/<task id>"
    subnets        = local.subnets
    securityGroups = [aws_security_group.bootstrap.id]
  })
}
