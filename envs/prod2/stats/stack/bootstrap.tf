# The ONE-OFF database bootstrap (SPEC-STATS-ON-AWS-V1 §0 B1): ops-psql runs as an APP role, never the master, and
# db-restore needs a dump — so this stack owns its own task that makes the `stats_app` role and the `stats` database
# on the shared RDS instance (scripts/db-bootstrap.sh; idempotent). Run once after the secrets hold values, before the
# unpark (README "Apply order"), by the OPERATOR's own AWS user (iam/gkoi-orchestrator-stats-bootstrap.json is kept
# but NOT attached: iam/README.md).
#
# Its execution role reads TWO secrets: the RDS-managed master (to create the role and the database) and
# gkoi/prod2/stats/DB_PASSWORD (the password it gives stats_app — the same value the app reads). NO task role: the
# container has no AWS credentials. Its own SG (out to RDS + HTTPS only); RDS admits it by a separate rule.
#
# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6): stats moves to its OWN instance gkoi-prod2-pg-stats (the data
# stack's product_db.stats). db_home (a migration switch, deleted by B8) picks the host and master secret for the app
# URL, this bootstrap and its IAM. Once that store exists, this stack also adds the one-off prune task
# gkoi-prod2-stats-db-prune (the shared ../../db-restore/scripts/prune.sh) and the 5432 rules to and from the new SG.

locals {
  # The data stack before B2 has no product_db output (try = that case only; B8 removes the fallback).
  product_db = try(local.data.product_db, {})
  own_db     = try(local.product_db["stats"], null)
  own_db_sg  = try(local.own_db.security_group_id, null)

  # The master on the new instance: its own RDS-managed secret once set, else the old one (a snapshot restore keeps the
  # snapshot's master password until RDS manages a new one, spec section 4).
  own_master_secret_arn = try(local.own_db.master_secret_arn, null)

  db_home = var.db_home == "own" && local.own_db != null ? {
    endpoint          = local.own_db.endpoint
    port              = local.own_db.port
    master_secret_arn = local.own_master_secret_arn != null ? local.own_master_secret_arn : local.data.db_master_secret_arn
    } : {
    endpoint          = local.data.db_endpoint
    port              = local.data.db_port
    master_secret_arn = local.data.db_master_secret_arn
  }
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
      PGHOST     = local.db_home.endpoint
      PGPORT     = tostring(local.db_home.port)
      PGDATABASE = "postgres"
      PGSSLMODE  = "require" # rds.force_ssl=1; as ops-psql / db-restore
      HOME       = "/tmp"
    } : { name = k, value = v }]
    secrets = [
      { name = "PGUSER", valueFrom = "${local.db_home.master_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${local.db_home.master_secret_arn}:password::" },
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
      condition     = var.db_home == "shared" || local.own_db != null
      error_message = "db_home = own needs the data stack output product_db.stats (apply envs/prod2/data with products.stats.create = true first)."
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

# =================================================================================================================
# The split's prune task for stats (SPEC-PROD-NO-CROSSOVER-V1 B6; the other products' are in db-restore, B5b). It
# exists only once the data stack holds product_db.stats, so an apply before that adds nothing. Same script, env and
# secret names as db-restore's gkoi-prod2-db-prune-<p>; MODE is a RunTask override (a bare run does nothing). Its own
# execution role (iam.tf, stats-db-prune); no task role (the script makes no AWS call). It runs under the bootstrap
# network (prune, fingerprints, login-check) or the app network (MODE=reach, the V2 reach check with the app SG).
# =================================================================================================================

resource "aws_ecs_task_definition" "prune" {
  count                    = local.own_db != null ? 1 : 0
  family                   = "gkoi-prod2-stats-db-prune"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "256"
  memory                   = "512"
  execution_role_arn       = aws_iam_role.exec["stats-db-prune"].arn

  container_definitions = jsonencode([{
    name       = "prune"
    image      = local.image["postgres"]
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    command    = [file("${path.module}/../../db-restore/scripts/prune.sh")]
    environment = [for k, v in {
      PRODUCT    = "stats"
      PGHOST_OLD = local.data.db_endpoint
      PGPORT_OLD = tostring(local.data.db_port)
      PGHOST_NEW = local.own_db.endpoint
      PGPORT     = tostring(local.own_db.port)
      PGSSLMODE  = "require" # rds.force_ssl=1
      KEEP_DB    = "stats"
      KEEP_ROLE  = "stats_app"
    } : { name = k, value = v }]
    secrets = concat(
      [
        { name = "OLD_MASTER_USER", valueFrom = "${local.data.db_master_secret_arn}:username::" },
        { name = "OLD_MASTER_PASSWORD", valueFrom = "${local.data.db_master_secret_arn}:password::" },
      ],
      local.own_master_secret_arn == null ? [] : [
        { name = "NEW_MASTER_USER", valueFrom = "${local.own_master_secret_arn}:username::" },
        { name = "NEW_MASTER_PASSWORD", valueFrom = "${local.own_master_secret_arn}:password::" },
      ],
      [{ name = "APP_PASSWORD", valueFrom = local.secret_arn["DB_PASSWORD"] }],
    )
    logConfiguration = merge(local.awslogs["stats-db-bootstrap"], {
      options = merge(local.awslogs["stats-db-bootstrap"].options, { awslogs-stream-prefix = "prune" })
    })
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  tags = { Name = "gkoi-prod2-stats-db-prune", service = "stats-db-prune" }
}

locals {
  prune_networks = {
    bootstrap = { subnets = local.subnets, securityGroups = [aws_security_group.bootstrap.id], assignPublicIp = "DISABLED" }
    app       = { subnets = local.subnets, securityGroups = [aws_security_group.app.id], assignPublicIp = "DISABLED" }
  }
}

# What the caller needs to start the prune task (no secret in it): networks.<bootstrap|app> is the run-task network.
resource "aws_ssm_parameter" "prune_run_config" {
  count = local.own_db != null ? 1 : 0
  name  = "/gkoi/prod2/stats/db-prune-run-config"
  type  = "String"
  value = jsonencode({
    cluster    = local.cluster_name
    family     = aws_ecs_task_definition.prune[0].family
    log_group  = aws_cloudwatch_log_group.stats["stats-db-bootstrap"].name
    log_stream = "prune/prune/<task id>"
    networks   = local.prune_networks
  })
}
