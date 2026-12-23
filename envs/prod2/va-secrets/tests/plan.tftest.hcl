# Offline checks of va-secrets (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B3). Mock provider: no AWS call, no state. The names are
# compared with the stacks that own the us-west-2 secrets in tools/tests/move-secrets/run.sh.

mock_provider "aws" {
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/mock" }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-move-secrets" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-home"
      home_private_subnet_ids = ["subnet-p1", "subnet-p2"]
      cluster_name            = "gkoi-prod2"
      cluster_arn             = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}

run "every_secret_same_name_and_empty" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode({ for g, n in local.names.groups : g => length(n) }) == jsonencode({
      cms = 10, engine = 13, fm = 6, stats = 10, "edge-media" = 8, game = 2
    })
    error_message = "The groups' sizes differ from PROD's (preflight section 11, less the three valkey secrets)."
  }
  assert {
    condition     = length(aws_secretsmanager_secret.this) == 49 && alltrue([for n, s in aws_secretsmanager_secret.this : s.name == n])
    error_message = "49 secrets, each under its own us-west-2 name."
  }
  assert {
    condition     = length([for n in keys(aws_secretsmanager_secret.this) : n if endswith(n, "/valkey") || startswith(n, "rds!")]) == 0
    error_message = "The valkey secrets are va-data's, the master secrets are RDS's."
  }
  assert {
    condition     = contains(keys(aws_secretsmanager_secret.this), "gkoi/prod2/edge/site-roles-door")
    error_message = "The site-roles-door secret is made like the rest."
  }
  assert {
    condition     = jsonencode(keys(aws_secretsmanager_secret.temporary)) == jsonencode(["gkoi/prod2/move/engine-old-redis-url"])
    error_message = "One temporary secret: the old engine Valkey address."
  }
  assert {
    condition     = length([for f in fileset(path.module, "*.tf") : f if can(regex("secretsmanager_secret_version|secret_string", file("${path.module}/${f}")))]) == 0
    error_message = "No value may pass through Terraform."
  }
}

run "names_are_free_at_once_before_the_switch" {
  command = apply
  variables { control_home = "usw2" }
  assert {
    condition     = alltrue([for s in concat(values(aws_secretsmanager_secret.this), values(aws_secretsmanager_secret.temporary)) : s.recovery_window_in_days == 0])
    error_message = "At home = usw2 the recovery window must be 0."
  }
}

run "seven_days_after_the_switch" {
  command = apply
  variables { control_home = "use1" }
  assert {
    condition     = alltrue([for s in concat(values(aws_secretsmanager_secret.this), values(aws_secretsmanager_secret.temporary)) : s.recovery_window_in_days == 7])
    error_message = "At home = use1 the recovery window must be 7."
  }
  assert {
    condition     = jsondecode(aws_ssm_parameter.run_config.value).home == "use1"
    error_message = "The run config must carry the applied home: the tool refuses copy by it."
  }
}

run "unknown_home_refused" {
  command = plan
  variables { control_home = "euc1" }
  expect_failures = [aws_secretsmanager_secret.this]
}

run "roles_reach_only_their_own_group" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = jsonencode(keys(aws_iam_role_policy.copy)) == jsonencode(["cms", "edge-media", "engine", "fm", "game", "stats"])
    error_message = "One role per group."
  }
  # Each role reads exactly its group's us-west-2 names, and nothing else there.
  assert {
    condition = alltrue([for g, p in aws_iam_role_policy.copy :
      toset(flatten([for s in jsondecode(p.policy).Statement : [for r in s.Resource : r if strcontains(r, ":us-west-2:")]])) ==
      toset([for n in local.names.groups[g] : "arn:aws:secretsmanager:us-west-2:127214190346:secret:${n}-??????"])
    ])
    error_message = "A role reads something else than its own group's us-west-2 names."
  }
  # No name of another group appears anywhere in a role's policy.
  assert {
    condition = alltrue(flatten([for g, p in aws_iam_role_policy.copy : [
      for n, owner in local.secret_group : owner == g || !strcontains(p.policy, ":secret:${n}-")
    ]]))
    error_message = "A role names another group's secret."
  }
  # Writing: us-east-1 only, exactly the group's names plus its temporary one.
  assert {
    condition = alltrue([for g, p in aws_iam_role_policy.copy :
      toset(flatten([for s in jsondecode(p.policy).Statement : s.Resource if contains(s.Action, "secretsmanager:PutSecretValue")])) ==
      toset([for n in concat(local.names.groups[g], g == "engine" ? ["gkoi/prod2/move/engine-old-redis-url"] : []) : "arn:aws:secretsmanager:us-east-1:127214190346:secret:${n}-??????"])
    ])
    error_message = "A role may write something else than its own us-east-1 names."
  }
  assert {
    condition = jsonencode({ for g, p in aws_iam_role_policy.copy : g => [for r in flatten([for s in jsondecode(p.policy).Statement : s.Resource]) : r if strcontains(r, "/valkey-")] }) == jsonencode({
      cms          = ["arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/cms/valkey-??????"]
      "edge-media" = []
      engine       = ["arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/valkey-??????"]
      fm           = ["arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/fm/valkey-??????"]
      game         = []
      stats        = []
    })
    error_message = "Each product reads its own new valkey secret only."
  }
  assert {
    condition = alltrue([for p in aws_iam_role_policy.copy : length(setsubtract(
      toset(flatten([for s in jsondecode(p.policy).Statement : s.Action])), ["secretsmanager:GetSecretValue", "secretsmanager:PutSecretValue"])) == 0
    ])
    error_message = "A copy role may get and put values, nothing else."
  }
  assert {
    condition     = !strcontains(aws_iam_role_policy.exec.policy, "secretsmanager")
    error_message = "The shared execution role must read no secret."
  }
}

run "tasks" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = alltrue([for g, t in aws_ecs_task_definition.copy :
      jsondecode(t.container_definitions)[0].image == "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/ci-aws-cli@sha256:0000000000000000000000000000000000000000000000000000000000000001" &&
      !can(jsondecode(t.container_definitions)[0].secrets) &&
      length(t.container_definitions) < 60000
    ])
    error_message = "Every task: the us-east-1 image by digest, no injected secret, under ECS's 64 KB."
  }
  # A bare run must do nothing, and the target is fixed.
  assert {
    condition = alltrue([for t in aws_ecs_task_definition.copy :
      jsonencode([for e in jsondecode(t.container_definitions)[0].environment : e.name]) == jsonencode(["CONTROL_HOME", "ROWS", "TARGET_REGION"]) &&
      one([for e in jsondecode(t.container_definitions)[0].environment : e.value if e.name == "TARGET_REGION"]) == "us-east-1" &&
      one([for e in jsondecode(t.container_definitions)[0].environment : e.value if e.name == "CONTROL_HOME"]) == "usw2"
    ])
    error_message = "MODE must be absent; TARGET_REGION us-east-1; CONTROL_HOME the applied home."
  }
  assert {
    condition = (
      join(" ", local.rows["game"]) == "copy|gkoi/prod2/game/match-server-key|gkoi/prod2/game/match-server-key copy|gkoi/prod2/game/results-key|gkoi/prod2/game/results-key" &&
      contains(local.rows["engine"], "built|gkoi/prod2/engine/REDIS_URL|gkoi/prod2/engine/valkey") &&
      contains(local.rows["engine"], "copy|gkoi/prod2/move/engine-old-redis-url|gkoi/prod2/engine/REDIS_URL") &&
      contains(local.rows["cms"], "built|gkoi/prod2/cms/RATE_LIMIT_REDIS_URL|gkoi/prod2/cms/valkey") &&
      contains(local.rows["fm"], "built|gkoi/prod2/fm/REDIS_URL|gkoi/prod2/fm/valkey") &&
      length(flatten(values(local.rows))) == 50 &&
      length([for r in flatten(values(local.rows)) : r if startswith(r, "built|")]) == 3
    )
    error_message = "49 names + the temporary one; three of them built from the new stores."
  }
  assert {
    condition = toset([for r in flatten(values(local.rows)) : r if startswith(r, "optional|")]) == toset([for n in [
      "gkoi/prod2/cms/COMMERCE_PAYOUT_KEY",
      "gkoi/prod2/cms/SMTP_PASS",
      "gkoi/prod2/engine/TWITCH_CLIENT_SECRET",
      "gkoi/prod2/engine/GOOGLE_CLIENT_SECRET",
      "gkoi/prod2/engine/KICK_CLIENT_SECRET",
      "gkoi/prod2/edge/site-roles-door",
      "gkoi/prod2/edge/site-origin",
    ] : "optional|${n}|${n}"])
    error_message = "Only these seven may be empty on both sides (site-origin: the origin lock is off on PROD, the old secret has never held a value)."
  }
  assert {
    condition = (
      aws_security_group.copy.vpc_id == "vpc-home" &&
      aws_vpc_security_group_egress_rule.https.cidr_ipv4 == "0.0.0.0/0" &&
      jsondecode(aws_ssm_parameter.run_config.value).target_region == "us-east-1" &&
      jsondecode(aws_ssm_parameter.run_config.value).cluster_arn == "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2" &&
      jsondecode(aws_ssm_parameter.run_config.value).security_group == "sg-move-secrets" &&
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).subnets) == jsonencode(["subnet-p1", "subnet-p2"])
    )
    error_message = "The tasks run in va-network's VPC and cluster, in their own group."
  }
}

run "a_cluster_elsewhere_is_refused" {
  command = plan
  variables { control_home = "usw2" }
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_vpc_id             = "vpc-old"
        home_private_subnet_ids = ["subnet-old"]
        cluster_arn             = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2"
      }
    }
  }
  expect_failures = [aws_ssm_parameter.run_config]
}
