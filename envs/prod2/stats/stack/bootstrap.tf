# The ONE-OFF database bootstrap (SPEC-STATS-ON-AWS-V1 §0 B1): ops-psql runs as an APP role, never the master, and
# db-restore needs a dump — so this stack owns its own task that makes the `stats_app` role and the `stats` database
# on the SHARED RDS instance (scripts/db-bootstrap.sh; idempotent). Run once after the secrets hold values, before the
# unpark (README "Apply order"), by the OPERATOR's own AWS user (iam/gkoi-orchestrator-stats-bootstrap.json is kept
# but NOT attached: iam/README.md).
#
# Its execution role reads TWO secrets: the RDS-managed master (to create the role and the database) and
# gkoi/prod2/stats/DB_PASSWORD (the password it gives stats_app — the same value the app reads). NO task role: the
# container has no AWS credentials. Its own SG (out to RDS + HTTPS only); RDS admits it by a separate rule.
#
# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6, revision 5): stats moves to its OWN instance
# gkoi-prod2-pg-stats (the data stack's product_db.stats), created EMPTY with an RDS-managed master. db_home (a
# migration switch, deleted by B8; envs/prod2/db-home.json) moves the stats APP only. The bootstrap ALWAYS targets the
# shared instance (audit B1): the stats database on the own instance is made by the copy task alone (its collation,
# CONNECTION LIMIT, statement_timeout and CONNECT grants carried by `settings` and verified), so the live app can never
# be pointed at a bootstrap-made EMPTY database; db-bootstrap.sh also refuses a product instance host. Once that store
# exists, this stack adds the one-off copy task gkoi-prod2-stats-db-copy (../../db-restore/scripts/restore.sh +
# copy.sh) and the 5432 rules to and from the new SG. B8 points the bootstrap at the own instance with the shared one gone.

locals {
  # The data stack before B2 has no product_db output (try = that case only; B8 removes the fallback).
  product_db = try(local.data.product_db, {})
  own_db     = try(local.product_db["stats"], null)
  own_db_sg  = try(local.own_db.security_group_id, null)

  # The own instance's RDS-managed master (created empty with it: revision 5; never the old master).
  own_master_secret_arn = try(local.own_db.master_secret_arn, null)

  # The stats APP's Postgres (db_home). The bootstrap never follows it (bootstrap_home below).
  db_home = var.db_home == "own" && local.own_db != null ? {
    endpoint          = local.own_db.endpoint
    port              = local.own_db.port
    master_secret_arn = local.own_master_secret_arn
    } : {
    endpoint          = local.data.db_endpoint
    port              = local.data.db_port
    master_secret_arn = local.data.db_master_secret_arn
  }
  bootstrap_home = {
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
      PGHOST     = local.bootstrap_home.endpoint
      PGPORT     = tostring(local.bootstrap_home.port)
      PGDATABASE = "postgres"
      PGSSLMODE  = "require" # rds.force_ssl=1; as ops-psql / db-restore
      HOME       = "/tmp"
    } : { name = k, value = v }]
    secrets = [
      { name = "PGUSER", valueFrom = "${local.bootstrap_home.master_secret_arn}:username::" },
      { name = "PGPASSWORD", valueFrom = "${local.bootstrap_home.master_secret_arn}:password::" },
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
    precondition {
      condition     = var.db_home == "shared" || local.own_master_secret_arn != null
      error_message = "db_home = own needs product_db.stats.master_secret_arn (the own instance's RDS-managed master)."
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
# The split's copy task for stats (SPEC-PROD-NO-CROSSOVER-V1 revision 5, R5.3; the other products' are in db-restore).
# It exists only once the data stack holds product_db.stats, so an apply before that adds nothing. The same script as
# db-restore's gkoi-prod2-db-copy-<p> (../../db-restore/scripts/restore.sh + copy.sh, the same env and secret names);
# MODE is a RunTask override (a bare run does nothing). It dumps the stats database from the shared instance AS
# stats_app and restores it into the own instance as its RDS-managed master; it CREATES the stats database there (the
# OLD collation) — the bootstrap never runs on the own instance — and `settings` carries the role's CONNECTION LIMIT,
# statement_timeout and the database's CONNECT / TEMPORARY grants (verified). DB_HOME is this stack's db_home (the
# same envs/prod2/db-home.json entry the app follows): with "own" the task refuses copy / trial / settings / ready /
# reset (audit M3). Its own execution role (iam.tf, db-split-stats: the NEW master + DB_PASSWORD, never the OLD master;
# its name fits iam/gkoi-orchestrator-db-split.json's PassRole pattern); no task role. It runs under the bootstrap
# network (reaches both instances: to_rds + to_rds_own) or the app network (MODE=reach, the V2 reach check).
# =================================================================================================================

resource "aws_ecs_task_definition" "copy" {
  count                    = local.own_db != null ? 1 : 0
  family                   = "gkoi-prod2-stats-db-copy"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.exec["db-split-stats"].arn

  container_definitions = jsonencode([{
    name       = "copy"
    image      = local.image["postgres"]
    essential  = true
    entryPoint = ["/bin/sh", "-c"]
    # The same command as db-restore's copy tasks: restore.sh + copy.sh without their comment lines (64 KiB limit).
    command = [join("\n", [for l in split("\n", join("\n", [
      file("${path.module}/../../db-restore/scripts/restore.sh"),
      file("${path.module}/../../db-restore/scripts/copy.sh"),
    ])) : l if !startswith(trimspace(l), "#")])]
    environment = [for k, v in {
      PRODUCT    = "stats"
      DB_HOME    = var.db_home
      DB_NAME    = "stats"
      DB_ROLE    = "stats_app"
      PGHOST_OLD = local.data.db_endpoint
      PGPORT_OLD = tostring(local.data.db_port)
      PGHOST_NEW = local.own_db.endpoint
      PGPORT_NEW = tostring(local.own_db.port)
      PGSSLMODE  = "require" # rds.force_ssl=1
      WORK       = "/work"
    } : { name = k, value = v }]
    secrets = [
      { name = "APP_PASSWORD", valueFrom = local.secret_arn["DB_PASSWORD"] },
      { name = "NEW_MASTER_USER", valueFrom = "${local.own_master_secret_arn}:username::" },
      { name = "NEW_MASTER_PASSWORD", valueFrom = "${local.own_master_secret_arn}:password::" },
    ]
    mountPoints = [{ sourceVolume = "work", containerPath = "/work", readOnly = false }]
    logConfiguration = merge(local.awslogs["stats-db-bootstrap"], {
      options = merge(local.awslogs["stats-db-bootstrap"].options, { awslogs-stream-prefix = "copy" })
    })
  }])

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  volume {
    name = "work" # task storage: gone with the task (the dump and the password file never outlive it)
  }

  tags = { Name = "gkoi-prod2-stats-db-copy", service = "stats-db-copy" }

  lifecycle {
    precondition {
      condition     = local.own_master_secret_arn != null
      error_message = "stats-db-copy: the data stack's product_db.stats has no master_secret_arn (the store is created with an RDS-managed master)."
    }
    precondition {
      condition     = lower(local.own_db.endpoint) != lower(local.data.db_endpoint)
      error_message = "stats-db-copy: the NEW endpoint is the OLD shared instance's; refusing."
    }
  }
}

locals {
  copy_networks = {
    bootstrap = { subnets = local.subnets, securityGroups = [aws_security_group.bootstrap.id], assignPublicIp = "DISABLED" }
    app       = { subnets = local.subnets, securityGroups = [aws_security_group.app.id], assignPublicIp = "DISABLED" }
  }
}

# What the caller needs to start the copy task (no secret in it): networks.<bootstrap|app> is the run-task network.
resource "aws_ssm_parameter" "copy_run_config" {
  count = local.own_db != null ? 1 : 0
  name  = "/gkoi/prod2/stats/db-copy-run-config"
  type  = "String"
  value = jsonencode({
    cluster    = local.cluster_name
    family     = aws_ecs_task_definition.copy[0].family
    log_group  = aws_cloudwatch_log_group.stats["stats-db-bootstrap"].name
    log_stream = "copy/copy/<task id>"
    home       = var.db_home # the task's DB_HOME: tools/gkoi-db-split refuses the write modes when "own"
    networks   = local.copy_networks
  })
}
