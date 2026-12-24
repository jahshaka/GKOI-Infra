# Offline checks of va-secrets (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B3). Mock provider: no AWS call, no state.

mock_provider "aws" {}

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
    condition     = length([for f in fileset(path.module, "*.tf") : f if can(regex("secretsmanager_secret_version|secret_string", file("${path.module}/${f}")))]) == 0
    error_message = "No value may pass through Terraform."
  }
}

run "names_are_free_at_once_before_the_switch" {
  command = apply
  variables { control_home = "usw2" }
  assert {
    condition     = alltrue([for s in values(aws_secretsmanager_secret.this) : s.recovery_window_in_days == 0])
    error_message = "At home = usw2 the recovery window must be 0."
  }
}

run "seven_days_after_the_switch" {
  command = apply
  variables { control_home = "use1" }
  assert {
    condition     = alltrue([for s in values(aws_secretsmanager_secret.this) : s.recovery_window_in_days == 7])
    error_message = "At home = use1 the recovery window must be 7."
  }
}

run "unknown_home_refused" {
  command = plan
  variables { control_home = "euc1" }
  expect_failures = [aws_secretsmanager_secret.this]
}
