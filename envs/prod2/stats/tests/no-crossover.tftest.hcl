# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B6 after the old shared stores were retired (2026-12-18,
# docs/runbooks/RETIRE-OLD-SHARED-STORES.md): the stats app AND its one-off bootstrap on the stats OWN instance only
# (no db_home switch, no copy task, no rule on the old shared instance's SG), the 5432 rules to and from the own
# instance SG (X1) and app_parked (X2). Mock provider: no AWS call, no state. From the repo root:
#   docker run --rm --cpuset-cpus=2-31 -v "$PWD":/w -w /w/envs/prod2/stats --entrypoint sh hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'
#
# The remote states are mocked with the PROD output shapes after the retirement: data has product_db only.

# Pinned: tf-run.sh runs these tests on both sides of the move to Virginia.
variables {
  control_home = "usw2"
}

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

# Fixed ids for what the assertions name: the stats SGs and the DB_PASSWORD secret.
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
# The data state as on PROD after the retirement: the per-product stores only (another product's beside stats, so a
# wrong key would be caught).
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        fm    = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
        stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx" }
      }
      product_valkey = {}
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
# (1) The app and the bootstrap on the stats own instance; its own master only; the four 5432 rules; nothing on the
# old shared instance's SG; no copy task, no copy role.
# ---------------------------------------------------------------------------------------------------------------
run "stats_on_its_own_instance" {
  command = apply
  variables {
    app_parked = false
  }

  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify"
    error_message = "the app URL host is the stats own instance: ${module.stack[0].app_env.STATS_DATABASE_URL}"
  }
  assert {
    condition     = module.stack[0].no_crossover.db_endpoint == "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com" && module.stack[0].no_crossover.bootstrap_pghost == "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com" && module.stack[0].no_crossover.bootstrap_master_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx"
    error_message = "the bootstrap targets the own instance with its RDS-managed master"
  }
  assert {
    condition = jsonencode({ for s in jsondecode(module.stack[0].container_definitions.bootstrap)[0].secrets : s.name => s.valueFrom }) == jsonencode({
      PGPASSWORD         = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx:password::"
      PGUSER             = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx:username::"
      STATS_APP_PASSWORD = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"
    })
    error_message = "the bootstrap's secrets: the own master + DB_PASSWORD"
  }
  assert {
    condition     = jsonencode(sort(keys(module.stack[0].exec_secrets))) == jsonencode(["statd", "stats-app", "stats-db-bootstrap"]) && jsonencode(module.stack[0].exec_secrets["stats-db-bootstrap"]) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-5555-StAtSx", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-DbPwDb"]))
    error_message = "three execution roles (no copy role); the bootstrap reads the own master + DB_PASSWORD only: ${jsonencode(module.stack[0].exec_secrets)}"
  }
  assert {
    condition     = !contains(keys(module.stack[0].no_crossover), "copy") && !contains(keys(module.stack[0].no_crossover), "db_home")
    error_message = "no copy task and no db_home switch"
  }
  # X1: 5432 OUT from the app and bootstrap SGs to the own instance SG, and IN on it from them.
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
    condition = jsonencode(module.stack[0].shared_touch) == jsonencode({
      "alb-sg sg-alb"                           = ["egress 8860 -> stats-app", "egress 8997 -> statd", "egress 8998 -> statd"]
      "https-listener gkoi-prod2-alb:443"       = ["certificate stats-origin.gkoi.com", "rule 500", "rule 501", "rule 502", "rule 503", "rule 504", "rule 505", "rule 506", "rule 507", "rule 509"]
      "internal-alb gkoi-prod2-engine-internal" = ["listener 8860"]
      "internal-alb-sg sg-internal-alb"         = ["egress 8860 -> stats-app", "ingress 8860 <- statd"]
      "rds-stats-sg sg-pg-stats"                = ["ingress 5432 <- stats-app", "ingress 5432 <- stats-db-bootstrap"]
    })
    error_message = "objects other stacks own: no rule on the old shared RDS SG: ${jsonencode(module.stack[0].shared_touch)}"
  }
  # The bootstrap script no longer refuses a product's own instance (it runs there now) and never names the old one.
  assert {
    condition     = !strcontains(module.stack[0].container_definitions.bootstrap, "gkoi-prod2-pg-*)") && !strcontains(module.stack[0].container_definitions.bootstrap, "gkoi-prod2-pg.")
    error_message = "the bootstrap script carries no shared-instance-only guard"
  }
  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 1, stats-app = 1 }) && output.services.statd.running && output.services["stats-app"].running
    error_message = "one task each: ${jsonencode(module.stack[0].no_crossover.capacity)}"
  }
}

# (The bootstrap's precondition — the own instance's managed master must exist — lives in the stack module; terraform
# test cannot expect a failure from a module's resource, so it is not exercised here.)

# ---------------------------------------------------------------------------------------------------------------
# (2) X2: app_parked holds ONLY the app at 0; statd keeps its tasks.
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
# (3) parked: both at 0, as today (with or without app_parked).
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
