# THE SITE'S THREE ROLES on the ALB (GKOIBuilder SPEC-SITE-ROLES-V1 §6; docs/runbooks/SITE-ROLES-PROD-SWITCH.md).
#
# The website runs as three ECS services (compute): cms = the FRONT END (pages, admin, the page JSON), cms-api = the API
# role (the apps, the game, the build tools, the webhooks, the long-lived browser connections /events, /chat/events,
# /streaming/**), cms-worker (no target group). They share the site's hosts: the ALB splits them by PATH.
#
# The api paths are NEVER typed here. site-roles/service-paths.json is a byte copy of the site's GENERATED
# infra/roles/service-paths.json (aisolver-www wire/service-paths.ts) at the commit named in site-roles/source.json;
# tools/site-roles-paths-check keeps it honest (`check` fails when it differs from a site checkout, `update` re-vendors).
#
#   140        the PRIVATE DOOR (site_roles_door): hosts + the door header = the secret → cms-api. Ahead of every site
#              rule; no origin secret needed (the door's own secret is the lock), so it works with the lock on or off.
#   150–159    the site's FRONT-END EXCEPTIONS (paths inside an api pattern that the front end serves) → cms. Checked
#              before the api patterns, as every proxy of the site does (nginx's map has them first too).
#   160–189    the API patterns → cms-api, in the site's order, chunked so a rule holds at most 5 condition values:
#              2 host values + 3 paths with the site-origin lock off; 2 hosts + 2 secret values (room for a rotation's
#              AWSPENDING) + 1 path with it on. 30 slots: a site list that outgrows them stops the plan.
#   190 / 191  origin-cdn's character media (main.tf cms_cdn_media): → cms-api once the paths are on (only api paths).
#   228        origin-www's open upload door (main.tf cms_origin_open, lock on only): → cms-api once the paths are on.
#   230 / 231  the site catch-all: → cms (the front end) — unchanged.
#
# The ALB matches a path pattern case-sensitively against the whole path; `*` crosses `/`. The quotas checked here are
# the account's (elbv2 DescribeAccountLimits, 2026-12-18): 5 condition values per rule, 6 wildcards per rule (the site's
# generator assumes 5 — the stricter number is enforced), 100 rules per ALB (30 in use on 2026-12-18, the stats rules
# 500–509 included).

locals {
  # THE SWITCHES: envs/prod2/site-roles.json (the committed step), unless the variable is set (tests).
  site_roles_switches = jsondecode(file("${path.module}/../site-roles.json"))
  site_roles_door_sw  = var.site_roles_door != null ? var.site_roles_door : local.site_roles_switches.door
  site_roles_paths_sw = var.site_roles_api_paths != null ? var.site_roles_api_paths : local.site_roles_switches.api_paths

  site_roles_list   = jsondecode(file("${path.module}/site-roles/service-paths.json"))
  site_roles_source = jsondecode(file("${path.module}/site-roles/source.json"))
  # The vendored bytes are the recorded ones (a hand edit of the list is refused, as tools/site-roles-paths-check does).
  site_roles_vendored_ok = filesha256("${path.module}/site-roles/service-paths.json") == local.site_roles_source.sha256

  site_roles_has_api_tg = contains(keys(var.services), "cms-api")
  site_roles_api_tg     = local.site_roles_has_api_tg ? aws_lb_target_group.svc["cms-api"].arn : null
  # The door / the api rules exist only with the target group (terraform_data.site_roles refuses the switch without it).
  site_roles_door_on = local.site_roles_door_sw && local.site_roles_has_api_tg

  # Values a generated rule spends besides its paths: the site hosts + (lock on) room for two secret values.
  site_roles_other_values   = length(local.cms_open_fqdns) + (local.site_lock ? 2 : 0)
  site_roles_paths_per_rule = max(1, min(3, 5 - local.site_roles_other_values))

  site_roles_api_all      = local.site_roles_list.api
  site_roles_frontend_all = local.site_roles_list.frontendExceptions
  site_roles_api_chunks   = chunklist(local.site_roles_api_all, local.site_roles_paths_per_rule)
  site_roles_fe_chunks    = chunklist(local.site_roles_frontend_all, local.site_roles_paths_per_rule)

  site_roles_api_rules = local.site_roles_paths_sw && local.site_roles_has_api_tg ? {
    for i, g in local.site_roles_api_chunks : tostring(160 + i) => g
  } : {}
  site_roles_frontend_rules = local.site_roles_paths_sw && local.site_roles_has_api_tg ? {
    for i, g in local.site_roles_fe_chunks : tostring(150 + i) => g
  } : {}

  # A wildcard is `*` or `?`; the ALB counts them per rule.
  site_roles_max_wildcards = max(0, [for g in concat(local.site_roles_api_chunks, local.site_roles_fe_chunks) : length(regexall("[*?]", join("", g)))]...)
  # Patterns that would swallow the front end's own JSON (the operation endpoints live under /api/v1/<op>, the hearts
  # operations under /api/v1/characters/ — the site's correction C1): refused even if a future list carried one.
  site_roles_too_wide = [for p in concat(local.site_roles_api_all, local.site_roles_frontend_all) : p if contains(["/*", "*", "/api/*", "/api/v1/*", "/api/v1/characters/*", "/api*"], p)]
  site_roles_bad_text = [for p in concat(local.site_roles_api_all, local.site_roles_frontend_all) : p if !(length(p) <= 128 && can(regex("^/[A-Za-z0-9_.$/~\"'@:+&*?-]*$", p)))]

  # The rules that carry ONLY api paths today and so follow the switch (main.tf cms_cdn_media / cms_origin_open).
  site_roles_api_only_tg = local.site_roles_paths_sw && local.site_roles_has_api_tg ? aws_lb_target_group.svc["cms-api"].arn : aws_lb_target_group.svc["cms"].arn

  site_roles_door_value = local.site_roles_door_on ? data.aws_secretsmanager_secret_version.site_roles_door[0].secret_string : ""
}

# Created EMPTY with the cms-api target group (no version: the value is put by tools/site-roles-door-check put-secret,
# never by Terraform). Read only while the door is on; the value then lands in this stack's encrypted state, as the
# origin secrets do — never in a plan's text (a data source's secret_string is sensitive).
resource "aws_secretsmanager_secret" "site_roles_door" {
  count                   = local.site_roles_has_api_tg ? 1 : 0
  name                    = var.site_roles_door_secret_name
  description             = "The header value of the site roles' private test door (edge-alb rule 140 → cms-api). Put by tools/site-roles-door-check, never by Terraform."
  recovery_window_in_days = 7
}

data "aws_secretsmanager_secret_version" "site_roles_door" {
  count     = local.site_roles_door_on ? 1 : 0
  secret_id = aws_secretsmanager_secret.site_roles_door[0].id
}

# What compute has made the `cms` service (audit of c5cab21, M1): its output cms_roles.frontend_role. Read only for the
# check below; "all" while compute has no such output (before the roles commit is applied there).
data "terraform_remote_state" "compute" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/compute/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  site_roles_compute_frontend_role = try(data.terraform_remote_state.compute.outputs.cms_roles.frontend_role, "all")
}

# The checks every plan makes (whatever the switches): the list is the vendored one, fits the quotas, and the
# switches have what they need. Its input is CONSTANT on purpose: a switch changes rules, never this resource, so a
# step's plan lists exactly the rules it moves (the runbook's counts).
resource "terraform_data" "site_roles" {
  input = "the site roles' checks (site-roles.tf)"

  lifecycle {
    # M1: undoing the switch while `cms` is the front end would send every app / game / webhook / Studio path to a
    # process that no longer serves them. Undo step D first (compute cms_frontend_role = "all", applied and steady).
    precondition {
      condition     = local.site_roles_paths_sw || local.site_roles_compute_frontend_role != "frontend"
      error_message = "site_roles_api_paths = false while compute runs cms as the FRONT END (cms_roles.frontend_role = \"frontend\"): every api path would hit a process that does not serve it. UNDO ORDER: step D first (compute cms_frontend_role = \"all\", apply, steady), then this (docs/runbooks/SITE-ROLES-PROD-SWITCH.md)."
    }
    precondition {
      condition     = local.site_roles_vendored_ok
      error_message = "site-roles/service-paths.json is not the file source.json records (edited by hand?): re-vendor with tools/site-roles-paths-check update <site ref>."
    }
    precondition {
      condition     = !(local.site_roles_door_sw || local.site_roles_paths_sw) || local.site_roles_has_api_tg
      error_message = "site_roles_door / site_roles_api_paths need the cms-api target group: services must hold \"cms-api\"."
    }
    precondition {
      condition     = 5 - local.site_roles_other_values >= 1
      error_message = "The site hosts (${length(local.cms_open_fqdns)}) + the lock's two secret values leave no room for a path in a 5-value rule."
    }
    precondition {
      condition     = length(local.site_roles_api_chunks) <= 30 && length(local.site_roles_fe_chunks) <= 10
      error_message = "The site's list needs ${length(local.site_roles_api_chunks)} api rules (slots 160–189: 30) and ${length(local.site_roles_fe_chunks)} front-end exception rules (150–159: 10) at ${local.site_roles_paths_per_rule} path(s) per rule."
    }
    precondition {
      condition     = local.site_roles_max_wildcards <= 5
      error_message = "A generated rule would hold ${local.site_roles_max_wildcards} wildcards (the site's generator and this stack allow 5; the account allows 6)."
    }
    precondition {
      condition     = length(local.site_roles_too_wide) == 0 && length(local.site_roles_bad_text) == 0
      error_message = "The site's list holds a pattern that would swallow the front end (${join(", ", local.site_roles_too_wide)}) or is not an ALB path pattern (${join(", ", local.site_roles_bad_text)})."
    }
    precondition {
      condition     = length(local.site_roles_api_all) > 0
      error_message = "The vendored site list has no api pattern."
    }
  }
}

resource "aws_lb_listener_rule" "site_roles_door" {
  count        = local.site_roles_door_on ? 1 : 0
  listener_arn = aws_lb_listener.https.arn
  priority     = 140

  action {
    type             = "forward"
    target_group_arn = local.site_roles_api_tg
  }

  condition {
    host_header { values = local.cms_open_fqdns }
  }
  condition {
    http_header {
      http_header_name = var.site_roles_door_header
      values           = [local.site_roles_door_value]
    }
  }

  lifecycle {
    precondition {
      condition     = can(regex("^[A-Za-z0-9_-]{32,128}$", local.site_roles_door_value))
      error_message = "The door secret (site_roles_door_secret_name) is empty or not 32–128 characters of [A-Za-z0-9_-]: fill it with tools/site-roles-door-check put-secret before turning the door on."
    }
  }

  depends_on = [terraform_data.site_roles]
}

resource "aws_lb_listener_rule" "site_roles_frontend" {
  for_each     = local.site_roles_frontend_rules
  listener_arn = aws_lb_listener.https.arn
  priority     = tonumber(each.key)

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.svc["cms"].arn
  }

  condition {
    host_header { values = local.cms_open_fqdns }
  }
  dynamic "condition" {
    for_each = local.site_lock ? [1] : []
    content {
      http_header {
        http_header_name = "X-Origin-Verify"
        values           = local.site_secrets
      }
    }
  }
  condition {
    path_pattern { values = each.value }
  }

  depends_on = [terraform_data.site_roles]
}

resource "aws_lb_listener_rule" "site_roles_api" {
  for_each     = local.site_roles_api_rules
  listener_arn = aws_lb_listener.https.arn
  priority     = tonumber(each.key)

  action {
    type             = "forward"
    target_group_arn = local.site_roles_api_tg
  }

  condition {
    host_header { values = local.cms_open_fqdns }
  }
  dynamic "condition" {
    for_each = local.site_lock ? [1] : []
    content {
      http_header {
        http_header_name = "X-Origin-Verify"
        values           = local.site_secrets
      }
    }
  }
  condition {
    path_pattern { values = each.value }
  }

  # The front-end exceptions exist before an api rule that covers them (an apply never routes them to the api).
  depends_on = [terraform_data.site_roles, aws_lb_listener_rule.site_roles_frontend]
}
