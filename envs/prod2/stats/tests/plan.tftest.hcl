# Offline checks of the stats stack (mock AWS provider: no AWS call, no state; the random provider runs for real).
# By hand, from the repo root:
#   docker run --rm --cpuset-cpus=2-31 --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/stats hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
# What is pinned:
#   - EVERYTHING IS A CREATE: the runs walk the real apply order on ONE state (repos → full parked → unparked); the
#     repositories are the same objects at every step, and on every SHARED object (the public ALB's SG + HTTPS
#     listener, the stats own RDS instance's SG, the internal ALB + its SG) the stack holds only its own rule / listener /
#     certificate resources, by name (no shared resource is declared here, so none can be changed or destroyed).
#   - THE PUBLIC PATHS: rules 500–509 exactly; /v1/ingest is a 404 on every public host and is never forwarded, nor in
#     a CloudFront behaviour; every forward on the CloudFront origin needs the origin header; https-only everywhere.
#   - THE ADMIN HOST: open access for now (operator 2026-11-30) — no source_ip condition, the app's sign-in only.
#   - statd.json / the app's env as the kit (statd 0.5.0 / app 0.4.0) needs them; no secret value anywhere.
# The data state is mocked as on PROD after the old shared stores were retired (2026-12-18): product_db only.

# This stack's own services at work: pinned, because tf-run.sh runs these tests on both sides of the move
# (tests/control-home.tftest.hcl has the other side).
variables {
  control_home = "usw2"
}

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z000000000000000000" }
  }
  mock_data "aws_lb" {
    defaults = {
      arn             = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/gkoi-prod2-engine-internal/1111111111111111"
      dns_name        = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com"
      security_groups = ["sg-internal-alb"]
    }
  }
  mock_data "aws_subnet" {
    defaults = { cidr_block = "10.10.0.0/20" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000001"
      domain_validation_options = [
        { domain_name = "stats.gkoi.com", resource_record_name = "_x.stats.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
        { domain_name = "stats-origin.gkoi.com", resource_record_name = "_x.stats-origin.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
        { domain_name = "stats-admin.gkoi.com", resource_record_name = "_x.stats-admin.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      ]
    }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { revision = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000001" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-engine-internal/1111111111111111/0000000000008860" }
  }
}

# The four target groups: distinct ARNs (the rule table names a group by its ARN).
override_resource {
  target = module.stack[0].aws_lb_target_group.statd
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-statd-8997/0000000000000001" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.statd_live
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-statd-live-8998/0000000000000002" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.app
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-stats-app-8860/0000000000000003" }
}
override_resource {
  target = module.stack[0].aws_lb_target_group.app_internal
  values = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-p2-stats-app-int/0000000000000004" }
}

# us-east-1: only the CloudFront certificate.
mock_provider "aws" {
  alias = "use1"
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002"
      domain_validation_options = [
        { domain_name = "stats.gkoi.com", resource_record_name = "_x.stats.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      ]
    }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-1"
      home_cidr               = "10.10.0.0/16"
      home_public_subnet_ids  = ["subnet-a", "subnet-b"]
      home_private_subnet_ids = ["subnet-p1", "subnet-p2"]
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_security_group_id = "sg-alb"
      https_listener_arn    = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000443"
      alb_dns_name          = "gkoi-prod2-alb-1.us-west-2.elb.amazonaws.com"
      alb_zone_id           = "Z1H1FL5HABSF5"
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf" }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      cluster_name = "gkoi-prod2"
      cluster_arn  = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2"
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------
# Step 1 of the apply order: repos only.
# ---------------------------------------------------------------------------------------------------------------
run "repos_only" {
  command = apply

  # Explicit since 2026-11-30: the committed default moved to "full" for the apply's step 3 (the switches are commits).
  variables {
    stage = "repos"
  }

  assert {
    condition     = length(module.stack) == 0
    error_message = "stage = repos must create nothing but the repositories"
  }
  assert {
    condition     = jsonencode(sort([for r in aws_ecr_repository.stats : r.name])) == jsonencode(["gkoi/statd", "gkoi/stats-app"])
    error_message = "the two repositories"
  }
  assert {
    condition     = alltrue([for r in aws_ecr_repository.stats : r.image_tag_mutability == "IMMUTABLE" && r.image_scanning_configuration[0].scan_on_push])
    error_message = "immutable tags + scan on push"
  }
  assert {
    condition     = output.secrets_to_fill == null && output.listener_rule_table == null
    error_message = "nothing else before stage = full"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# Step 3: the rest, parked.
# ---------------------------------------------------------------------------------------------------------------
run "full_parked" {
  command = apply
  variables {
    stage  = "full"
    parked = true # explicit since 2026-11-30: the committed default moved to false (step 6)
  }

  # The repositories are the SAME objects as after step 1 (nothing replaced by the stage switch).
  assert {
    condition     = jsonencode(output.repositories) == jsonencode(run.repos_only.repositories)
    error_message = "the stage switch must not touch the repositories"
  }

  # --- the public listener: exactly these rules ----------------------------------------------------------------
  assert {
    condition = jsonencode(output.listener_rule_table) == jsonencode({
      "500" = "host=stats-admin.gkoi.com,stats-origin.gkoi.com path=/v1/ingest,/v1/ingest/* => fixed:404"
      "501" = "host=stats-origin.gkoi.com path=/v1/collect method=OPTIONS,POST x-origin-verify×1 => forward:statd:8997"
      "502" = "host=stats-origin.gkoi.com path=/v1/events/* method=POST x-origin-verify×1 => forward:statd:8997"
      "503" = "host=stats-origin.gkoi.com path=/v1/sources/gkoi-live/events method=POST x-origin-verify×1 => forward:statd:8998"
      "504" = "host=stats-origin.gkoi.com path=/healthz method=GET x-origin-verify×1 => forward:statd:8997"
      "505" = "host=stats-origin.gkoi.com => fixed:404"
      "506" = "host=stats-admin.gkoi.com path=/,/assets/*,/v1/auth/* => forward:stats-app:8860"
      "507" = "host=stats-admin.gkoi.com path=/v1/game/*,/v1/gkoi-live/* => forward:stats-app:8860"
      "509" = "host=stats-admin.gkoi.com => fixed:404"
    })
    error_message = "the rule table: ${jsonencode(output.listener_rule_table)}"
  }
  assert {
    condition     = alltrue([for p, _ in output.listener_rule_table : tonumber(p) >= 500 && tonumber(p) <= 509])
    error_message = "every rule within 500–509 (clear of files 300–321)"
  }
  # /v1/ingest: never forwarded by a public rule, 404 first on both ALB hosts, no CloudFront behaviour for it.
  assert {
    condition     = alltrue([for p, l in output.listener_rule_table : !(strcontains(l, "ingest") && strcontains(l, "forward"))])
    error_message = "a public rule forwards /v1/ingest"
  }
  assert {
    condition     = output.listener_rule_table["500"] == "host=stats-admin.gkoi.com,stats-origin.gkoi.com path=/v1/ingest,/v1/ingest/* => fixed:404"
    error_message = "/v1/ingest must be the FIRST stats rule, a 404 on both hosts"
  }
  assert {
    condition     = !anytrue([for p in output.endpoints.cloudfront.ordered_paths : strcontains(p, "ingest")])
    error_message = "a CloudFront behaviour names /v1/ingest"
  }
  # Every forward on the CloudFront origin host needs the origin header.
  assert {
    condition     = alltrue([for p, l in output.listener_rule_table : strcontains(l, "x-origin-verify×1") if strcontains(l, "host=stats-origin.gkoi.com ") && strcontains(l, "forward")])
    error_message = "an origin forward without the origin header"
  }
  # The admin host: open access for now — no source_ip condition anywhere, and it forwards only to the app.
  assert {
    condition     = alltrue([for p, l in output.listener_rule_table : !strcontains(l, "source=")]) && !output.endpoints.admin_source_restricted
    error_message = "the admin pages are open access (operator 2026-11-30): no source_ip rule"
  }
  assert {
    condition     = alltrue([for p, l in output.listener_rule_table : strcontains(l, "forward:stats-app:") || strcontains(l, "fixed:404") if strcontains(l, "host=stats-admin.gkoi.com ")])
    error_message = "the admin host reaches only the app (or 404)"
  }

  # --- the internal ALB: statd → the app, /v1/ingest + health only ---------------------------------------------
  assert {
    condition     = jsonencode(output.internal_rule_table) == jsonencode({ "10" = "path=/healthz,/v1/ingest => forward:stats-app-int:8860" })
    error_message = "the internal listener: ${jsonencode(output.internal_rule_table)}"
  }

  # --- CloudFront ----------------------------------------------------------------------------------------------
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.viewer_protocol_policies) == jsonencode(["https-only"])
    error_message = "every behaviour https-only (no redirects)"
  }
  assert {
    condition     = jsonencode(sort(output.endpoints.cloudfront.ordered_paths)) == jsonencode(["/healthz", "/v1/collect", "/v1/events/*", "/v1/sources/gkoi-live/events"])
    error_message = "the statd behaviours: ${jsonencode(output.endpoints.cloudfront.ordered_paths)}"
  }
  # Every statd behaviour: the MANAGED AllViewerExceptHostHeader origin request policy (Authorization, Content-Encoding,
  # the X-Matchd-* headers, CloudFront-Viewer-Address / -Country; the origin's own Host) and caching disabled.
  assert {
    condition     = alltrue([for p, b in output.endpoints.cloudfront.ordered : b.origin_request_policy == "b689b0a8-53d0-40ab-baf2-68738e2966ac" && b.cache_policy == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"]) && length(output.endpoints.cloudfront.ordered) == 4
    error_message = "each statd behaviour: AllViewerExceptHostHeader + CachingDisabled: ${jsonencode(output.endpoints.cloudfront.ordered)}"
  }
  assert {
    condition     = output.endpoints.cloudfront.ordered["/healthz"].methods == "GET,HEAD" && output.endpoints.cloudfront.default_cache_policy == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" && output.endpoints.cloudfront.ordered["/v1/collect"].methods == "DELETE,GET,HEAD,OPTIONS,PATCH,POST,PUT"
    error_message = "/healthz: CloudFront's smallest method set (GET, HEAD); the intakes take POST"
  }
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.default_methods) == jsonencode(["GET", "HEAD"]) && jsonencode(output.endpoints.cloudfront.aliases) == jsonencode(["stats.gkoi.com"])
    error_message = "the default behaviour: GET/HEAD only"
  }
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.origins) == jsonencode([{ domain = "stats-origin.gkoi.com", protocol = "https-only", headers = ["X-Origin-Verify"] }])
    error_message = "one origin, https, locked by the header"
  }
  assert {
    condition     = jsonencode(output.endpoints.dns) == jsonencode(["stats-admin.gkoi.com A alias", "stats-origin.gkoi.com A alias", "stats.gkoi.com A alias", "stats.gkoi.com AAAA alias"])
    error_message = "the records: ${jsonencode(output.endpoints.dns)}"
  }

  # --- statd.json (0.5.0: two listeners, client keys, no site token for GKOI Live) -----------------------------
  assert {
    condition     = output.endpoints.statd_forward_url == "http://internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com:8860" && module.stack[0].statd_config.forward.url == output.endpoints.statd_forward_url
    error_message = "statd forwards to the app through the internal ALB :8860"
  }
  assert {
    condition     = module.stack[0].statd_config.listen == "0.0.0.0:8997" && module.stack[0].statd_config.gkoi_live.listen == "0.0.0.0:8998"
    error_message = "the two listeners"
  }
  assert {
    condition     = jsonencode([for k in module.stack[0].statd_config.gkoi_live.keys : k.name]) == jsonencode(["current", "next"]) && !contains(keys(module.stack[0].statd_config.gkoi_live), "jwks_url") && !contains(keys(module.stack[0].statd_config.gkoi_live), "key_file")
    error_message = "GKOI Live: the client keys current + next, no site token, no 0.3.0 key_file"
  }
  assert {
    condition     = module.stack[0].statd_config.identity.jwks_url == "https://www.gkoi.com/.well-known/labs-jwks.json" && module.stack[0].statd_config.env == "prod" && module.stack[0].statd_config.gkoi_live.env == "prod"
    error_message = "the browser intake verifies the site's labs tokens; env prod"
  }
  assert {
    condition     = module.stack[0].statd_config.address_header == "CloudFront-Viewer-Address" && module.stack[0].statd_config.country_header == "CloudFront-Viewer-Country" && jsonencode(module.stack[0].statd_config.proxy_peers) == jsonencode(["10.10.0.0/20", "10.10.0.0/20"])
    error_message = "statd trusts CloudFront's address header, from the ALB's subnets only"
  }
  assert {
    condition     = jsonencode(module.stack[0].statd_config.regions) == jsonencode({ apne1 = "/etc/statd/keys/apne1.key", apse1 = "/etc/statd/keys/apse1.key", euc1 = "/etc/statd/keys/euc1.key", use1 = "/etc/statd/keys/use1.key", usw2 = "/etc/statd/keys/usw2.key" })
    error_message = "one key file per region"
  }

  # --- the app's env: the real client address for the sign-in limit, a Secure cookie, TLS, no password ----------
  assert {
    condition     = module.stack[0].app_env.STATS_TRUST_PROXY == "10.10.0.0/16" && module.stack[0].app_env.STATS_COOKIE_SECURE == "true"
    error_message = "STATS_TRUST_PROXY = the ALBs' hop (the VPC); STATS_COOKIE_SECURE = true"
  }
  assert {
    condition     = module.stack[0].app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg-stats.abc.us-west-2.rds.amazonaws.com:5432/stats?sslmode=no-verify" && module.stack[0].app_env.STATS_DATABASE_PASSWORD_FILE == "/run/stats/db_password"
    error_message = "the database URL without its password; the password from a file"
  }

  # --- secrets: names only, never a value -----------------------------------------------------------------------
  assert {
    condition = jsonencode(sort(keys(output.secrets_to_fill))) == jsonencode([
      "gkoi/prod2/stats/ADMIN_INITIAL_PASSWORD", "gkoi/prod2/stats/DB_PASSWORD", "gkoi/prod2/stats/FORWARD_KEY",
      "gkoi/prod2/stats/GKOI_LIVE_KEY_CURRENT", "gkoi/prod2/stats/GKOI_LIVE_KEY_NEXT",
      "gkoi/prod2/stats/MATCHD_KEY_apne1", "gkoi/prod2/stats/MATCHD_KEY_apse1", "gkoi/prod2/stats/MATCHD_KEY_euc1", "gkoi/prod2/stats/MATCHD_KEY_use1", "gkoi/prod2/stats/MATCHD_KEY_usw2",
    ])
    error_message = "the secrets: ${jsonencode(sort(keys(output.secrets_to_fill)))}"
  }
  assert {
    condition     = length(module.stack[0].exec_secrets["stats-db-bootstrap"]) == 2 && contains(module.stack[0].exec_secrets["stats-db-bootstrap"], "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-0000-AbCdEf") && length(module.stack[0].exec_secrets["stats-app"]) == 3 && length(module.stack[0].exec_secrets["statd"]) == 8
    error_message = "least privilege: the bootstrap reads the master + DB_PASSWORD only; the app 3; statd 3 + one per region"
  }
  assert {
    condition     = alltrue([for k, c in module.stack[0].container_definitions : !strcontains(c, "gksk_") && !strcontains(c, "BEGIN PRIVATE")])
    error_message = "no secret value in a container definition"
  }

  # --- everything is a create: what the stack holds on SHARED objects is its own rule / listener / certificate ---
  assert {
    condition = jsonencode(module.stack[0].shared_touch) == jsonencode({
      "alb-sg sg-alb"                           = ["egress 8860 -> stats-app", "egress 8997 -> statd", "egress 8998 -> statd"]
      "https-listener gkoi-prod2-alb:443"       = ["certificate stats-origin.gkoi.com", "rule 500", "rule 501", "rule 502", "rule 503", "rule 504", "rule 505", "rule 506", "rule 507", "rule 509"]
      "internal-alb gkoi-prod2-engine-internal" = ["listener 8860"]
      "internal-alb-sg sg-internal-alb"         = ["egress 8860 -> stats-app", "ingress 8860 <- statd"]
      "rds-stats-sg sg-pg-stats"                = ["ingress 5432 <- stats-app", "ingress 5432 <- stats-db-bootstrap"]
    })
    error_message = "shared objects: ${jsonencode(module.stack[0].shared_touch)}"
  }

  # --- the buffer EFS: mounts only through a mount target AND statd's access point --------------------------------
  assert {
    condition = jsonencode(module.stack[0].efs.allow_conditions) == jsonencode([
      { test = "Bool", variable = "elasticfilesystem:AccessedViaMountTarget", values = ["true"] },
      { test = "StringEquals", variable = "elasticfilesystem:AccessPointArn", values = [module.stack[0].efs.access_point_arn] },
    ]) && module.stack[0].efs.access_point_arn != ""
    error_message = "the EFS policy must allow mounts only via a mount target through statd's access point: ${jsonencode(module.stack[0].efs.allow_conditions)}"
  }

  # --- parked + the services' shape -----------------------------------------------------------------------------
  assert {
    condition     = !output.services.statd.running && !output.services["stats-app"].running
    error_message = "parked = true holds both services at 0"
  }
  assert {
    condition     = jsondecode(output.db_bootstrap.run_task_request).taskDefinition == "gkoi-prod2-stats-db-bootstrap" && jsondecode(output.db_bootstrap.run_task_request).networkConfiguration.awsvpcConfiguration.assignPublicIp == "DISABLED" && output.db_bootstrap.task_role_arn == null
    error_message = "the bootstrap's run-task request"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# Step 6: unparked (same state: only the service counts move).
# ---------------------------------------------------------------------------------------------------------------
run "unparked" {
  command = apply
  variables {
    stage      = "full"
    parked     = false
    app_parked = false
  }
  assert {
    condition     = output.services.statd.running && output.services["stats-app"].running
    error_message = "unparked"
  }
  assert {
    condition     = jsonencode(output.listener_rule_table) == jsonencode(run.full_parked.listener_rule_table)
    error_message = "the unpark must not change a rule"
  }
  assert {
    condition     = jsonencode(output.repositories) == jsonencode(run.repos_only.repositories)
    error_message = "the repositories stay the same objects"
  }
}

# Singapore (SPEC-MEDIA-SCALING-V1 §9), step 1: STAGED (the 2.0.3.0 commit before this one) — MATCHD_KEY_apse1 is created EMPTY, statd does not
# read it (its task would not start on an empty secret): statd's secrets, key files and STATD_REGIONS stay the four.
run "singapore_staged" {
  command = apply
  variables {
    stage                = "full"
    parked               = false
    statd_regions        = ["apne1", "euc1", "use1", "usw2"]
    statd_regions_staged = ["apse1"]
  }
  assert {
    condition     = contains(keys(output.secrets_to_fill), "gkoi/prod2/stats/MATCHD_KEY_apse1") && !contains(keys(module.stack[0].statd_config.regions), "apse1") && length(module.stack[0].exec_secrets["statd"]) == 7
    error_message = "apse1 staged: its secret exists, statd neither reads nor maps it"
  }
}

# Step 2 (after the value is put; now the default): apse1 moves into statd_regions, the staged list empties.
run "singapore_statd_region" {
  command = apply # the secrets' names are only known after the apply (as in "unparked")
  variables {
    stage                = "full"
    parked               = false
    statd_regions        = ["apne1", "apse1", "euc1", "use1", "usw2"]
    statd_regions_staged = []
  }
  assert {
    condition     = module.stack[0].statd_config.regions.apse1 == "/etc/statd/keys/apse1.key" && contains(keys(output.secrets_to_fill), "gkoi/prod2/stats/MATCHD_KEY_apse1")
    error_message = "apse1: its own key file + MATCHD_KEY_apse1 (the game stack's stats_key_secret_prefix + key)"
  }
  assert {
    condition     = length(module.stack[0].exec_secrets["statd"]) == 8
    error_message = "statd: 3 + one per region (five)"
  }
}

# --- refusals -----------------------------------------------------------------------------------------------------
run "staged_region_already_read_refused" {
  command = plan
  variables {
    statd_regions        = ["apne1", "apse1", "euc1", "use1", "usw2"]
    statd_regions_staged = ["apse1"]
  }
  expect_failures = [var.statd_regions_staged]
}

run "bad_stage_refused" {
  command = plan
  variables {
    stage = "everything"
  }
  expect_failures = [var.stage]
}

run "second_statd_refused" {
  command = plan
  variables {
    stage               = "full"
    statd_desired_count = 2
  }
  expect_failures = [var.statd_desired_count]
}

run "http_origin_refused" {
  command = plan
  variables {
    statd_origins = ["http://labs.gkoi.com"]
  }
  expect_failures = [var.statd_origins]
}
