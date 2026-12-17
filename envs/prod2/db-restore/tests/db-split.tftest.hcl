# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 revision 5 (R5.3) in db-restore: the copy task per product present in the
# data stack (both hosts, the app password + the NEW master only, the shared + product SGs), the engine's Valkey key
# carry, each with its own execution role, and a run-config with one network per family. The Lightsail-era restore
# tasks are gone. Mock provider: no AWS call, no state. From the repo root:
#   docker run --rm -v "$PWD":/w -w /w/envs/prod2/db-restore --entrypoint sh hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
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

override_data {
  target = data.aws_secretsmanager_secret.engine_redis_url[0]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/REDIS_URL-RdUrLx" }
}
# data as TODAY: no product store yet.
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

# --- No store yet: no task, no role; the run-config has the copy / keys shape, empty ----------------------------
run "no_products_adds_nothing" {
  command = apply

  assert {
    condition     = length(aws_ecs_task_definition.copy) == 0 && length(aws_ecs_task_definition.keys) == 0 && length(aws_iam_role.split_exec) == 0 && length(aws_iam_role.keys_exec) == 0
    error_message = "with no product store: no copy / keys task and no split exec role"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value)))) == jsonencode(["cluster", "copy_families", "homes", "keys_families", "log_group", "networks"]) && jsonencode(jsondecode(aws_ssm_parameter.run_config.value).homes) == jsonencode({ cms = "shared", engine = "shared", fm = "shared" })
    error_message = "the run-config keys are exactly cluster, copy_families, homes, keys_families, log_group, networks (no restore / prune / flush families, no bucket); homes = envs/prod2/db-home.json (all shared)"
  }
  assert {
    condition     = length(jsondecode(aws_ssm_parameter.run_config.value).networks) == 0
    error_message = "no family, no network (the Lightsail-era restore families are gone)"
  }
}

# --- fm only (Stage A can build one product at a time) ----------------------------------------------------------
run "fm_only" {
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
          fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
        }
        product_valkey = {
          fm = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-VkFmFm", security_group_id = "sg-vk-fm", member_clusters = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"] }
        }
      }
    }
  }

  assert {
    condition     = jsonencode([for t in aws_ecs_task_definition.copy : t.family]) == jsonencode(["gkoi-prod2-db-copy-fm"]) && length(aws_ecs_task_definition.keys) == 0
    error_message = "exactly gkoi-prod2-db-copy-fm; no key carry without the engine Valkey"
  }
  assert {
    condition     = jsonencode([for r in aws_iam_role.split_exec : r.name]) == jsonencode(["gkoi-prod2-exec-db-split-fm"]) && aws_ecs_task_definition.copy["fm"].execution_role_arn == aws_iam_role.split_exec["fm"].arn
    error_message = "the fm copy runs under its own role gkoi-prod2-exec-db-split-fm"
  }
  # Both hosts: the OLD shared endpoint and the product's own NEW one.
  assert {
    condition = jsonencode({ for e in jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].environment : e.name => e.value }) == jsonencode({
      DB_HOME    = "shared"
      DB_NAME    = "filemanager"
      DB_ROLE    = "filemanager_app"
      PGHOST_NEW = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com"
      PGHOST_OLD = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
      PGPORT_NEW = "5432"
      PGPORT_OLD = "5432"
      PGSSLMODE  = "require"
      PRODUCT    = "fm"
      WORK       = "/work"
    })
    error_message = "the copy env: the product, its database + role, BOTH hosts, TLS, the work dir (no MODE, no COPY_TEST_ALLOW_LOCAL)"
  }
  # The secrets: the app's own password + the NEW master. NOT the OLD master.
  assert {
    condition = jsonencode({ for s in jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].secrets : s.name => s.valueFrom }) == jsonencode({
      APP_PASSWORD        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-FmFmFm"
      NEW_MASTER_PASSWORD = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx:password::"
      NEW_MASTER_USER     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx:username::"
    })
    error_message = "the copy secrets: APP_PASSWORD (the fm app secret) and the NEW fm master only"
  }
  assert {
    condition     = !strcontains(aws_ecs_task_definition.copy["fm"].container_definitions, "rds!db-old-OlDoLd") && !strcontains(aws_iam_role_policy.split_exec["fm"].policy, "rds!db-old-OlDoLd")
    error_message = "the OLD master secret is neither injected nor readable: the task cannot write to the shared instance as its master"
  }
  assert {
    condition     = jsonencode(sort(jsondecode(aws_iam_role_policy.split_exec["fm"].policy).Statement[3].Resource)) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-FmFmFm"]))
    error_message = "the fm role reads exactly its NEW master and its app password"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_iam_role_policy.split_exec["fm"].policy).Statement[1].Resource) == jsonencode(["arn:aws:ecr:us-west-2:127214190346:repository/gkoi/ci-postgres"])
    error_message = "the fm role pulls only gkoi/ci-postgres"
  }
  # The command: restore.sh (restore_db) + copy.sh, and nothing local-only.
  assert {
    condition = (
      strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], "restore_db() {")
      && strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], "guard_new_host")
      && strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], "default_transaction_read_only=on")
      && jsonencode(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].entryPoint) == jsonencode(["/bin/sh", "-c"])
    )
    error_message = "the copy command is restore.sh + copy.sh under /bin/sh -c"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].mountPoints) == jsonencode([{ containerPath = "/work", readOnly = false, sourceVolume = "work" }])
    error_message = "the dump lives on the task's own volume at /work"
  }
  # The task definition must stay under ECS's 64 KiB: the embedded scripts go without their comment lines.
  assert {
    condition     = length(aws_ecs_task_definition.copy["fm"].container_definitions) < 56000 && !strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], "\n#") && strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], "do_fence()")
    error_message = "the copy task definition is ${length(aws_ecs_task_definition.copy["fm"].container_definitions)} characters: it must stay well under 64 KiB, comment lines stripped, the whole script kept"
  }
  # The network: shared tasks SG (the OLD stores) + the fm product SG (its NEW stores).
  assert {
    condition = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["gkoi-prod2-db-copy-fm"]) == jsonencode({
      assignPublicIp = "DISABLED", securityGroups = ["sg-tasks", "sg-prod-fm"], subnets = ["subnet-p1", "subnet-p2"]
    }) && jsonencode(jsondecode(aws_ssm_parameter.run_config.value).copy_families) == jsonencode({ fm = "gkoi-prod2-db-copy-fm" })
    error_message = "the fm copy's network is [shared tasks SG, fm product SG]; copy_families = { fm }"
  }
}

# --- all three: copy-cms / -engine / -fm and the engine key carry -------------------------------------------------
run "all_three_and_engine_keys" {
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
          cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-cms-CmSnEw" }
          engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.x", port = 5432, security_group_id = "sg-pg-engine", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-eng-EnGnEw" }
          fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
          stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.x", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-sta-StAtSx" }
        }
        product_valkey = {
          cms    = { id = "gkoi-prod2-valkey-cms", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/cms/valkey-VkCmCm", security_group_id = "sg-vk-cms", member_clusters = [] }
          engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-VkEnEn", security_group_id = "sg-vk-engine", member_clusters = [] }
          fm     = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-VkFmFm", security_group_id = "sg-vk-fm", member_clusters = [] }
        }
      }
    }
  }

  assert {
    condition     = jsonencode(sort([for t in aws_ecs_task_definition.copy : t.family])) == jsonencode(["gkoi-prod2-db-copy-cms", "gkoi-prod2-db-copy-engine", "gkoi-prod2-db-copy-fm"])
    error_message = "one copy task per app product (stats has its own in the stats stack)"
  }
  assert {
    condition     = jsonencode(sort([for r in aws_iam_role.split_exec : r.name])) == jsonencode(["gkoi-prod2-exec-db-split-cms", "gkoi-prod2-exec-db-split-engine", "gkoi-prod2-exec-db-split-fm"]) && aws_iam_role.keys_exec[0].name == "gkoi-prod2-exec-db-split-engine-keys"
    error_message = "one copy role per product plus the engine key carry's own role"
  }
  assert {
    condition     = alltrue([for p in ["cms", "engine", "fm"] : jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["gkoi-prod2-db-copy-${p}"].securityGroups) == jsonencode(["sg-tasks", "sg-prod-${p}"])])
    error_message = "every copy task: [shared tasks SG, its own product SG]"
  }
  assert {
    condition     = alltrue([for p in ["cms", "engine", "fm"] : { for e in jsondecode(aws_ecs_task_definition.copy[p].container_definitions)[0].environment : e.name => e.value }["PGHOST_NEW"] == "gkoi-prod2-pg-${p}.x"])
    error_message = "every copy task writes to its own product's instance"
  }
  # no product's role can read another product's secrets
  assert {
    condition = (
      !strcontains(aws_iam_role_policy.split_exec["cms"].policy, "rds!db-eng") && !strcontains(aws_iam_role_policy.split_exec["cms"].policy, "rds!db-fm") && !strcontains(aws_iam_role_policy.split_exec["cms"].policy, "POSTGRES_APP_PASSWORD")
      && !strcontains(aws_iam_role_policy.split_exec["engine"].policy, "rds!db-cms") && !strcontains(aws_iam_role_policy.split_exec["engine"].policy, "valkey")
      && !strcontains(aws_iam_role_policy.split_exec["fm"].policy, "rds!db-eng") && !strcontains(aws_iam_role_policy.split_exec["fm"].policy, "DB_PASSWORD")
    )
    error_message = "a copy role reads only its own product's secrets (and never a Valkey URL)"
  }
  # the key carry: the engine image by digest, the two Valkey URLs, the engine network
  assert {
    condition     = endswith(jsondecode(aws_ecs_task_definition.keys[0].container_definitions)[0].image, "/gkoi/engine-api@${jsondecode(file("../releases/mikaido.json")).images["engine-api"].digest}")
    error_message = "the key carry runs the released engine-api image, by digest"
  }
  assert {
    condition = jsonencode({ for s in jsondecode(aws_ecs_task_definition.keys[0].container_definitions)[0].secrets : s.name => s.valueFrom }) == jsonencode({
      NEW_URL = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-VkEnEn:url::"
      OLD_URL = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/REDIS_URL-RdUrLx"
    })
    error_message = "the key carry reads OLD_URL = the engine's OWN REDIS_URL (with its db number, audit N9) and NEW_URL (the engine store's url) and nothing else"
  }
  assert {
    condition     = jsonencode(sort(jsondecode(aws_iam_role_policy.keys_exec[0].policy).Statement[3].Resource)) == jsonencode(sort(["arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/REDIS_URL-RdUrLx", "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-VkEnEn"])) && jsonencode(jsondecode(aws_iam_role_policy.keys_exec[0].policy).Statement[1].Resource) == jsonencode(["arn:aws:ecr:us-west-2:127214190346:repository/gkoi/engine-api"])
    error_message = "the key role reads only the engine REDIS_URL secret and the engine store's URL secret, and pulls only engine-api"
  }
  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.keys[0].container_definitions)[0].command[0], "relay:registry:draining") && !strcontains(lower(jsondecode(aws_ecs_task_definition.keys[0].container_definitions)[0].command[0]), "flushdb(")
    error_message = "the key carry is valkey-keys.sh (the two keys; no flush)"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).keys_families) == jsonencode({ engine = "gkoi-prod2-valkey-keys-engine" }) && jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks["gkoi-prod2-valkey-keys-engine"].securityGroups) == jsonencode(["sg-tasks", "sg-prod-engine"])
    error_message = "keys_families = { engine }; its network is [shared tasks SG, engine product SG]"
  }
}

# --- refusals ----------------------------------------------------------------------------------------------------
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
        product_db           = { fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" } }
        product_valkey       = {}
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.copy]
}

run "no_new_master_stops" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
        valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
        product_db           = { fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null } }
        product_valkey       = {}
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.copy]
}

run "new_endpoint_is_the_shared_one_stops" {
  command = plan

  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        db_endpoint          = "gkoi-prod2-pg.x.us-west-2.rds.amazonaws.com"
        db_port              = 5432
        db_master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-old-OlDoLd"
        valkey_secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/valkey-VkOlDx"
        product_db           = { fm = { instance_id = "gkoi-prod2-pg-fm", endpoint = "GKOI-prod2-pg.x.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" } }
        product_valkey       = {}
      }
    }
  }

  expect_failures = [aws_ecs_task_definition.copy]
}

# --- audit M3: the SWITCHED fact. A product flipped to "own" in db-home.json reaches its copy task as DB_HOME = own
# (copy.sh then refuses copy / trial / settings / ready / reset) and the run-config's homes (the tool refuses too).
run "fm_switched_carries_db_home_own" {
  command = apply

  variables {
    db_home = { cms = "shared", engine = "shared", fm = "own" }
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
          cms = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.x", port = 5432, security_group_id = "sg-pg-cms", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-cms-CmSnEw" }
          fm  = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.x", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-fm-NeWfMx" }
        }
        product_valkey = {}
      }
    }
  }

  assert {
    condition     = { for e in jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].environment : e.name => e.value }["DB_HOME"] == "own" && { for e in jsondecode(aws_ecs_task_definition.copy["cms"].container_definitions)[0].environment : e.name => e.value }["DB_HOME"] == "shared"
    error_message = "DB_HOME follows the switch per product: fm own, cms shared"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.run_config.value).homes) == jsonencode({ cms = "shared", engine = "shared", fm = "own" })
    error_message = "the run-config's homes carry the switch for gkoi-db-split"
  }
}

run "db_home_bad_value_refused" {
  command = plan
  variables {
    db_home = { cms = "shared", engine = "mine", fm = "shared" }
  }
  expect_failures = [var.db_home]
}
