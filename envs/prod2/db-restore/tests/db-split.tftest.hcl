# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B5b: the split's prune / flush tasks per product present in the data
# stack, each product with its own execution role (its secrets and images only), and a run-config with one network per
# task family (no top-level subnets / securityGroups). Mock provider: no AWS call, no state. From the repo root:
#   docker run --rm -v "$PWD":/w -w /w/envs/prod2/db-restore --entrypoint sh hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/db-split.tftest.hcl'
#
# Remote states are mocked: network (B1 output), data (B2 outputs) and registry. There is NO compute state here (X5).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:UNMOCKED-xxxxxx" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/mocked" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:127214190346:log-group:/gkoi/prod2/ecs/db-restore" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::gkoi-prod2-db-transit-127214190346", id = "gkoi-prod2-db-transit-127214190346" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:task-definition/x:1", revision = 1 }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = {
        ci-postgres = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/ci-postgres"
        ci-aws-cli  = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/ci-aws-cli"
        fm-api      = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/fm-api"
        engine-api  = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/engine-api"
        cms-server  = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/cms-server"
      }
    }
  }
}
override_data {
  target = data.aws_secretsmanager_secret.split_app_pw["fm"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-FmFmFm" }
}
override_data {
  target = data.aws_secretsmanager_secret.split_app_pw["cms"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-CmCmCm" }
}
override_data {
  target = data.aws_secretsmanager_secret.split_app_pw["engine"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-EnEnEn" }
}
# data as TODAY after B2 is applied with defaults: no product store yet.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
      db_port              = 5432
      db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
      valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
      product_db           = {}
      product_valkey       = {}
    }
  }
}

# --- No store yet: nothing new, only the run-config changes shape ------------------------------------------------
run "no_products_adds_nothing" {
  command = apply

  assert {
    condition     = length(aws_ecs_task_definition.prune) == 0 && length(aws_ecs_task_definition.flush) == 0 && length(aws_iam_role.split_exec) == 0 && length(aws_iam_role_policy.split_exec) == 0
    error_message = "with no product store: no prune / flush task and no split exec role"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value)))) == jsonencode(["bucket", "cluster", "families", "flush_families", "log_group", "networks", "prune_families"])
    error_message = "the run-config keys are exactly bucket, cluster, families, flush_families, log_group, networks, prune_families (no top-level subnets / securityGroups)"
  }
  assert {
    condition = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks) == jsonencode({
      "gkoi-prod2-db-restore-cms"    = { assignPublicIp = "DISABLED", securityGroups = ["sg-tasks"], subnets = ["subnet-p1", "subnet-p2"] }
      "gkoi-prod2-db-restore-engine" = { assignPublicIp = "DISABLED", securityGroups = ["sg-tasks"], subnets = ["subnet-p1", "subnet-p2"] }
      "gkoi-prod2-db-restore-fm"     = { assignPublicIp = "DISABLED", securityGroups = ["sg-tasks"], subnets = ["subnet-p1", "subnet-p2"] }
    })
    error_message = "the restore families keep the shared tasks SG until B8, one networks entry per family"
  }
}

# --- fm (managed master) and trial (snapshot master) present -----------------------------------------------------
run "fm_and_trial" {
  command = apply

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
        valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
        product_db = {
          fm    = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
          trial = { instance_id = "gkoi-prod2-pg-trial", endpoint = "gkoi-prod2-pg-trial.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-trial", master_secret_arn = null }
        }
        product_valkey = {
          fm    = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-VkFmFm", security_group_id = "sg-vk-fm", member_clusters = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"] }
          trial = { id = "gkoi-prod2-valkey-trial", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/trial/valkey-VkTrTr", security_group_id = "sg-vk-trial", member_clusters = ["gkoi-prod2-valkey-trial-001", "gkoi-prod2-valkey-trial-002"] }
        }
      }
    }
  }

  assert {
    condition     = jsonencode(sort([for t in aws_ecs_task_definition.prune : t.family])) == jsonencode(["gkoi-prod2-db-prune-fm", "gkoi-prod2-db-prune-trial"])
    error_message = "gkoi-prod2-db-prune-fm and -trial exist, nothing else"
  }
  assert {
    condition     = jsonencode(sort([for t in aws_ecs_task_definition.flush : t.family])) == jsonencode(["gkoi-prod2-valkey-flush-fm", "gkoi-prod2-valkey-flush-trial"])
    error_message = "gkoi-prod2-valkey-flush-fm and -trial exist, nothing else"
  }
  assert {
    condition     = jsonencode(sort([for r in aws_iam_role.split_exec : r.name])) == jsonencode(["gkoi-prod2-exec-db-split-fm", "gkoi-prod2-exec-db-split-trial"])
    error_message = "one exec role per present product: gkoi-prod2-exec-db-split-fm and -trial"
  }
  assert {
    condition = alltrue([for f in ["gkoi-prod2-db-prune-fm", "gkoi-prod2-valkey-flush-fm", "gkoi-prod2-db-prune-trial", "gkoi-prod2-valkey-flush-trial"] :
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks[f]) == jsonencode({ assignPublicIp = "DISABLED", securityGroups = ["sg-tasks", "sg-prod-fm"], subnets = ["subnet-p1", "subnet-p2"] })
    ])
    error_message = "networks[<fm and trial prune/flush family>].securityGroups = [shared, fm product SG] (trial runs as fm)"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).prune_families) == jsonencode({ fm = "gkoi-prod2-db-prune-fm", trial = "gkoi-prod2-db-prune-trial" }) && jsonencode(jsondecode(aws_ssm_parameter.run_config.value).flush_families) == jsonencode({ fm = "gkoi-prod2-valkey-flush-fm", trial = "gkoi-prod2-valkey-flush-trial" })
    error_message = "the run-config names the prune / flush families per product"
  }
  # the fm exec role: exactly its own secrets, no cms / engine / stats ARN
  assert {
    condition = jsonencode(sort(one([for s in jsondecode(aws_iam_role_policy.split_exec["fm"].policy).Statement : s.Resource if s.Sid == "OwnSecrets"]))) == jsonencode(sort([
      "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd",
      "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx",
      "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-FmFmFm",
      "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx",
      "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-VkFmFm",
    ]))
    error_message = "the fm exec role reads exactly: old master, fm new master, fm app password, old Valkey, fm Valkey"
  }
  assert {
    condition     = length(regexall("cms|engine|stats|trial", aws_iam_role_policy.split_exec["fm"].policy)) == 0
    error_message = "the fm exec role names no cms / engine / stats / trial resource"
  }
  assert {
    condition     = jsonencode(one([for s in jsondecode(aws_iam_role_policy.split_exec["fm"].policy).Statement : s.Resource if s.Sid == "EcrPullOwnImages"])) == jsonencode(["arn:aws:ecr:us-west-2:127214190346:repository/gkoi/ci-postgres", "arn:aws:ecr:us-west-2:127214190346:repository/gkoi/fm-api"])
    error_message = "the fm exec role pulls gkoi/ci-postgres and gkoi/fm-api only"
  }
  # trial: no new master yet (null) -> its role does not list one, its prune task has no NEW_MASTER_*
  assert {
    condition     = length(one([for s in jsondecode(aws_iam_role_policy.split_exec["trial"].policy).Statement : s.Resource if s.Sid == "OwnSecrets"])) == 4
    error_message = "trial (master not yet managed): old master, fm app password, old Valkey, trial Valkey"
  }
  assert {
    condition     = jsonencode(sort([for s in jsondecode(aws_ecs_task_definition.prune["trial"].container_definitions)[0].secrets : s.name])) == jsonencode(["APP_PASSWORD", "OLD_MASTER_PASSWORD", "OLD_MASTER_USER"])
    error_message = "trial prune: OLD_MASTER_* + APP_PASSWORD, no NEW_MASTER_* while the master is not managed"
  }
  assert {
    condition     = jsonencode(sort([for s in jsondecode(aws_ecs_task_definition.prune["fm"].container_definitions)[0].secrets : s.name])) == jsonencode(["APP_PASSWORD", "NEW_MASTER_PASSWORD", "NEW_MASTER_USER", "OLD_MASTER_PASSWORD", "OLD_MASTER_USER"])
    error_message = "fm prune: OLD_MASTER_*, NEW_MASTER_* and APP_PASSWORD"
  }
  assert {
    condition = jsonencode({ for e in jsondecode(aws_ecs_task_definition.prune["trial"].container_definitions)[0].environment : e.name => e.value }) == jsonencode({
      KEEP_DB    = "filemanager"
      KEEP_ROLE  = "filemanager_app"
      PGHOST_NEW = "gkoi-prod2-pg-trial.x.us-west-2.rds.amazonaws.com"
      PGHOST_OLD = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
      PGPORT     = "5432"
      PGPORT_OLD = "5432"
      PGSSLMODE  = "require"
      PRODUCT    = "trial"
    })
    error_message = "trial prune env: keeps filemanager / filemanager_app, new host = the trial instance, no MODE"
  }
  assert {
    condition     = jsondecode(aws_ecs_task_definition.prune["fm"].container_definitions)[0].image == "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/ci-postgres@sha256:0000000000000000000000000000000000000000000000000000000000000001"
    error_message = "the prune image is gkoi/ci-postgres by digest"
  }
  assert {
    condition     = startswith(jsondecode(aws_ecs_task_definition.flush["fm"].container_definitions)[0].image, "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/fm-api@sha256:") && jsondecode(aws_ecs_task_definition.flush["trial"].container_definitions)[0].image == jsondecode(aws_ecs_task_definition.flush["fm"].container_definitions)[0].image
    error_message = "the fm and trial flush tasks run the released fm-api image by digest"
  }
  assert {
    condition = jsonencode([for s in jsondecode(aws_ecs_task_definition.flush["fm"].container_definitions)[0].secrets : s]) == jsonencode([
      { name = "OLD_URL", valueFrom = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx:url::" },
      { name = "NEW_URL", valueFrom = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-VkFmFm:url::" },
    ]) && { for e in jsondecode(aws_ecs_task_definition.flush["fm"].container_definitions)[0].environment : e.name => e.value }["OWN_DB"] == "1"
    error_message = "fm flush: OLD_URL / NEW_URL from the two Valkey secrets' url key, OWN_DB 1"
  }
  assert {
    condition     = alltrue([for t in concat(values(aws_ecs_task_definition.prune), values(aws_ecs_task_definition.flush)) : t.task_role_arn == null])
    error_message = "the prune / flush tasks have no task role (the scripts make no AWS call)"
  }
  # SF1: the prune guard's test switch is never set by Terraform, and every PGHOST_NEW passes the guard
  # (PRODUCT = the key, host starts gkoi-prod2-pg-<key>.); EXPECT_EXTRA_ROLES (local proof only) is never set either.
  assert {
    condition = alltrue(flatten([for t in concat(values(aws_ecs_task_definition.prune), values(aws_ecs_task_definition.flush)) : [
      for e in jsondecode(t.container_definitions)[0].environment : !contains(["PRUNE_TEST_ALLOW_LOCAL", "EXPECT_EXTRA_ROLES"], e.name)
    ]]))
    error_message = "no prune / flush task sets PRUNE_TEST_ALLOW_LOCAL or EXPECT_EXTRA_ROLES"
  }
  assert {
    condition = alltrue([for k, t in aws_ecs_task_definition.prune :
      { for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }["PRODUCT"] == k &&
      startswith({ for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }["PGHOST_NEW"], "gkoi-prod2-pg-${k}.")
    ])
    error_message = "each prune task's PRODUCT is its key and its PGHOST_NEW starts gkoi-prod2-pg-<key>. (prune.sh refuses anything else)"
  }
  assert {
    condition     = alltrue([for t in values(aws_ecs_task_definition.prune) : strcontains(jsondecode(t.container_definitions)[0].command[0], "guard_new_host") && strcontains(jsondecode(t.container_definitions)[0].command[0], "gkoi-prod2-pg-$PRODUCT")])
    error_message = "the prune command is the guarded prune.sh"
  }
}

# --- engine + cms: own DB numbers, own images, own roles ---------------------------------------------------------
run "engine_and_cms" {
  command = apply

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
        valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
        product_db = {
          cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = null }
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = null }
          stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.x", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
        }
        product_valkey = {
          cms    = { id = "gkoi-prod2-valkey-cms", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/valkey-VkCmCm", security_group_id = "sg-vk-cms", member_clusters = [] }
          engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-VkEnEn", security_group_id = "sg-vk-engine", member_clusters = [] }
        }
      }
    }
  }

  assert {
    condition     = jsonencode(sort(keys(aws_ecs_task_definition.prune))) == jsonencode(["cms", "engine"])
    error_message = "stats is not handled here (B6): prune tasks for cms and engine only"
  }
  assert {
    condition     = { for e in jsondecode(aws_ecs_task_definition.flush["engine"].container_definitions)[0].environment : e.name => e.value }["OWN_DB"] == "0" && { for e in jsondecode(aws_ecs_task_definition.flush["cms"].container_definitions)[0].environment : e.name => e.value }["OWN_DB"] == "2"
    error_message = "engine keeps db 0, cms keeps db 2"
  }
  assert {
    condition     = startswith(jsondecode(aws_ecs_task_definition.flush["engine"].container_definitions)[0].image, "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/engine-api@sha256:") && startswith(jsondecode(aws_ecs_task_definition.flush["cms"].container_definitions)[0].image, "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/cms-server@sha256:")
    error_message = "engine flushes with engine-api, cms with cms-server"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["gkoi-prod2-db-prune-cms"].securityGroups) == jsonencode(["sg-tasks", "sg-prod-cms"]) && jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["gkoi-prod2-valkey-flush-engine"].securityGroups) == jsonencode(["sg-tasks", "sg-prod-engine"])
    error_message = "each product runs under [shared, its own product SG]"
  }
  assert {
    condition     = length(regexall("fm|filemanager|stats|trial", aws_iam_role_policy.split_exec["engine"].policy)) == 0 && length(regexall("engine|mikaido|fm/|filemanager|stats|trial", aws_iam_role_policy.split_exec["cms"].policy)) == 0
    error_message = "the engine and cms exec roles name no other product's resource"
  }
  # SF1: the prune guard's test switch is never set by Terraform, and every PGHOST_NEW passes the guard
  # (PRODUCT = the key, host starts gkoi-prod2-pg-<key>.); EXPECT_EXTRA_ROLES (local proof only) is never set either.
  assert {
    condition = alltrue(flatten([for t in concat(values(aws_ecs_task_definition.prune), values(aws_ecs_task_definition.flush)) : [
      for e in jsondecode(t.container_definitions)[0].environment : !contains(["PRUNE_TEST_ALLOW_LOCAL", "EXPECT_EXTRA_ROLES"], e.name)
    ]]))
    error_message = "no prune / flush task sets PRUNE_TEST_ALLOW_LOCAL or EXPECT_EXTRA_ROLES"
  }
  assert {
    condition = alltrue([for k, t in aws_ecs_task_definition.prune :
      { for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }["PRODUCT"] == k &&
      startswith({ for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }["PGHOST_NEW"], "gkoi-prod2-pg-${k}.")
    ])
    error_message = "each prune task's PRODUCT is its key and its PGHOST_NEW starts gkoi-prod2-pg-<key>. (prune.sh refuses anything else)"
  }
  assert {
    condition     = alltrue([for t in values(aws_ecs_task_definition.prune) : strcontains(jsondecode(t.container_definitions)[0].command[0], "guard_new_host") && strcontains(jsondecode(t.container_definitions)[0].command[0], "gkoi-prod2-pg-$PRODUCT")])
    error_message = "the prune command is the guarded prune.sh"
  }
}

# --- a store without its product SG (network not applied with B1): the plan stops --------------------------------
run "missing_product_sg_stops" {
  command = plan

  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
        ecs_tasks_security_group_id     = "sg-tasks"
        product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine" }
      }
    }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
        valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
        product_db = {
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        }
        product_valkey = {}
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.prune]
}
