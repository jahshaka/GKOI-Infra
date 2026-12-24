# va-secrets — PROD's secrets in us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B3): every secret we fill ourselves, under the
# SAME name as in us-west-2, created EMPTY. No value is ever in Terraform: the tasks in copy.tf carry them over
# (tools/gkoi-move-secrets).
#
# names.json is the ONE list: this stack and the tool both read it. tools/tests/move-secrets/run.sh compares it with the
# stacks that look the secrets up (va-compute, va-stats, va-edge-alb, media, game). Not here: gkoi/prod2/<product>/valkey
# (va-data makes them) and the database master secrets (RDS makes them).
#
# gkoi/prod2/edge/site-roles-door is made and copied like every other one, whether the door is open or not.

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
