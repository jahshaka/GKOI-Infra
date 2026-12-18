# The ONE-OFF database bootstrap (SPEC-STATS-ON-AWS-V1 §0 B1): ops-psql runs as an APP role, never the master — so this
# stack owns its own task that makes (or re-checks) the `stats_app` role and the `stats` database on the stats OWN
# instance gkoi-prod2-pg-stats (the data stack's product_db.stats; scripts/db-bootstrap.sh; idempotent: on the live
# database it changes nothing but the role's password, re-set from gkoi/prod2/stats/DB_PASSWORD). Run by the OPERATOR's
# own AWS user (iam/gkoi-orchestrator-stats-bootstrap.json is kept but NOT attached: iam/README.md).
#
# Its execution role reads TWO secrets: the own instance's RDS-managed master (to create the role and the database) and
# gkoi/prod2/stats/DB_PASSWORD (the password it gives stats_app — the same value the app reads). NO task role: the
# container has no AWS credentials. Its own SG (out to RDS + HTTPS only); RDS admits it by a separate rule.
#
# History: until 2026-12-18 the bootstrap targeted the old SHARED instance gkoi-prod2-pg, the app followed the db_home
# switch (envs/prod2/db-home.json) and a one-off copy task gkoi-prod2-stats-db-copy carried the stats database to the
# own instance (SPEC-PROD-NO-CROSSOVER-V1). The shared instance, the switch and the copy task were retired together
# (docs/runbooks/RETIRE-OLD-SHARED-STORES.md).

locals {
  # The stats own Postgres (the data stack's product_db.stats): the app's database and the bootstrap's target.
  own_db                = local.data.product_db["stats"]
  own_db_sg             = local.own_db.security_group_id
  own_master_secret_arn = local.own_db.master_secret_arn
}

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
      PGHOST     = local.own_db.endpoint
      PGPORT     = tostring(local.own_db.port)
      PGDATABASE = "postgres"
      PGSSLMODE  = "require" # rds.force_ssl=1; as ops-psql
      HOME       = "/tmp"
    } : { name = k, value = v }]
    secrets = [
      { name = "PGUSER", valueFrom = "${local.own_master_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${local.own_master_secret_arn}:password::" },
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

  lifecycle {
    precondition {
      condition     = local.own_master_secret_arn != null
      error_message = "the data stack's product_db.stats has no master_secret_arn (the own instance's RDS-managed master)."
    }
  }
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

# What the caller needs to start the task (no secret in it).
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
