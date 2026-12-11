# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B6 (stats follows): the db_home switch, the additive 5432 rules to and
# from the stats OWN instance SG (X1), app_parked (X2) and the stats prune task. Mock provider: no AWS call, no state.
# From the repo root:
#   docker run --rm --cpuset-cpus=2-31 -v "$PWD":/w -w /w/envs/prod2/stats --entrypoint sh hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'
#
# The remote states are mocked with the B1 / B2 output shapes. The data state starts as TODAY (no product_db output at
# all); runs override it with product_db = { fm } (B2 applied, no stats store) and with product_db.stats.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z000000000000000000" }
  }
  mock_data "aws_lb" {
    defaults = {
      arn             = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/gkoi-prod2-engine-internal/1111111111111111"
      dns_name        = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com"
      security_groups = ["sg-internal-alb"]
    }
  }
  mock_data "aws_subnet" {
    defaults = { cidr_block = "10.10.0.0/20" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000001"
      domain_validation_options = [
        { domain_name = "stats.gkoi.com", resource_record_name = "_x.stats.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
        { domain_name = "stats-origin.gkoi.com", resource_record_name = "_x.stats-origin.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
        { domain_name = "stats-admin.gkoi.com", resource_record_name = "_x.stats-admin.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      ]
    }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { revision = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000001" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-engine-internal/1111111111111111/0000000000008860" }
  }
}

override_resource {
  target = module.stack[0].aws_lb_target_group.statd
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-statd-8997/0000000000000001" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.statd_live
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-statd-live-8998/0000000000000002" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.app
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-stats-app-8860/0000000000000003" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.app_internal
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-stats-app-int/0000000000000004" }
}

# Fixed ids for what the assertions name: the stats SGs, the stats exec roles and the DB_PASSWORD secret.
override_resource {
  target = module.stack[0].aws_security_group.app
  values = { id = "sg-stats-app" }
}
override_resource {
  target = module.stack[0].aws_security_group.bootstrap
  values = { id = "sg-stats-boot" }
}
override_resource {
  target = module.stack[0].aws_security_group.statd
  values = { id = "sg-statd" }
}
override_resource {
  target = module.stack[0].aws_secretsmanager_secret.stats["DB_PASSWORD"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb" }
}
override_resource {
  target = module.stack[0].aws_iam_role.exec["stats-db-prune"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-exec-stats-db-prune" }
}

mock_provider "aws" {
  alias = "use1"
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002"
      domain_validation_options = [
        { domain_name = "stats.gkoi.com", resource_record_name = "_x.stats.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      ]
    }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                     = "vpc-1"
      home_cidr                       = "10.10.0.0/16"
      home_public_subnet_ids          = ["subnet-a", "subnet-b"]
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_security_group_id = "sg-alb"
      https_listener_arn    = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000443"
      alb_dns_name          = "gkoi-prod2-alb-1.us-west-2.elb.amazonaws.com"
      alb_zone_id           = "Z1H1FL5HABSF5"
    }
  }
}
# The data state as TODAY (before B2 is applied): no product_db output.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_endpoint          = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
      db_port              = 5432
      db_security_group_id = "sg-pg"
      db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
    }
  }
}
override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      cluster_name = "gkoi-prod2"
      cluster_arn  = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2"
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (1) Defaults, data as today: nothing moves.
# ---------------------------------------------------------------------------------------------------------------
run "defaults_today" {
  command = apply

  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify"
    error_message = "defaults: the URL host must stay the shared instance: ${module.stack[0].app_env.STATS_DATABASE_URL}"
  }
  assert {
    condition     = module.stack[0].no_crossover.db_home == "shared" && module.stack[0].no_crossover.bootstrap_pghost == "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com" && module.stack[0].no_crossover.bootstrap_master_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
    error_message = "defaults: the bootstrap must stay on the shared host + master"
  }
  assert {
    condition     = length(module.stack[0].no_crossover.to_rds_own) == 0 && length(module.stack[0].no_crossover.rds_from_stats_own) == 0 && module.stack[0].no_crossover.prune == null
    error_message = "defaults: 0 new rules and no prune task"
  }
  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 1, stats-app = 1 }) && output.services.statd.running && output.services["stats-app"].running
    error_message = "defaults: one task each: ${jsonencode(module.stack[0].no_crossover.capacity)}"
  }
  assert {
    condition     = jsonencode(sort(keys(module.stack[0].exec_secrets))) == jsonencode(["statd", "stats-app", "stats-db-bootstrap"]) && jsonencode(module.stack[0].exec_secrets["stats-db-bootstrap"]) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"]))
    error_message = "defaults: the three execution roles as today: ${jsonencode(module.stack[0].exec_secrets)}"
  }
  assert {
    condition = jsonencode(module.stack[0].shared_touch) == jsonencode({
      "alb-sg sg-alb"                           = ["egress 8860 -> stats-app", "egress 8997 -> statd", "egress 8998 -> statd"]
      "https-listener gkoi-prod2-alb:443"       = ["certificate stats-origin.gkoi.com", "rule 500", "rule 501", "rule 502", "rule 503", "rule 504", "rule 505", "rule 506", "rule 507", "rule 509"]
      "internal-alb gkoi-prod2-engine-internal" = ["listener 8860"]
      "internal-alb-sg sg-internal-alb"         = ["egress 8860 -> stats-app", "ingress 8860 <- statd"]
      "rds-sg sg-pg"                            = ["ingress 5432 <- stats-app", "ingress 5432 <- stats-db-bootstrap"]
    })
    error_message = "defaults: shared objects as today: ${jsonencode(module.stack[0].shared_touch)}"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (1b) B2 applied, another product's store only: stats still moves nothing (never takes fm's store).
# ---------------------------------------------------------------------------------------------------------------
run "other_product_store_only" {
  command = apply

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_security_group_id = "sg-pg"
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify"
    error_message = "another product's store must not move stats"
  }
  assert {
    condition     = length(module.stack[0].no_crossover.to_rds_own) == 0 && length(module.stack[0].no_crossover.rds_from_stats_own) == 0 && module.stack[0].no_crossover.prune == null && length(module.stack[0].exec_secrets) == 3
    error_message = "no stats store: 0 new rules, no prune task, no new role"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (2a) The stats store exists, db_home still shared (section 6.3 step 6: the window applies stats before the switch).
# The 4 rules and the prune task appear; the app and the bootstrap still point at the shared instance.
# ---------------------------------------------------------------------------------------------------------------
run "stats_store_shared_home" {
  command = apply

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_security_group_id = "sg-pg"
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
        product_db = {
          fm    = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
          stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify" && module.stack[0].no_crossover.bootstrap_pghost == "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
    error_message = "db_home = shared: still the shared host"
  }
  # X1: 5432 OUT from the app and bootstrap SGs to the new SG, and IN on the new SG from them.
  assert {
    condition = jsonencode(module.stack[0].no_crossover.to_rds_own) == jsonencode({
      app       = { from = "sg-stats-app", to = "sg-pg-stats", port = 5432 }
      bootstrap = { from = "sg-stats-boot", to = "sg-pg-stats", port = 5432 }
    })
    error_message = "to_rds_own: ${jsonencode(module.stack[0].no_crossover.to_rds_own)}"
  }
  assert {
    condition = jsonencode(module.stack[0].no_crossover.rds_from_stats_own) == jsonencode({
      stats-app          = { on = "sg-pg-stats", from = "sg-stats-app", port = 5432 }
      stats-db-bootstrap = { on = "sg-pg-stats", from = "sg-stats-boot", port = 5432 }
    })
    error_message = "rds_from_stats_own: ${jsonencode(module.stack[0].no_crossover.rds_from_stats_own)}"
  }
  assert {
    condition     = module.stack[0].shared_touch["rds-sg sg-pg"] == tolist(["ingress 5432 <- stats-app", "ingress 5432 <- stats-db-bootstrap"]) && jsonencode(module.stack[0].shared_touch["rds-stats-sg sg-pg-stats"]) == jsonencode(["ingress 5432 <- stats-app", "ingress 5432 <- stats-db-bootstrap"]) && length(module.stack[0].shared_touch) == 6
    error_message = "the old RDS SG rules stay (until B8); the new SG gets its own two: ${jsonencode(module.stack[0].shared_touch)}"
  }
  # The prune task: prune.sh read from db-restore, KEEP_DB / KEEP_ROLE stats, the env + secret names of B5b.
  assert {
    condition     = module.stack[0].no_crossover.prune.family == "gkoi-prod2-stats-db-prune" && module.stack[0].no_crossover.prune.execution_role_arn == "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-exec-stats-db-prune"
    error_message = "the prune task family + its own execution role"
  }
  assert {
    condition     = strcontains(module.stack[0].no_crossover.prune.container.command[0], "gkoi-prod2-stats-db-prune") && strcontains(module.stack[0].no_crossover.prune.container.command[0], "login-check") && jsonencode(module.stack[0].no_crossover.prune.container.entryPoint) == jsonencode(["/bin/sh", "-c"])
    error_message = "the command must be db-restore/scripts/prune.sh"
  }
  assert {
    condition = jsonencode({ for e in module.stack[0].no_crossover.prune.container.environment : e.name => e.value }) == jsonencode({
      KEEP_DB    = "stats"
      KEEP_ROLE  = "stats_app"
      PGHOST_NEW = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com"
      PGHOST_OLD = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
      PGPORT     = "5432"
      PGPORT_OLD = "5432"
      PGSSLMODE  = "require"
      PRODUCT    = "stats"
    })
    error_message = "the prune env: ${jsonencode(module.stack[0].no_crossover.prune.container.environment)}"
  }
  # SF1: prune.sh's host guard passes for this task (PRODUCT stats, gkoi-prod2-pg-stats.) and its local-only test
  # switch is never set by Terraform.
  assert {
    condition     = !contains([for e in module.stack[0].no_crossover.prune.container.environment : e.name], "PRUNE_TEST_ALLOW_LOCAL") && strcontains(module.stack[0].no_crossover.prune.container.command[0], "guard_new_host")
    error_message = "the stats prune runs the guarded prune.sh and never sets PRUNE_TEST_ALLOW_LOCAL"
  }
  assert {
    condition = jsonencode({ for s in module.stack[0].no_crossover.prune.container.secrets : s.name => s.valueFrom }) == jsonencode({
      APP_PASSWORD        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"
      OLD_MASTER_PASSWORD = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf:password::"
      OLD_MASTER_USER     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf:username::"
    })
    error_message = "no managed master yet: OLD_MASTER_* + APP_PASSWORD only: ${jsonencode(module.stack[0].no_crossover.prune.container.secrets)}"
  }
  assert {
    condition     = jsonencode(module.stack[0].exec_secrets["stats-db-prune"]) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"])) && length(module.stack[0].exec_secrets) == 4
    error_message = "the prune role reads the old master + DB_PASSWORD only: ${jsonencode(module.stack[0].exec_secrets)}"
  }
  assert {
    condition = module.stack[0].no_crossover.prune.run_config_name == "/gkoi/prod2/stats/db-prune-run-config" && jsonencode(module.stack[0].no_crossover.prune.run_config.networks) == jsonencode({
      app       = { assignPublicIp = "DISABLED", securityGroups = ["sg-stats-app"], subnets = ["subnet-p1", "subnet-p2"] }
      bootstrap = { assignPublicIp = "DISABLED", securityGroups = ["sg-stats-boot"], subnets = ["subnet-p1", "subnet-p2"] }
    }) && module.stack[0].no_crossover.prune.run_config.family == "gkoi-prod2-stats-db-prune" && module.stack[0].no_crossover.prune.run_config.log_group == "/gkoi/prod2/ecs/stats-db-bootstrap"
    error_message = "the prune run-config: the name, family, log group, or the two networks (bootstrap SG, app SG) differ"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (2) db_home = own, the restored copy still on the snapshot master (no managed master accepted at restore).
# ---------------------------------------------------------------------------------------------------------------
run "own_home_snapshot_master" {
  command = apply

  variables {
    db_home = "own"
  }

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_security_group_id = "sg-pg"
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
        product_db = {
          stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify"
    error_message = "db_home = own: the app URL host is the new instance: ${module.stack[0].app_env.STATS_DATABASE_URL}"
  }
  assert {
    condition     = module.stack[0].no_crossover.bootstrap_pghost == "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com" && module.stack[0].no_crossover.bootstrap_master_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
    error_message = "the bootstrap: the new host, the snapshot (old) master until RDS manages a new one"
  }
  assert {
    condition     = length(module.stack[0].no_crossover.to_rds_own) + length(module.stack[0].no_crossover.rds_from_stats_own) == 4 && alltrue([for r in module.stack[0].no_crossover.to_rds_own : r.to == "sg-pg-stats"]) && alltrue([for r in module.stack[0].no_crossover.rds_from_stats_own : r.on == "sg-pg-stats"])
    error_message = "exactly 4 new rules (2 rds_from_stats_own + 2 to_rds_own), all on the stats SG"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (2b) db_home = own with an RDS-managed master on the new instance.
# ---------------------------------------------------------------------------------------------------------------
run "own_home_managed_master" {
  command = apply

  variables {
    db_home = "own"
  }

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.abc.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_security_group_id = "sg-pg"
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf"
        product_db = {
          stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx" }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition     = module.stack[0].no_crossover.bootstrap_master_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx" && jsonencode(module.stack[0].exec_secrets["stats-db-bootstrap"]) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"]))
    error_message = "the bootstrap and its role move to the new master only: ${jsonencode(module.stack[0].exec_secrets["stats-db-bootstrap"])}"
  }
  assert {
    condition     = jsonencode(sort([for s in module.stack[0].no_crossover.prune.container.secrets : s.name])) == jsonencode(["APP_PASSWORD", "NEW_MASTER_PASSWORD", "NEW_MASTER_USER", "OLD_MASTER_PASSWORD", "OLD_MASTER_USER"])
    error_message = "the prune task gains NEW_MASTER_*"
  }
  assert {
    condition     = jsonencode(module.stack[0].exec_secrets["stats-db-prune"]) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf", "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"]))
    error_message = "the prune role: old master, new master, DB_PASSWORD; nothing else"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (3) X2: app_parked holds ONLY the app at 0; statd keeps its tasks.
# ---------------------------------------------------------------------------------------------------------------
run "app_parked_only" {
  command = apply

  variables {
    app_parked = true
  }

  assert {
    condition     = module.stack[0].no_crossover.capacity["stats-app"] == 0 && module.stack[0].no_crossover.capacity.statd == 1
    error_message = "app_parked: the app at 0, statd at statd_desired_count: ${jsonencode(module.stack[0].no_crossover.capacity)}"
  }
  assert {
    condition     = output.services.statd.running && !output.services["stats-app"].running
    error_message = "app_parked: statd running, the app not"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# (4) parked: both at 0, as today (with or without app_parked).
# ---------------------------------------------------------------------------------------------------------------
run "parked_both" {
  command = apply

  variables {
    parked = true
  }

  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 0, stats-app = 0 }) && !output.services.statd.running && !output.services["stats-app"].running
    error_message = "parked: both at 0"
  }
}

run "parked_and_app_parked" {
  command = apply

  variables {
    parked     = true
    app_parked = true
  }

  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 0, stats-app = 0 })
    error_message = "parked wins: both at 0"
  }
}

# --- refusals -----------------------------------------------------------------------------------------------------
run "own_without_store_refused" {
  command = plan

  variables {
    db_home = "own"
  }

  expect_failures = [var.db_home]
}

run "bad_db_home_refused" {
  command = plan

  variables {
    db_home = "separate"
  }

  expect_failures = [var.db_home]
}
