# va-secrets — PROD's secrets in us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B3): every secret we fill ourselves, under the
# SAME name as in us-west-2, created EMPTY. No value is ever in Terraform. The move's tasks copied the values on 2026-12-23
# and are gone (SPEC-PROD-OREGON-REMOVAL-V1 P4d); a NEW secret is filled by hand, from a 0600 file.
#
# names.json is the ONE list; the stacks that look the secrets up are va-compute, va-stats, va-edge-alb, media and game. Not
# here: gkoi/prod2/<product>/valkey (va-data makes them) and the database master secrets (RDS makes them).
#
# gkoi/prod2/edge/site-roles-door is made like every other one, whether the door is open or not. The descriptions still name
# the old tool on purpose: a new text would change all 49 live secrets.

locals {
  region = "us-east-1"
  names  = jsondecode(file("${path.module}/names.json"))

  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home

  # Before the switch a destroy must free the names at once, or a second apply is blocked for a week.
  recovery_days = local.control_home == "usw2" ? 0 : 7

  secret_group = merge([for g, names in local.names.groups : { for n in names : n => g }]...)
}

resource "aws_secretsmanager_secret" "this" {
  for_each                = local.secret_group
  name                    = each.key
  description             = "GKOI prod2 ${each.key} (us-east-1). The value is put by tools/gkoi-move-secrets, never by Terraform."
  recovery_window_in_days = local.recovery_days
  tags                    = { group = each.value }

  lifecycle {
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home must be usw2 or use1."
    }
  }
}

# The copy tasks' log (/gkoi/prod2/ecs/move-secrets: names, lengths, equal yes/no) is kept in AWS, no longer in Terraform.
# Its lines expire after 30 days; the group is deleted by hand with the other old ones (step B5).
removed {
  from = aws_cloudwatch_log_group.copy
  lifecycle {
    destroy = false
  }
}
