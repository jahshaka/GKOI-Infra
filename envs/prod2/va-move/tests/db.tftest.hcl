# Offline checks of va-move's database and Valkey tasks (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10): mock providers, no AWS call, no
# state. The scripts themselves are proven in tools/tests/move-db/run.sh.

mock_provider "aws" {
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-s3use1" }
  }
}

mock_provider "aws" {
  alias = "usw2"
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-home"
      home_cidr               = "10.60.0.0/16"
      home_private_subnet_ids = ["subnet-p1", "subnet-p2"]
      home_private_cidrs      = ["10.60.128.0/20", "10.60.144.0/20"]
      edge_cidrs              = { usw2 = "10.10.0.0/16", euc1 = "10.20.0.0/16", use1 = "10.30.0.0/16", apne1 = "10.40.0.0/16", apse1 = "10.50.0.0/16" }
      cluster_name            = "gkoi-prod2"
      cluster_arn             = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}

override_data {
  target = data.terraform_remote_state.va_data
  values = {
    outputs = {
      product_db = {
        cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-new-pg-cms", master_secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-cms" }
        engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-new-pg-engine", master_secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-engine" }
        fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-new-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-fm" }
        stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-new-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-stats" }
      }
      product_valkey = {
        cms    = { id = "gkoi-prod2-valkey-cms", secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:new-valkey-cms", security_group_id = "sg-new-vk-cms", member_clusters = [] }
        engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:new-valkey-engine", security_group_id = "sg-new-vk-engine", member_clusters = [] }
        fm     = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:new-valkey-fm", security_group_id = "sg-new-vk-fm", member_clusters = [] }
      }
    }
  }
}

override_data {
  target = data.terraform_remote_state.old_data
  values = {
    outputs = {
      product_db = {
        cms    = { instance_id = "gkoi-prod2-pg-cms", endpoint = "gkoi-prod2-pg-cms.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-old-pg-cms", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-OLD-cms" }
        engine = { instance_id = "gkoi-prod2-pg-engine", endpoint = "gkoi-prod2-pg-engine.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-old-pg-engine", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-OLD-engine" }
        fm     = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-old-pg-fm", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-OLD-fm" }
        stats  = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-old-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-OLD-stats" }
      }
      product_valkey = {
        cms    = { id = "gkoi-prod2-valkey-cms", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:OLD-valkey-cms", security_group_id = "sg-old-vk-cms", member_clusters = [] }
        engine = { id = "gkoi-prod2-valkey-engine", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:OLD-valkey-engine", security_group_id = "sg-old-vk-engine", member_clusters = [] }
        fm     = { id = "gkoi-prod2-valkey-fm", secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:OLD-valkey-fm", security_group_id = "sg-old-vk-fm", member_clusters = [] }
      }
    }
  }
}

override_data {
  target = data.aws_secretsmanager_secret.app_pw["cms"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-cms" }
}
override_data {
  target = data.aws_secretsmanager_secret.app_pw["engine"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-engine" }
}
override_data {
  target = data.aws_secretsmanager_secret.app_pw["fm"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-fm" }
}
override_data {
  target = data.aws_secretsmanager_secret.app_pw["stats"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-stats" }
}
override_data {
  target = data.aws_secretsmanager_secret.engine_old_url
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:engine-old-url" }
}

# One security group and one role per product, told apart by these ids.
override_resource {
  target = aws_security_group.db["cms"]
  values = { id = "sg-move-cms" }
}
override_resource {
  target = aws_security_group.db["engine"]
  values = { id = "sg-move-engine" }
}
override_resource {
  target = aws_security_group.db["fm"]
  values = { id = "sg-move-fm" }
}
override_resource {
  target = aws_security_group.db["stats"]
  values = { id = "sg-move-stats" }
}
override_resource {
  target = aws_iam_role.db_exec["db-cms"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/db-cms" }
}
override_resource {
  target = aws_iam_role.db_exec["db-engine"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/db-engine" }
}
override_resource {
  target = aws_iam_role.db_exec["db-fm"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/db-fm" }
}
override_resource {
  target = aws_iam_role.db_exec["db-stats"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/db-stats" }
}
override_resource {
  target = aws_iam_role.db_exec["valkey-cms"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/valkey-cms" }
}
override_resource {
  target = aws_iam_role.db_exec["valkey-engine"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/valkey-engine" }
}
override_resource {
  target = aws_iam_role.db_exec["valkey-fm"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/valkey-fm" }
}

run "four_copy_tasks_each_with_its_own_hosts_and_secrets" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = jsonencode([for p, t in aws_ecs_task_definition.copy : t.family]) == jsonencode(["gkoi-prod2-move-db-cms", "gkoi-prod2-move-db-engine", "gkoi-prod2-move-db-fm", "gkoi-prod2-move-db-stats"])
    error_message = "One copy task per product, four in all."
  }
  assert {
    condition = alltrue([for p, t in aws_ecs_task_definition.copy : jsonencode({ for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }) == jsonencode({
      CONTROL_HOME = "usw2"
      DB_NAME      = { cms = "aisolver_cms", engine = "mikaido", fm = "filemanager", stats = "stats" }[p]
      DB_ROLE      = { cms = "cms", engine = "mikaido_app", fm = "filemanager_app", stats = "stats_app" }[p]
      PGHOST_NEW   = "gkoi-prod2-pg-${p}.n.us-east-1.rds.amazonaws.com"
      PGHOST_OLD   = "gkoi-prod2-pg-${p}.o.us-west-2.rds.amazonaws.com"
      PGPORT_NEW   = "5432"
      PGPORT_OLD   = "5432"
      PGSSLMODE    = "require"
      PRODUCT      = p
      WORK         = "/work"
    })])
    error_message = "A copy task's environment: its own database, role and two hosts, TLS, the applied home; no MODE."
  }
  assert {
    condition = alltrue([for p, t in aws_ecs_task_definition.copy : jsonencode({ for s in jsondecode(t.container_definitions)[0].secrets : s.name => s.valueFrom }) == jsonencode({
      APP_PASSWORD        = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-${p}"
      NEW_MASTER_PASSWORD = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-${p}:password::"
      NEW_MASTER_USER     = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-${p}:username::"
    })])
    error_message = "A copy task gets its product's app password and its NEW master, nothing else."
  }
  assert {
    condition     = alltrue([for p, t in aws_ecs_task_definition.copy : t.execution_role_arn == "arn:aws:iam::127214190346:role/gkoi/db-${p}" && t.task_role_arn == null])
    error_message = "Each copy task runs under its own execution role, with no task role."
  }
  assert {
    condition     = alltrue([for t in aws_ecs_task_definition.copy : startswith(jsondecode(t.container_definitions)[0].image, "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/ci-postgres@sha256:")])
    error_message = "The copy runs gkoi/ci-postgres from us-east-1, by digest."
  }
  # The hosts are longer on AWS than here: the limit is 65536, the margin is wide.
  assert {
    condition     = alltrue([for t in aws_ecs_task_definition.copy : length(t.container_definitions) < 56000 && !strcontains(jsondecode(t.container_definitions)[0].command[0], "\n#")])
    error_message = "The copy task definition is ${length(aws_ecs_task_definition.copy["engine"].container_definitions)} characters: it must stay well under ECS's 64 KiB, comment lines stripped."
  }
  assert {
    condition     = alltrue([for f in ["restore_db() {", "guard_host() {", "do_create_empty() {", "do_fence() {", "default_transaction_read_only=on"] : strcontains(jsondecode(aws_ecs_task_definition.copy["fm"].container_definitions)[0].command[0], f)])
    error_message = "The command is the whole of restore.sh + copy.sh."
  }
}

run "roles_read_only_their_own_product" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = jsonencode([for r in aws_iam_role.db_exec : r.name]) == jsonencode([for k in ["db-cms", "db-engine", "db-fm", "db-stats", "valkey-cms", "valkey-engine", "valkey-fm"] : "gkoi-prod2-exec-move-${k}-use1"])
    error_message = "Seven execution roles, names ending in -use1 (IAM is global)."
  }
  assert {
    condition = alltrue([for p in ["cms", "engine", "fm", "stats"] : jsonencode(jsondecode(aws_iam_role_policy.db_exec["db-${p}"].policy).Statement[3].Resource) == jsonencode([
      "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-${p}", "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-new-${p}",
    ])])
    error_message = "A copy role reads its own app password and its own NEW master only."
  }
  assert {
    condition = (
      jsonencode(jsondecode(aws_iam_role_policy.db_exec["valkey-engine"].policy).Statement[3].Resource) == jsonencode(["arn:aws:secretsmanager:us-east-1:127214190346:secret:new-valkey-engine", "arn:aws:secretsmanager:us-east-1:127214190346:secret:engine-old-url"])
      && alltrue([for p in ["cms", "fm"] : jsonencode(jsondecode(aws_iam_role_policy.db_exec["valkey-${p}"].policy).Statement[3].Resource) == jsonencode(["arn:aws:secretsmanager:us-east-1:127214190346:secret:new-valkey-${p}"])])
    )
    error_message = "A Valkey role reads its own NEW store's secret; the engine's also the OLD address."
  }
  assert {
    condition     = alltrue([for r in aws_iam_role_policy.db_exec : !strcontains(r.policy, "us-west-2") && !strcontains(r.policy, "OLD") && length(jsondecode(r.policy).Statement) == 4])
    error_message = "No role reaches us-west-2 or an old master secret."
  }
  assert {
    condition     = alltrue([for k, r in aws_iam_role_policy.db_exec : jsondecode(r.policy).Statement[1].Resource == "arn:aws:ecr:us-east-1:127214190346:repository/gkoi/${startswith(k, "db-") ? "ci-postgres" : "engine-api"}"])
    error_message = "A role pulls its one image only."
  }
}

run "valkey_tasks" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = jsonencode({ for p, t in aws_ecs_task_definition.valkey : p => [for s in jsondecode(t.container_definitions)[0].secrets : s.name] }) == jsonencode({ cms = ["NEW_URL"], engine = ["NEW_URL", "OLD_URL"], fm = ["NEW_URL"] })
    error_message = "Three Valkey tasks (stats has none); only the engine's knows an old address."
  }
  assert {
    condition     = strcontains(jsondecode(aws_ecs_task_definition.valkey["engine"].container_definitions)[0].command[0], "const KEYS = [\"engine:golive:start-mode\"];")
    error_message = "Exactly one key is carried."
  }
  assert {
    condition     = data.aws_ecr_image.engine_api.image_digest != "" && local.engine_api_digest == jsondecode(file("../releases/mikaido.json")).images["engine-api"].digest
    error_message = "The Valkey tasks run the pinned engine-api image."
  }
}

run "the_old_side_gets_ten_rules_and_nothing_else" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode({ for k, r in aws_vpc_security_group_ingress_rule.old : k => "${r.security_group_id} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}" }) == jsonencode(merge(
      { for x in setproduct(["cms", "engine", "fm", "stats"], ["10.60.128.0/20", "10.60.144.0/20"]) : "pg-${x[0]} ${x[1]}" => "sg-old-pg-${x[0]} 5432-5432 ${x[1]}" },
      { for c in ["10.60.128.0/20", "10.60.144.0/20"] : "valkey-engine ${c}" => "sg-old-vk-engine 6379-6379 ${c}" },
    ))
    error_message = "The four OLD Postgres groups and the old engine Valkey group admit the two new private subnets, nothing more."
  }
  # The us-west-2 provider appears on that one resource in the whole stack.
  assert {
    condition     = sum([for f in fileset(path.module, "*.tf") : length(regexall("provider\\s*=\\s*aws\\.usw2", file("${path.module}/${f}"))) if f != "efs.tf"]) == 1
    error_message = "One resource uses the us-west-2 provider: the ingress rules."
  }
}

run "the_new_side_admits_each_product_to_its_own_stores" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = alltrue([for p, r in aws_vpc_security_group_ingress_rule.new_pg : r.security_group_id == "sg-new-pg-${p}" && r.referenced_security_group_id == "sg-move-${p}" && r.from_port == 5432 && r.to_port == 5432]) && length(aws_vpc_security_group_ingress_rule.new_pg) == 4
    error_message = "A NEW Postgres admits its own product's copy group only."
  }
  assert {
    condition     = alltrue([for p, r in aws_vpc_security_group_ingress_rule.new_valkey : r.security_group_id == "sg-new-vk-${p}" && r.referenced_security_group_id == "sg-move-${p}" && r.from_port == 6379 && r.to_port == 6379]) && length(aws_vpc_security_group_ingress_rule.new_valkey) == 3
    error_message = "A NEW Valkey admits its own product's copy group only."
  }
  assert {
    condition = jsonencode(sort([for r in aws_vpc_security_group_egress_rule.db : "${r.security_group_id} ${r.from_port} ${r.cidr_ipv4}"])) == jsonencode(sort(concat(
      flatten([for p in ["cms", "engine", "fm", "stats"] : ["sg-move-${p} 443 10.60.0.0/16", "sg-move-${p} 5432 10.10.0.0/16", "sg-move-${p} 5432 10.60.0.0/16"]]),
      [for p in ["cms", "engine", "fm"] : "sg-move-${p} 6379 10.60.0.0/16"], ["sg-move-engine 6379 10.10.0.0/16"],
    )))
    error_message = "Out: Postgres on both sides, HTTPS inside the new VPC, Valkey on the new side, the engine's also on the old side."
  }
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.db_s3) == 4 && alltrue([for r in aws_vpc_security_group_egress_rule.db_s3 : r.prefix_list_id == "pl-s3use1" && r.from_port == 443])
    error_message = "HTTPS to S3 in us-east-1 for the image layers."
  }
}

run "the_run_config_and_the_markers" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode(jsondecode(aws_ssm_parameter.db_run_config.value)) == jsonencode({
      home            = "usw2"
      target_region   = "us-east-1"
      cluster_arn     = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
      log_group       = "/gkoi/prod2/ecs/move-db"
      subnets         = ["subnet-p1", "subnet-p2"]
      security_groups = { for p in ["cms", "engine", "fm", "stats"] : p => "sg-move-${p}" }
      families = {
        copy = { for p in ["cms", "engine", "fm", "stats"] : p => "gkoi-prod2-move-db-${p}" }
        keys = { for p in ["cms", "engine", "fm"] : p => "gkoi-prod2-move-valkey-${p}" }
      }
      hosts = {
        old = { for p in ["cms", "engine", "fm", "stats"] : p => "gkoi-prod2-pg-${p}.o.us-west-2.rds.amazonaws.com:5432" }
        new = { for p in ["cms", "engine", "fm", "stats"] : p => "gkoi-prod2-pg-${p}.n.us-east-1.rds.amazonaws.com:5432" }
      }
    })
    error_message = "The run config is what tools/gkoi-move-db reads."
  }
  assert {
    condition     = aws_ssm_parameter.state.name == "/gkoi/prod2/move/state" && aws_ssm_parameter.state.value == "{}"
    error_message = "The markers start empty."
  }
}

run "the_applied_home_reaches_every_task" {
  command = apply
  variables { control_home = "use1" }

  assert {
    condition     = alltrue([for t in concat(values(aws_ecs_task_definition.copy), values(aws_ecs_task_definition.valkey)) : { for e in jsondecode(t.container_definitions)[0].environment : e.name => e.value }["CONTROL_HOME"] == "use1"]) && jsondecode(aws_ssm_parameter.db_run_config.value).home == "use1"
    error_message = "After the apply at S15 every task carries use1 and refuses to write."
  }
}

run "the_committed_switch_file_is_the_default" {
  command = plan

  assert {
    condition     = local.control_home == jsondecode(file("../control-home.json")).home
    error_message = "Without the variable the home comes from control-home.json."
  }
}

run "a_bad_home_is_refused" {
  command = plan
  variables { control_home = "euc1" }
  expect_failures = [aws_ssm_parameter.state]
}

run "swapped_sides_are_refused" {
  command = plan
  variables { control_home = "usw2" }
  override_data {
    target = data.terraform_remote_state.va_data
    values = {
      outputs = {
        product_db = { for p in ["cms", "engine", "fm", "stats"] : p => {
          instance_id = "x", endpoint = "gkoi-prod2-pg-${p}.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-x", master_secret_arn = "arn:x"
        } }
        product_valkey = { for p in ["cms", "engine", "fm"] : p => { id = "x", secret_arn = "arn:y", security_group_id = "sg-y", member_clusters = [] } }
      }
    }
  }
  expect_failures = [aws_ecs_task_definition.copy]
}
