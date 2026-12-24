# Offline checks of the HTTPS listener's rule table and the site-origin lock (mock provider: no AWS call, no state).
# tools/tf-run.sh runs them before every va-edge-alb plan / apply (in CodeBuild). By hand, from the repo root:
#   docker run --rm --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/va-edge-alb hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
# The tables below are the listener, one line per priority (output listener_rule_table): a rule change that is meant
# changes its line here in the same commit.

mock_provider "aws" {}

override_data {
  target = data.aws_acm_certificate.alb
  values = { arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000000" }
}
override_resource {
  target = aws_lb.this
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:loadbalancer/app/gkoi-prod2-alb/0000000000000000" }
}
override_resource {
  target = aws_lb_listener.http
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000080" }
}
override_resource {
  target = aws_lb_listener.https
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000443" }
}
override_resource {
  target = aws_lb_target_group.svc["cms"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-cms/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["engine-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-engine-api/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["fm-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-fm-api/0000000000000000" }
}
override_resource {
  target = aws_lb_target_group.svc["fm-web"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-fm-web/0000000000000000" }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                 = "vpc-1"
      home_cidr                   = "10.60.0.0/16"
      home_public_subnet_ids      = ["subnet-a", "subnet-b"]
      home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
      home_nat_public_ips         = ["44.200.0.60"]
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

# The site roles' mocks (2026-12-18): the api target group's ARN and the door secret's value, so a run with
# site_roles_door = true is a real test in every file (a mock ARN would otherwise be refused, an empty value too).
override_resource {
  target = aws_lb_target_group.svc["cms-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-cms-api/0000000000000000" }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_roles_door
  values = { secret_string = "door0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" }
}

variables {
  create_engine_internal_alb = false
  # The site roles' switches, pinned (never envs/prod2/site-roles.json's current step): off unless a run turns one on.
  site_roles_door          = false
  site_roles_api_paths     = false
  site_roles_frontend_role = "all"
}

# Lock off (the default): the listener as it is live on 2026-11-17 (18 rules + the default) PLUS ONE: 207, the labs
# host's keep-out robots.txt (owner 2026-11-17) = 19 rules. 2026-12-13: + 190 / 192, origin-cdn's character media route
# (SPEC-AVATAR-PACKAGE-UNIFIED-V1 §16) = 21 rules. 1.1.8 (P7): the files public rules are the rebuilt file
# server's paths in THREE rules (300–302, was two) and the old publishers rule 319 (/api/v1/admin/*) is gone = 19
# rules. Every other line is today's, unchanged.
run "lock_off_is_todays_table" {
  command = apply
  assert {
    condition = output.listener_rule_table == {
      "10"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=GET,HEAD x-origin-verify×1 => forward:engine-api"
      "11"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=OPTIONS x-origin-verify×1 => forward:engine-api"
      "12"  = "host=origin-live.gkoi.com x-origin-verify×1 => fixed:404"
      "13"  = "host=origin-live.gkoi.com => fixed:403"
      "110" = "host=engine.gkoi.com => forward:engine-api"
      "190" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET,HEAD => forward:cms"
      "192" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* => fixed:403"
      "200" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* method=GET,HEAD => forward:cms"
      "201" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* => fixed:403"
      "202" = "host=origin-cdn.gkoi.com => fixed:404"
      "207" = "host=origin-labs.gkoi.com path=/robots.txt method=GET,HEAD => fixed:200"
      "210" = "host=origin-labs.gkoi.com path=/content/labs/* method=GET,HEAD => forward:cms"
      "211" = "host=origin-labs.gkoi.com method=GET,HEAD => redirect:HTTP_302:www.gkoi.com/labs"
      "212" = "host=origin-labs.gkoi.com => fixed:403"
      "220" = "host=gkoi.com => redirect:HTTP_301:www.gkoi.com/#{path}"
      "230" = "host=origin-www.gkoi.com,www.gkoi.com => forward:cms"
      "300" = "host=files.gkoi.com path=/api/v1/healthz,/api/v1/readyz,/api/v2/assets => forward:fm-api"
      "301" = "host=files.gkoi.com path=/api/v2/assets/*,/api/v2/publish/*,/public/* => forward:fm-api"
      "302" = "host=files.gkoi.com path=/web/* => forward:fm-api"
      "320" = "host=files.gkoi.com source=44.200.0.60/32 => forward:fm-api"
      "321" = "host=files.gkoi.com => fixed:404"
    }
    error_message = "lock off must be today's 18 rules plus 207 (labs robots.txt), with the 1.1.8 files paths in 300–302 and no 319, plus 190 / 192 (the character media)"
  }
  assert {
    condition     = length(output.listener_rule_table) == 21 && aws_lb_listener_rule.cms_labs_robots.action[0].fixed_response[0].message_body == "User-agent: *\nDisallow: /\n" && aws_lb_listener_rule.cms_labs_robots.action[0].fixed_response[0].content_type == "text/plain"
    error_message = "21 rules; the robots body is exactly the two lines"
  }
  assert {
    condition = jsonencode({ for k, t in output.target_groups : k => [t.port, t.hosts, t.min_capacity, t.max_capacity] }) == jsonencode({
      cms        = [8080, ["origin-www.gkoi.com", "origin-cdn.gkoi.com", "origin-labs.gkoi.com", "www.gkoi.com"], 1, 1]
      cms-api    = [8080, [], 1, 1]
      engine-api = [8080, ["engine.gkoi.com"], 1, 1]
      fm-api     = [3200, ["files.gkoi.com"], 1, 1]
      fm-web     = [80, [], 1, 1]
    })
    error_message = "the target groups' ports, hosts and task limits: ${jsonencode(output.target_groups)}"
  }
  # An output that is gone fails here, before the stack that reads it fails at its plan (va-compute, media, stats, va-stats
  # and va-observability; engine_internal and private_services are in private-service-listeners.tftest.hcl).
  assert {
    condition     = alltrue([for o in [output.alb_arn_suffix, output.alb_dns_name, output.alb_zone_id, output.alb_security_group_id, output.https_listener_arn] : o != null && o != ""])
    error_message = "an output other stacks read is empty"
  }
  assert {
    condition     = length(data.aws_secretsmanager_secret_version.site_origin) == 0 && length(data.aws_cloudfront_distribution.site) == 0 && output.site_origin_lock.accepted_values == 0
    error_message = "lock off reads neither the secret nor CloudFront"
  }
  assert {
    condition     = output.listener_rule_max_values <= 5
    error_message = "an ALB rule takes at most 5 condition values"
  }
}

# What this stack must never own: DNS records and certificates belong to the switch and to us-east-1's existing wildcard,
# secrets to va-secrets. Read from the source, so a resource with count = 0 is refused too.
run "no_dns_no_certificate_no_secret" {
  command = plan
  assert {
    condition     = length(regexall("(?m)^\\s*resource\\s+\"aws_(route53_[a-z_]+|acm_certificate[a-z_]*|secretsmanager_[a-z_]+)\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 0 && length(fileset(path.module, "*.tf")) >= 7
    error_message = "va-edge-alb must hold no aws_route53_*, aws_acm_certificate* or aws_secretsmanager_* resource"
  }
  assert {
    condition     = data.aws_acm_certificate.alb.domain == "gkoi.com" && jsonencode(data.aws_acm_certificate.alb.statuses) == jsonencode(["ISSUED"]) && aws_lb_listener.https.certificate_arn == data.aws_acm_certificate.alb.arn
    error_message = "the listener serves the ISSUED gkoi.com certificate, looked up"
  }
  assert {
    condition     = toset(flatten(regexall("key\\s*=\\s*\"prod2/([^\"]+)/terraform.tfstate\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")])))) == toset(["va-edge-alb", "va-network"])
    error_message = "the only state this stack reads is va-network's (va-compute reads this one: reading it back would be a circle)"
  }
}

# Deletion protection follows envs/prod2/control-home.json: off until the switch (a new stack can be destroyed), then on.
run "deletion_protection_off_before_the_switch" {
  command = plan
  variables {
    control_home = "usw2"
  }
  assert {
    condition     = !aws_lb.this.enable_deletion_protection
    error_message = "home = usw2: no deletion protection"
  }
}

run "deletion_protection_on_after_the_switch" {
  command = plan
  variables {
    control_home = "use1"
  }
  assert {
    condition     = aws_lb.this.enable_deletion_protection
    error_message = "home = use1: deletion protection"
  }
}

run "an_unknown_home_is_refused" {
  command = plan
  variables {
    control_home = "us-east-1"
  }
  expect_failures = [aws_lb.this]
}

run "the_home_comes_from_the_committed_file" {
  command = plan
  assert {
    condition     = local.control_home == jsondecode(file("../control-home.json")).home
    error_message = "with the variable unset, the home is envs/prod2/control-home.json's"
  }
}

# The files' private rule takes its address from va-network; without one the plan stops.
run "no_nat_address_is_refused" {
  command = plan
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_vpc_id                 = "vpc-1"
        home_public_subnet_ids      = ["subnet-a", "subnet-b"]
        home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
        home_nat_public_ips         = []
        ecs_tasks_security_group_id = "sg-tasks"
        edge_cidrs                  = {}
      }
    }
  }
  expect_failures = [aws_lb_listener_rule.files_private]
}

# Lock on: 31 rules (1.1.8 P7: + the third files rule, − the publishers rule 319; 12-13: + 190–192 the character media); every cms forward demands the secret; a 403 closes each
# host; one door on origin-www.
run "lock_on" {
  command = apply
  variables {
    site_origin_lock = true
  }
  assert {
    condition = output.listener_rule_table == {
      "10"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=GET,HEAD x-origin-verify×1 => forward:engine-api"
      "11"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=OPTIONS x-origin-verify×1 => forward:engine-api"
      "12"  = "host=origin-live.gkoi.com x-origin-verify×1 => fixed:404"
      "13"  = "host=origin-live.gkoi.com => fixed:403"
      "110" = "host=engine.gkoi.com => forward:engine-api"
      "190" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET x-origin-verify×1 => forward:cms"
      "191" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=HEAD x-origin-verify×1 => forward:cms"
      "192" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* => fixed:403"
      "196" = "host=origin-cdn.gkoi.com path=/content/* method=GET x-origin-verify×1 => forward:cms"
      "197" = "host=origin-cdn.gkoi.com path=/content/* method=HEAD x-origin-verify×1 => forward:cms"
      "198" = "host=origin-cdn.gkoi.com path=/assets/* method=GET x-origin-verify×1 => forward:cms"
      "199" = "host=origin-cdn.gkoi.com path=/assets/* method=HEAD x-origin-verify×1 => forward:cms"
      "200" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* x-origin-verify×1 => fixed:403"
      "201" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* => fixed:403"
      "202" = "host=origin-cdn.gkoi.com x-origin-verify×1 => fixed:404"
      "203" = "host=origin-cdn.gkoi.com => fixed:403"
      "207" = "host=origin-labs.gkoi.com path=/robots.txt x-origin-verify×1 => fixed:200"
      "208" = "host=origin-labs.gkoi.com path=/content/labs/* method=GET x-origin-verify×1 => forward:cms"
      "209" = "host=origin-labs.gkoi.com path=/content/labs/* method=HEAD x-origin-verify×1 => forward:cms"
      "210" = "host=origin-labs.gkoi.com path=/content/labs/* x-origin-verify×1 => fixed:403"
      "211" = "host=origin-labs.gkoi.com method=GET,HEAD x-origin-verify×1 => redirect:HTTP_302:www.gkoi.com/labs"
      "212" = "host=origin-labs.gkoi.com => fixed:403"
      "220" = "host=gkoi.com => redirect:HTTP_301:www.gkoi.com/#{path}"
      "228" = "host=origin-www.gkoi.com path=/api/v1/app-updates/submissions*,/api/v1/app-updates/tool/info,/api/v1/downloads/* => forward:cms"
      "230" = "host=origin-www.gkoi.com,www.gkoi.com x-origin-verify×1 => forward:cms"
      "231" = "host=origin-www.gkoi.com,www.gkoi.com => fixed:403"
      "300" = "host=files.gkoi.com path=/api/v1/healthz,/api/v1/readyz,/api/v2/assets => forward:fm-api"
      "301" = "host=files.gkoi.com path=/api/v2/assets/*,/api/v2/publish/*,/public/* => forward:fm-api"
      "302" = "host=files.gkoi.com path=/web/* => forward:fm-api"
      "320" = "host=files.gkoi.com source=44.200.0.60/32 => forward:fm-api"
      "321" = "host=files.gkoi.com => fixed:404"
    }
    error_message = "lock on: the 31-rule table"
  }
  assert {
    condition     = length(output.listener_rule_table) == 31
    error_message = "31 rules with the lock on (28 + the character media 190–192)"
  }
  assert {
    condition     = output.site_origin_lock.accepted_values == 1 && output.listener_rule_max_values <= 5
    error_message = "one accepted value; no rule above the ALB's 5 (the two-value case is the next run)"
  }
  assert {
    condition     = nonsensitive(alltrue([for r in [aws_lb_listener_rule.cms, aws_lb_listener_rule.cms_cdn, aws_lb_listener_rule.cms_cdn_other, aws_lb_listener_rule.cms_labs, aws_lb_listener_rule.cms_labs_to_site] : alltrue(flatten([for c in r.condition : [for h in c.http_header : h.values == toset(["0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"])]]))]))
    error_message = "the accepted value is the secret's AWSCURRENT"
  }
}

# A rotation in flight (the secret has an AWSPENDING version): CURRENT + PENDING accepted, no rule above 5 values.
run "lock_on_with_a_pending_value" {
  command = apply
  variables {
    site_origin_lock = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_versions.site_origin
    values = { versions = [
      { version_id = "v1", version_stages = ["AWSCURRENT"], created_time = "2026-11-17T00:00:00Z", last_accessed_date = "2026-11-17" },
      { version_id = "v2", version_stages = ["AWSPENDING"], created_time = "2026-11-18T00:00:00Z", last_accessed_date = "2026-11-18" },
    ] }
  }
  assert {
    condition = output.listener_rule_table == {
      "10"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=GET,HEAD x-origin-verify×1 => forward:engine-api"
      "11"  = "host=origin-live.gkoi.com path=/api/v1/watch/* method=OPTIONS x-origin-verify×1 => forward:engine-api"
      "12"  = "host=origin-live.gkoi.com x-origin-verify×1 => fixed:404"
      "13"  = "host=origin-live.gkoi.com => fixed:403"
      "110" = "host=engine.gkoi.com => forward:engine-api"
      "190" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=GET x-origin-verify×2 => forward:cms"
      "191" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* method=HEAD x-origin-verify×2 => forward:cms"
      "192" = "host=origin-cdn.gkoi.com path=/api/v1/characters/0x* => fixed:403"
      "196" = "host=origin-cdn.gkoi.com path=/content/* method=GET x-origin-verify×2 => forward:cms"
      "197" = "host=origin-cdn.gkoi.com path=/content/* method=HEAD x-origin-verify×2 => forward:cms"
      "198" = "host=origin-cdn.gkoi.com path=/assets/* method=GET x-origin-verify×2 => forward:cms"
      "199" = "host=origin-cdn.gkoi.com path=/assets/* method=HEAD x-origin-verify×2 => forward:cms"
      "200" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* x-origin-verify×2 => fixed:403"
      "201" = "host=origin-cdn.gkoi.com path=/assets/*,/content/* => fixed:403"
      "202" = "host=origin-cdn.gkoi.com x-origin-verify×2 => fixed:404"
      "203" = "host=origin-cdn.gkoi.com => fixed:403"
      "207" = "host=origin-labs.gkoi.com path=/robots.txt x-origin-verify×2 => fixed:200"
      "208" = "host=origin-labs.gkoi.com path=/content/labs/* method=GET x-origin-verify×2 => forward:cms"
      "209" = "host=origin-labs.gkoi.com path=/content/labs/* method=HEAD x-origin-verify×2 => forward:cms"
      "210" = "host=origin-labs.gkoi.com path=/content/labs/* x-origin-verify×2 => fixed:403"
      "211" = "host=origin-labs.gkoi.com method=GET,HEAD x-origin-verify×2 => redirect:HTTP_302:www.gkoi.com/labs"
      "212" = "host=origin-labs.gkoi.com => fixed:403"
      "220" = "host=gkoi.com => redirect:HTTP_301:www.gkoi.com/#{path}"
      "228" = "host=origin-www.gkoi.com path=/api/v1/app-updates/submissions*,/api/v1/app-updates/tool/info,/api/v1/downloads/* => forward:cms"
      "230" = "host=origin-www.gkoi.com,www.gkoi.com x-origin-verify×2 => forward:cms"
      "231" = "host=origin-www.gkoi.com,www.gkoi.com => fixed:403"
      "300" = "host=files.gkoi.com path=/api/v1/healthz,/api/v1/readyz,/api/v2/assets => forward:fm-api"
      "301" = "host=files.gkoi.com path=/api/v2/assets/*,/api/v2/publish/*,/public/* => forward:fm-api"
      "302" = "host=files.gkoi.com path=/web/* => forward:fm-api"
      "320" = "host=files.gkoi.com source=44.200.0.60/32 => forward:fm-api"
      "321" = "host=files.gkoi.com => fixed:404"
    }
    error_message = "rotation: the same 31 rules, two accepted values each"
  }
  assert {
    condition     = output.site_origin_lock.accepted_values == 2 && output.listener_rule_max_values == 5
    error_message = "two accepted values and no rule above the ALB's 5"
  }
  assert {
    condition     = nonsensitive(alltrue(flatten([for c in aws_lb_listener_rule.cms.condition : [for h in c.http_header : h.values == toset(["0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210"])]])))
    error_message = "the accepted values are AWSCURRENT + AWSPENDING"
  }
}

# The same value under both stages (the moment between the two halves of `promote`): ONE accepted value.
run "pending_equal_to_current" {
  command = plan
  variables {
    site_origin_lock = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_versions.site_origin
    values = { versions = [{ version_id = "v2", version_stages = ["AWSCURRENT", "AWSPENDING"], created_time = "2026-11-18T00:00:00Z", last_accessed_date = "2026-11-18" }] }
  }
  override_data {
    target = data.aws_secretsmanager_secret_version.site_origin_pending
    values = { secret_string = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
  }
  assert {
    condition     = nonsensitive(length(local.site_secrets)) == 1
    error_message = "equal values collapse to one"
  }
}

# A value stored with a trailing newline (or any character outside [A-Za-z0-9_-]) stops the plan.
run "a_malformed_secret_stops_the_plan" {
  command = plan
  variables {
    site_origin_lock = true
  }
  override_data {
    target = data.aws_secretsmanager_secret_version.site_origin
    values = { secret_string = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n" }
  }
  expect_failures = [aws_lb_listener_rule.cms_cdn]
}

# A distribution still deploying stops the plan.
run "cloudfront_in_progress_stops_the_plan" {
  command = plan
  variables {
    site_origin_lock = true
  }
  override_data {
    target = data.aws_cloudfront_distribution.site
    values = { status = "InProgress" }
  }
  expect_failures = [aws_lb_listener_rule.cms]
}

run "no_open_door" {
  command = plan
  variables {
    site_origin_lock      = true
    cms_origin_open_paths = []
  }
  assert {
    condition     = length(aws_lb_listener_rule.cms_origin_open) == 0
    error_message = "[] = no door"
  }
}

run "open_paths_must_be_api" {
  command = plan
  variables {
    site_origin_lock      = true
    cms_origin_open_paths = ["/*"]
  }
  expect_failures = [var.cms_origin_open_paths]
}

# 1.1.8 (P7): files.gkoi.com's public paths are the rebuilt file server's; the private doors stay private.
run "files_public_paths_are_the_file_servers" {
  command = plan
  assert {
    condition = (
      toset(flatten([for r in aws_lb_listener_rule.files_public : flatten([for c in r.condition : [for p in c.path_pattern : p.values]])])) ==
      toset(["/api/v1/healthz", "/api/v1/readyz", "/api/v2/assets", "/api/v2/assets/*", "/api/v2/publish/*", "/public/*", "/web/*"])
    )
    error_message = "the public files paths are exactly the health pair + pull + publish + public + web"
  }
  assert {
    condition     = length(aws_lb_listener_rule.files_public) == 3 && alltrue([for r in aws_lb_listener_rule.files_public : r.priority >= 300 && r.priority < 320])
    error_message = "three public rules, all below the private rule 320"
  }
  assert {
    condition     = length([for k, v in output.listener_rule_table : k if strcontains(v, "/api/v1/admin")]) == 0
    error_message = "no rule forwards the old /api/v1/admin/* (rule 319 removed)"
  }
}

run "files_admin_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/api/v2/*"]
  }
  expect_failures = [var.fm_public_paths]
}

run "files_ops_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/o?s/*"]
  }
  expect_failures = [var.fm_public_paths]
}

run "files_catch_all_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/*"]
  }
  expect_failures = [var.fm_public_paths]
}

# Audit of acf1ad4 #3: the literal-prefix guarantee (each refused case below passed the old sample check, or would).
run "files_ops_subtree_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/ops/api/*"]
  }
  expect_failures = [var.fm_public_paths]
}

run "files_admin_exact_path_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/api/v2/admin/sync"]
  }
  expect_failures = [var.fm_public_paths]
}

run "files_api_wildcard_is_never_public" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/api/*"]
  }
  expect_failures = [var.fm_public_paths]
}

run "files_unbalanced_paren_is_refused" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/api/v2/*("]
  }
  expect_failures = [var.fm_public_paths]
}

# The guarantee does not over-refuse: a wildcard-free path shorter than a private prefix, and siblings, stay allowed.
run "files_near_misses_are_allowed" {
  command = plan
  variables {
    fm_public_paths = ["/api/v1/healthz", "/api", "/api/v2/adm", "/api/v2/assets/*"]
  }
  assert {
    condition     = length(aws_lb_listener_rule.files_public) == 2
    error_message = "four allowed patterns = two rules"
  }
}

# 2026-12-13 (SPEC-AVATAR-PACKAGE-UNIFIED-V1 §16): origin-cdn's media routes — never a broad /api pattern, at most 2.
run "cdn_media_path_must_be_narrow" {
  command = plan
  variables {
    cms_cdn_media_paths = ["/api/v1/*"]
  }
  expect_failures = [var.cms_cdn_media_paths]
}

run "cdn_media_path_must_be_api_v1" {
  command = plan
  variables {
    cms_cdn_media_paths = ["/*"]
  }
  expect_failures = [var.cms_cdn_media_paths]
}

run "cdn_media_paths_at_most_two" {
  command = plan
  variables {
    cms_cdn_media_paths = ["/api/v1/a/*", "/api/v1/b/*", "/api/v1/c/*"]
  }
  expect_failures = [var.cms_cdn_media_paths]
}

# Two media paths, lock on: 190–195, no rule above 5 values, the /content + /assets rules keep 196–203.
run "cdn_two_media_paths_lock_on" {
  command = plan
  variables {
    site_origin_lock    = true
    cms_cdn_media_paths = ["/api/v1/characters/0x*", "/api/v1/arenas/0x*"]
  }
  assert {
    condition = (
      toset([for r in aws_lb_listener_rule.cms_cdn_media : r.priority]) == toset([190, 191, 193, 194]) &&
      toset([for r in aws_lb_listener_rule.cms_cdn_media_refused : r.priority]) == toset([192, 195]) &&
      toset([for r in aws_lb_listener_rule.cms_cdn_locked : r.priority]) == toset([196, 197, 198, 199])
    )
    error_message = "two media paths fill 190–195; 196–199 unchanged"
  }
}

run "cdn_no_media_paths" {
  command = plan
  variables {
    cms_cdn_media_paths = []
  }
  assert {
    condition     = length(aws_lb_listener_rule.cms_cdn_media) == 0 && length(aws_lb_listener_rule.cms_cdn_media_refused) == 0
    error_message = "[] = no media rules"
  }
}
