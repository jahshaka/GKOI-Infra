# Offline checks of the site roles on the ALB (site-roles.tf; GKOIBuilder SPEC-SITE-ROLES-V1 §6) — mock provider: no AWS
# call, no state. tools/tf-run.sh runs them before every edge-alb plan / apply, with the other files here. By hand:
#   docker run --rm --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/edge-alb hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/site-roles.tftest.hcl'
# The rule lines are output listener_rule_table's (sorted condition values, no secret value: `<header>×<count>`).


mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z000000000000000000" }
  }
}

override_resource {
  target = aws_acm_certificate.alb
  values = {
    arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000"
    domain_validation_options = [
      { domain_name = "engine.gkoi.com", resource_record_name = "_x.engine.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "origin-www.gkoi.com", resource_record_name = "_x.origin-www.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "origin-cdn.gkoi.com", resource_record_name = "_x.origin-cdn.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "origin-labs.gkoi.com", resource_record_name = "_x.origin-labs.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "www.gkoi.com", resource_record_name = "_x.www.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "files.gkoi.com", resource_record_name = "_x.files.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "origin-live.gkoi.com", resource_record_name = "_x.origin-live.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      { domain_name = "gkoi.com", resource_record_name = "_x.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." }
    ]
  }
}

override_resource {
  target = aws_acm_certificate_validation.alb
  values = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000" }
}
override_resource {
  target = aws_lb.this
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/gkoi-prod2-alb/0000000000000000" }
}
override_resource {
  target = aws_lb_listener.http
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000080" }
}
override_resource {
  target = aws_lb_listener.https
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000443" }
}
override_resource {
  target = aws_lb_target_group.svc["cms"]
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-cms/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["engine-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-engine-api/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["fm-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-fm-api/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["fm-web"]
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-fm-web/0000000000000000" }
}

# compute's state (site-roles.tf M1 check): cms still "all" — the shape before the switch. Added 2026-12-18 (mock only).
override_data {
  target = data.terraform_remote_state.compute
  values = { outputs = { cms_roles = { frontend_role = "all" } } }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                 = "vpc-1"
      home_cidr                   = "10.10.0.0/16"
      home_public_subnet_ids      = ["subnet-a", "subnet-b"]
      home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
      home_nat_public_ips         = ["32.189.104.202"]
      ecs_tasks_security_group_id = "sg-tasks"
      edge_cidrs                  = { euc1 = "10.20.0.0/16" }
    }
  }
}

# origin-live's secret (always read)
override_data {
  target = data.aws_secretsmanager_secret_version.live_origin
  values = { secret_string = "live0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_origin
  values = { secret_string = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_origin_pending
  values = { secret_string = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210" }
}
override_data {
  target = data.aws_secretsmanager_secret_versions.site_origin
  values = { versions = [{ version_id = "v1", version_stages = ["AWSCURRENT"], created_time = "2026-11-17T00:00:00Z", last_accessed_date = "2026-11-17" }] }
}
override_data {
  target = data.aws_cloudfront_distribution.site
  values = { status = "Deployed" }
}
override_resource {
  target = aws_lb_target_group.svc["cms-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-cms-api/0000000000000000" }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_roles_door
  values = { secret_string = "door0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" }
}

variables {
  create_engine_internal_alb = false
  # The site roles' switches, pinned (never envs/prod2/site-roles.json's current step): off unless a run turns one on.
  site_roles_door      = false
  site_roles_api_paths = false
}

# STEP A1 (the defaults of this commit): the target group gkoi-p2-cms-api-8080 and the EMPTY door secret are added; the
# listener is today's 21 rules, untouched (site-origin-lock.tftest.hcl lock_off_is_todays_table pins every line).
run "step_a1_adds_only_the_target_group_and_the_secret" {
  command = apply
  assert {
    condition     = aws_lb_target_group.svc["cms-api"].name == "gkoi-p2-cms-api-8080" && aws_lb_target_group.svc["cms-api"].port == 8080 && aws_lb_target_group.svc["cms-api"].health_check[0].path == "/api/v1/healthz"
    error_message = "the api target group: gkoi-p2-cms-api-8080, the sidecar's 8080, health /api/v1/healthz"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.site_roles_door) == 1 && aws_secretsmanager_secret.site_roles_door[0].name == "gkoi/prod2/edge/site-roles-door" && length(data.aws_secretsmanager_secret_version.site_roles_door) == 0
    error_message = "the door secret is created (empty) and not read while the door is off"
  }
  assert {
    condition     = length(output.listener_rule_table) == 21 && output.listener_rule_count == 21 && length(aws_lb_listener_rule.site_roles_door) == 0 && length(aws_lb_listener_rule.site_roles_api) == 0 && length(aws_lb_listener_rule.site_roles_frontend) == 0
    error_message = "no rule is added or changed at step A1"
  }
  assert {
    condition     = output.listener_rule_table["190"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET,HEAD => forward:cms" && output.listener_rule_table["230"] == "host=origin-www.gkoi.com,www.gkoi.com => forward:cms"
    error_message = "the character media and the catch-all stay on cms"
  }
  assert {
    condition     = !output.site_roles.door && !output.site_roles.api_paths && !output.site_roles.api_tg_routed && output.site_roles.source_commit == "b21680fc26ea8fedca58bf2e5526a4774e18f30f"
    error_message = "site_roles output at A1"
  }
  assert {
    condition     = output.target_groups["cms-api"].min_capacity == 1 && output.target_groups["cms-api"].max_capacity == 1 && length(output.target_groups["cms-api"].hosts) == 0
    error_message = "cms-api: 1 / 1, no host of its own"
  }
}

# STEP A3: the private door — ONE rule more (140), ahead of every site rule; nothing else changes.
run "step_a3_the_door" {
  command = apply
  variables {
    site_roles_door = true
  }
  assert {
    condition     = output.listener_rule_table["140"] == "host=origin-www.gkoi.com,www.gkoi.com x-gkoi-roles-door×1 => forward:cms-api"
    error_message = "rule 140: the site hosts + the door header → cms-api"
  }
  assert {
    condition     = length(output.listener_rule_table) == 22 && output.listener_rule_table["190"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET,HEAD => forward:cms" && output.listener_rule_table["230"] == "host=origin-www.gkoi.com,www.gkoi.com => forward:cms"
    error_message = "the door adds one rule and changes no other"
  }
  assert {
    condition     = output.site_roles.api_tg_routed && output.listener_rule_max_values <= 5
    error_message = "the door routes the api target group (compute may register cms-api)"
  }
}

run "door_refuses_an_empty_secret" {
  command = plan
  variables {
    site_roles_door = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_version.site_roles_door
    values = { secret_string = "" }
  }
  expect_failures = [aws_lb_listener_rule.site_roles_door]
}

run "door_refuses_a_short_secret" {
  command = plan
  variables {
    site_roles_door = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_version.site_roles_door
    values = { secret_string = "tooshort" }
  }
  expect_failures = [aws_lb_listener_rule.site_roles_door]
}

# STEP C, lock off (PROD on 2026-12-18): the generated rules — 1 front-end exception (150) + 7 api rules (160–166, three
# paths each: 2 hosts + 3 paths = 5 values), exactly the site's own "no-lock" grouping; 190 → cms-api in place.
run "step_c_paths_lock_off" {
  command = apply
  variables {
    site_roles_door      = true
    site_roles_api_paths = true
  }
  assert {
    condition     = jsonencode(local.site_roles_api_chunks) == jsonencode(one([for s in local.site_roles_list.alb.scenarios : s.apiRules if s.name == "no-lock"])) && jsonencode(local.site_roles_fe_chunks) == jsonencode(one([for s in local.site_roles_list.alb.scenarios : s.exceptionRules if s.name == "no-lock"]))
    error_message = "the rules are the site's own no-lock grouping (alb-rules.txt)"
  }
  assert {
    condition = { for k, v in output.listener_rule_table : k => v if contains(["150", "160", "161", "162", "163", "164", "165", "166"], k) } == {
      "150" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/labs/fights => forward:cms"
      "160" = "host=origin-www.gkoi.com,www.gkoi.com path=/events,/streaming,/streaming/* => forward:cms-api"
      "161" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/commerce/webhooks/*,/api/v1/gallery/webhooks/*,/chat/events => forward:cms-api"
      "162" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/app,/api/v1/app/*,/api/v1/characters/0x* => forward:cms-api"
      "163" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/characters/*/model-meta,/api/v1/characters/*/previews/*,/api/v1/characters/by-character-id/* => forward:cms-api"
      "164" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/app-updates/*,/api/v1/downloads/*,/api/v1/labs/* => forward:cms-api"
      "165" = "host=origin-www.gkoi.com,www.gkoi.com path=/.well-known/labs-jwks.json,/api/v1/app-diagnostics/*,/api/v1/feedback => forward:cms-api"
      "166" = "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/feedback/*,/api/v1/publish/* => forward:cms-api"
    }
    error_message = "the generated rules, lock off"
  }
  assert {
    condition     = output.listener_rule_table["190"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET,HEAD => forward:cms-api" && output.listener_rule_table["192"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* => fixed:403"
    error_message = "origin-cdn's character media forward moves to cms-api; its refusal stays"
  }
  assert {
    condition     = output.listener_rule_table["230"] == "host=origin-www.gkoi.com,www.gkoi.com => forward:cms" && output.listener_rule_table["200"] == "host=origin-cdn.gkoi.com path=/assets/*,/content/* method=GET,HEAD => forward:cms" && output.listener_rule_table["210"] == "host=origin-labs.gkoi.com path=/content/labs/* method=GET,HEAD => forward:cms"
    error_message = "the catch-all, the cdn files and the labs builds stay on the front end"
  }
  assert {
    condition     = length(output.listener_rule_table) == 30 && output.listener_rule_max_values <= 5 && output.site_roles.api_rules == 7 && output.site_roles.frontend_rules == 1
    error_message = "21 + the door + 8 generated = 30 rules; no rule above 5 values"
  }
  assert {
    condition     = local.site_roles_max_wildcards <= 5
    error_message = "no generated rule above 5 wildcards"
  }
}

# The switch without the door (step E done): the 8 generated rules + today's 21.
run "step_e_paths_without_the_door" {
  command = apply
  variables {
    site_roles_api_paths = true
  }
  assert {
    condition     = length(output.listener_rule_table) == 29 && !contains(keys(output.listener_rule_table), "140") && output.site_roles.api_tg_routed
    error_message = "29 rules after the door is removed; the paths still route the api target group"
  }
}

# The switch with the site-origin lock on: ONE path per rule (2 hosts + 2 secret values + 1 path = 5), exactly the site's
# "lock-on" grouping (20 api rules, 160–179); 190 / 191 and the open upload door 228 → cms-api.
run "paths_lock_on" {
  command = apply
  variables {
    site_origin_lock     = true
    site_roles_door      = true
    site_roles_api_paths = true
  }
  assert {
    condition     = jsonencode(local.site_roles_api_chunks) == jsonencode(one([for s in local.site_roles_list.alb.scenarios : s.apiRules if s.name == "lock-on"])) && length(local.site_roles_api_rules) == 20
    error_message = "the rules are the site's own lock-on grouping: 20 api rules"
  }
  assert {
    condition = (
      output.listener_rule_table["150"] == "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/labs/fights x-origin-verify×1 => forward:cms" &&
      output.listener_rule_table["160"] == "host=origin-www.gkoi.com,www.gkoi.com path=/streaming x-origin-verify×1 => forward:cms-api" &&
      output.listener_rule_table["179"] == "host=origin-www.gkoi.com,www.gkoi.com path=/api/v1/publish/* x-origin-verify×1 => forward:cms-api" &&
      output.listener_rule_table["190"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET x-origin-verify×1 => forward:cms-api" &&
      output.listener_rule_table["191"] == "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=HEAD x-origin-verify×1 => forward:cms-api" &&
      output.listener_rule_table["228"] == "host=origin-www.gkoi.com path=/api/v1/app-updates/submissions*,/api/v1/app-updates/tool/info,/api/v1/downloads/* => forward:cms-api" &&
      output.listener_rule_table["230"] == "host=origin-www.gkoi.com,www.gkoi.com x-origin-verify×1 => forward:cms" &&
      output.listener_rule_table["140"] == "host=origin-www.gkoi.com,www.gkoi.com x-gkoi-roles-door×1 => forward:cms-api"
    )
    error_message = "lock on: the generated lines, the retargeted 190 / 191 / 228, the catch-all on cms"
  }
  assert {
    condition     = length(output.listener_rule_table) == 31 + 1 + 21 && output.listener_rule_max_values <= 5
    error_message = "31 (lock on) + the door + 21 generated = 53; no rule above 5 values"
  }
}

# The worst case: lock on WITH a rotation in flight (two accepted secret values) — still no rule above 5 values, and the
# whole listener far below the ALB's 100 rules (the stats stack's 9 rules 500–509 included).
run "paths_lock_on_rotation_fits_the_quotas" {
  command = apply
  variables {
    site_origin_lock     = true
    site_roles_door      = true
    site_roles_api_paths = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_versions.site_origin
    values = { versions = [
      { version_id = "v1", version_stages = ["AWSCURRENT"], created_time = "2026-11-17T00:00:00Z", last_accessed_date = "2026-11-17" },
      { version_id = "v2", version_stages = ["AWSPENDING"], created_time = "2026-11-18T00:00:00Z", last_accessed_date = "2026-11-18" },
    ] }
  }
  assert {
    condition     = output.site_origin_lock.accepted_values == 2 && output.listener_rule_max_values == 5 && output.listener_rule_table["160"] == "host=origin-www.gkoi.com,www.gkoi.com path=/streaming x-origin-verify×2 => forward:cms-api"
    error_message = "two accepted values: a generated rule is exactly 5 values"
  }
  assert {
    condition     = output.listener_rule_count + 9 <= 100
    error_message = "the listener (+ the stats rules) stays within the ALB's 100 rules"
  }
}

# The switches need the target group.
run "switch_without_the_api_target_group_is_refused" {
  command = plan
  variables {
    site_roles_api_paths = true
    services = {
      cms        = { port = 8080, health_path = "/api/v1/healthz", hosts = ["origin-www", "origin-cdn", "origin-labs", "www"], min_capacity = 1, max_capacity = 1 }
      engine-api = { port = 8080, health_path = "/healthz", hosts = ["engine"], min_capacity = 1, max_capacity = 1 }
      fm-api     = { port = 3200, health_path = "/api/v1/healthz", hosts = ["files"], min_capacity = 1, max_capacity = 1 }
      fm-web     = { port = 80, health_path = "/", hosts = [], min_capacity = 1, max_capacity = 1 }
    }
  }
  expect_failures = [terraform_data.site_roles]
}

# Without cms-api in services (and both switches off) the stack is exactly the pre-roles one: no secret, no target group.
run "without_cms_api_nothing_is_added" {
  command = apply
  variables {
    services = {
      cms        = { port = 8080, health_path = "/api/v1/healthz", hosts = ["origin-www", "origin-cdn", "origin-labs", "www"], min_capacity = 1, max_capacity = 1 }
      engine-api = { port = 8080, health_path = "/healthz", hosts = ["engine"], min_capacity = 1, max_capacity = 1 }
      fm-api     = { port = 3200, health_path = "/api/v1/healthz", hosts = ["files"], min_capacity = 1, max_capacity = 1 }
      fm-web     = { port = 80, health_path = "/", hosts = [], min_capacity = 1, max_capacity = 1 }
    }
  }
  assert {
    condition     = length(aws_secretsmanager_secret.site_roles_door) == 0 && !contains(keys(aws_lb_target_group.svc), "cms-api") && length(output.listener_rule_table) == 21
    error_message = "nothing of the roles without cms-api"
  }
}

# M1 (audit of c5cab21): the switch may not be undone while compute runs cms as the front end — undo D first.
run "paths_off_refused_while_cms_is_the_front_end" {
  command = plan
  override_data {
    target = data.terraform_remote_state.compute
    values = { outputs = { cms_roles = { frontend_role = "frontend" } } }
  }
  expect_failures = [terraform_data.site_roles]
}

run "paths_on_allowed_while_cms_is_the_front_end" {
  command = plan
  variables {
    site_roles_api_paths = true
  }
  override_data {
    target = data.terraform_remote_state.compute
    values = { outputs = { cms_roles = { frontend_role = "frontend" } } }
  }
  assert {
    condition     = length(aws_lb_listener_rule.site_roles_api) == 7
    error_message = "the paths stay on"
  }
}

run "compute_without_the_roles_output_reads_as_all" {
  command = plan
  override_data {
    target = data.terraform_remote_state.compute
    values = { outputs = {} }
  }
  assert {
    condition     = local.site_roles_compute_frontend_role == "all"
    error_message = "no cms_roles output = all (today's compute state)"
  }
}

# The switches come from envs/prod2/site-roles.json when the variables are unset (null) — whatever step the file is at.
run "the_switches_come_from_the_committed_file" {
  command = plan
  variables {
    site_roles_door      = null
    site_roles_api_paths = null
  }
  assert {
    condition     = local.site_roles_door_sw == jsondecode(file("../site-roles.json")).door && local.site_roles_paths_sw == jsondecode(file("../site-roles.json")).api_paths
    error_message = "with the variables unset, the door and the api paths are envs/prod2/site-roles.json's"
  }
}
