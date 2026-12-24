# Offline checks of SPEC-PROD-MOVE-TO-VIRGINIA-V3 B9 (mock provider: no AWS call, no state). Every run pins the switch
# except committed_switch, which follows envs/prod2/control-home.json whatever it says: tf-run.sh runs these before each
# plan, on both sides of the move.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_lb" {
    defaults = {
      arn             = "arn:aws:elasticloadbalancing:us-east-1:127214190346:loadbalancer/app/gkoi-prod2-engine-internal/1111111111111111"
      dns_name        = "internal-gkoi-prod2-engine-internal-1.us-east-1.elb.amazonaws.com"
      security_groups = ["sg-internal-alb"]
    }
  }
  mock_data "aws_subnet" {
    defaults = { cidr_block = "10.60.0.0/20" }
  }
  # The markers of the move as va-move makes them: none yet. A run that starts something overrides this.
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "{}" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-s3use1" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { revision = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:listener/app/gkoi-prod2-engine-internal/1111111111111111/0000000000008860" }
  }
}

override_resource {
  target = aws_security_group.statd
  values = { id = "sg-statd" }
}
override_resource {
  target = aws_security_group.app
  values = { id = "sg-stats-app" }
}
override_resource {
  target = aws_lb_target_group.statd
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-statd-8997/0000000000000001" }
}
override_resource {
  target = aws_lb_target_group.statd_live
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-statd-live-8998/0000000000000002" }
}
override_resource {
  target = aws_lb_target_group.app
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-stats-app-8860/0000000000000003" }
}
override_resource {
  target = aws_lb_target_group.app_internal
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-stats-app-int/0000000000000004" }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-new"
      home_cidr               = "10.60.0.0/16"
      home_public_subnet_ids  = ["subnet-a", "subnet-b"]
      home_private_subnet_ids = ["subnet-p1", "subnet-p2"]
      cluster_name            = "gkoi-prod2"
      cluster_arn             = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      alb_security_group_id = "sg-alb"
      https_listener_arn    = "arn:aws:elasticloadbalancing:us-east-1:127214190346:listener/app/gkoi-prod2-alb/0000000000000000/0000000000000443"
    }
  }
}
# Another product's store beside stats, so a wrong key would be caught.
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        fm    = { instance_id = "gkoi-prod2-pg-fm", endpoint = "gkoi-prod2-pg-fm.abc.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-fm", master_secret_arn = null }
        stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
      }
      stats_efs_id                = "fs-stats"
      stats_efs_arn               = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-stats"
      stats_efs_access_point_id   = "fsap-statd"
      stats_efs_access_point_arn  = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-statd"
      stats_efs_security_group_id = "sg-stats-efs"
      efs_allow_conditions        = [{ test = "StringEquals", variable = "elasticfilesystem:AccessPointArn", values = ["arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-statd"] }]
    }
  }
}
override_data {
  target = data.terraform_remote_state.stats
  values = { outputs = { origin_lock = "lock0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" } }
}

variables {
  control_home      = "usw2"
  control_idle_boot = []
  control_hold      = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "stats-app", "statd"]
}

# ---------------------------------------------------------------------------------------------------------------
# home = usw2: everything exists, nothing runs, nothing gets out.
# ---------------------------------------------------------------------------------------------------------------
run "before_the_switch" {
  command = apply

  # --- the regional half only ---
  # Every resource type of this root, by name: no CloudFront, certificate, DNS record, repository, disk, database, secret.
  assert {
    condition = jsonencode(sort(distinct(flatten([for f in fileset(path.module, "*.tf") : [for m in regexall("(?m)^\\s*resource\\s+\"([a-z0-9_]+)\"", file("${path.module}/${f}")) : m[0]]])))) == jsonencode([
      "aws_cloudwatch_log_group", "aws_iam_role", "aws_iam_role_policy", "aws_lb_listener", "aws_lb_listener_rule",
      "aws_lb_target_group", "aws_security_group", "aws_vpc_security_group_egress_rule", "aws_vpc_security_group_ingress_rule",
    ])
    error_message = "va-stats holds a resource type outside the regional half"
  }
  assert {
    condition     = length(flatten([for f in fileset(path.module, "*.tf") : regexall("(?m)^\\s*(provider|module)\\s+\"", file("${path.module}/${f}"))])) == 3
    error_message = "one provider (us-east-1) and the two services' modules, no more"
  }
  # The only global names: IAM roles, each beside its us-west-2 twin.
  assert {
    condition     = jsonencode(sort(concat([for r in aws_iam_role.exec : r.name], [aws_iam_role.statd_task.name]))) == jsonencode(["gkoi-prod2-exec-statd-use1", "gkoi-prod2-exec-stats-app-use1", "gkoi-prod2-task-statd-use1"])
    error_message = "every role name ends in -use1"
  }

  # --- parked ---
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 0, stats-app = 0 }) && !output.services.statd.running && !output.services["stats-app"].running
    error_message = "nothing runs before the switch: ${jsonencode(output.control)}"
  }

  # --- closed: HTTPS to the VPC and to S3 in us-east-1, the rest to named groups ---
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.https) == 0
    error_message = "no 0.0.0.0/0 rule before the switch"
  }
  assert {
    condition = (
      jsonencode({ for k, r in aws_vpc_security_group_egress_rule.https_vpc : k => "${r.security_group_id} ${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}" }) == jsonencode({ app = "sg-stats-app tcp 443-443 10.60.0.0/16", statd = "sg-statd tcp 443-443 10.60.0.0/16" }) &&
      jsonencode({ for k, r in aws_vpc_security_group_egress_rule.https_s3 : k => "${r.security_group_id} ${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.prefix_list_id}" }) == jsonencode({ app = "sg-stats-app tcp 443-443 pl-s3use1", statd = "sg-statd tcp 443-443 pl-s3use1" }) &&
      alltrue([for r in aws_vpc_security_group_egress_rule.https_s3 : r.cidr_ipv4 == null]) &&
      data.aws_ec2_managed_prefix_list.s3.name == "com.amazonaws.us-east-1.s3"
    )
    error_message = "both task groups: 443 to 10.60.0.0/16 and to the us-east-1 S3 prefix list only"
  }
  assert {
    condition = (
      aws_vpc_security_group_egress_rule.statd_to_internal_alb.referenced_security_group_id == "sg-internal-alb" &&
      aws_vpc_security_group_egress_rule.statd_to_efs.referenced_security_group_id == "sg-stats-efs" &&
      aws_vpc_security_group_egress_rule.to_rds_own.referenced_security_group_id == "sg-pg-stats" && aws_vpc_security_group_egress_rule.to_rds_own.security_group_id == "sg-stats-app"
    )
    error_message = "the other ways out: the internal ALB, statd's disk, the stats database"
  }

  # --- the doors into what other stacks own ---
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.rds_from_stats_own.security_group_id == "sg-pg-stats" && aws_vpc_security_group_ingress_rule.rds_from_stats_own.referenced_security_group_id == "sg-stats-app" && aws_vpc_security_group_ingress_rule.rds_from_stats_own.from_port == 5432 &&
      aws_vpc_security_group_ingress_rule.efs_from_statd.security_group_id == "sg-stats-efs" && aws_vpc_security_group_ingress_rule.efs_from_statd.referenced_security_group_id == "sg-statd" && aws_vpc_security_group_ingress_rule.efs_from_statd.from_port == 2049
    )
    error_message = "the stats database admits the app on 5432, the buffer disk admits statd on 2049"
  }
  assert {
    condition = jsonencode(output.shared_touch) == jsonencode({
      "alb-sg sg-alb"                           = ["egress 8860 -> stats-app", "egress 8997 -> statd", "egress 8998 -> statd"]
      "https-listener gkoi-prod2-alb:443"       = ["rule 500", "rule 501", "rule 502", "rule 503", "rule 504", "rule 505", "rule 506", "rule 507", "rule 509"]
      "internal-alb gkoi-prod2-engine-internal" = ["listener 8860"]
      "internal-alb-sg sg-internal-alb"         = ["egress 8860 -> stats-app", "ingress 8860 <- statd"]
      "rds-stats-sg sg-pg-stats"                = ["ingress 5432 <- stats-app"]
      "stats-efs-sg sg-stats-efs"               = ["ingress 2049 <- statd"]
    })
    error_message = "objects other stacks own: ${jsonencode(output.shared_touch)}"
  }

  # --- the public rules ---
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
    condition     = jsonencode(output.internal_rule_table) == jsonencode({ "10" = "path=/healthz,/v1/ingest => forward:stats-app-int:8860" })
    error_message = "the internal listener: ${jsonencode(output.internal_rule_table)}"
  }
  # The header value is the one the old stack gives out: CloudFront keeps sending it.
  assert {
    condition     = nonsensitive(alltrue([for r in aws_lb_listener_rule.intake : contains(flatten([for c in r.condition : [for h in c.http_header : h.values]]), "lock0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab")]))
    error_message = "each intake rule accepts the old stack's origin_lock value"
  }

  # --- the containers: us-east-1 throughout, each secret by its own name ---
  assert {
    condition     = alltrue([for c in output.container_definitions : !strcontains(c, "us-west-2") && !strcontains(c, "10.10.")])
    error_message = "a container still names us-west-2 or the old VPC"
  }
  assert {
    condition     = alltrue([for s, r in { statd = "statd", stats-app = "stats-app" } : alltrue([for c in jsondecode(output.container_definitions[s]) : c.image == "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/${r}@sha256:0000000000000000000000000000000000000000000000000000000000000001" && c.logConfiguration.options.awslogs-region == "us-east-1" && c.logConfiguration.options.awslogs-group == "/gkoi/prod2/ecs/${s}"])])
    error_message = "images from the us-east-1 replica, logs to us-east-1"
  }
  assert {
    condition = alltrue(flatten([for d in output.container_definitions : [for c in jsondecode(d) : [for x in try(c.secrets, []) :
      x.valueFrom == data.aws_secretsmanager_secret.stats[x.name == "STATS_ADMIN_PASSWORD" ? "ADMIN_INITIAL_PASSWORD" : x.name].arn
    ]]]))
    error_message = "a container's secret comes from another secret's ARN"
  }
  assert {
    condition = jsonencode(sort([for s in data.aws_secretsmanager_secret.stats : s.name])) == jsonencode([
      "gkoi/prod2/stats/ADMIN_INITIAL_PASSWORD", "gkoi/prod2/stats/DB_PASSWORD", "gkoi/prod2/stats/FORWARD_KEY",
      "gkoi/prod2/stats/GKOI_LIVE_KEY_CURRENT", "gkoi/prod2/stats/GKOI_LIVE_KEY_NEXT",
      "gkoi/prod2/stats/MATCHD_KEY_apne1", "gkoi/prod2/stats/MATCHD_KEY_apse1", "gkoi/prod2/stats/MATCHD_KEY_euc1", "gkoi/prod2/stats/MATCHD_KEY_use1", "gkoi/prod2/stats/MATCHD_KEY_usw2",
    ])
    error_message = "the ten looked-up secrets"
  }
  assert {
    condition     = length(output.exec_secrets) == 2 && length(output.exec_secrets.statd) == 8 && length(output.exec_secrets["stats-app"]) == 3
    error_message = "least privilege: statd 3 + one per region, the app 3, no other role"
  }
  assert {
    condition     = one(flatten([for s in data.aws_iam_policy_document.ecs_tasks_assume.statement : [for c in s.condition : tolist(c.values)[0] if c.variable == "aws:SourceArn"]])) == "arn:aws:ecs:us-east-1:127214190346:*"
    error_message = "the roles trust ECS in us-east-1"
  }
  assert {
    condition     = output.app_env.STATS_DATABASE_URL == "postgres://stats_app@gkoi-prod2-pg-stats.abc.us-east-1.rds.amazonaws.com:5432/stats?sslmode=no-verify" && output.app_env.STATS_TRUST_PROXY == "10.60.0.0/16"
    error_message = "the app: its own new database, the new VPC as the trusted hop"
  }
  assert {
    condition     = output.statd_config.forward.url == "http://internal-gkoi-prod2-engine-internal-1.us-east-1.elb.amazonaws.com:8860" && jsonencode(output.statd_config.proxy_peers) == jsonencode(["10.60.0.0/20", "10.60.0.0/20"])
    error_message = "statd: forwards through the new internal ALB, trusts the new public subnets"
  }
  assert {
    condition = (
      output.statd_config.listen == "0.0.0.0:8997" && output.statd_config.gkoi_live.listen == "0.0.0.0:8998" &&
      output.statd_config.env == "prod" && output.statd_config.gkoi_live.env == "prod" &&
      output.statd_config.address_header == "CloudFront-Viewer-Address" && output.statd_config.country_header == "CloudFront-Viewer-Country" &&
      output.statd_config.identity.jwks_url == "https://www.gkoi.com/.well-known/labs-jwks.json"
    )
    error_message = "statd: two listeners, env prod, CloudFront's address header, the site's labs tokens"
  }
  assert {
    condition = (
      jsonencode(output.statd_config.regions) == jsonencode({ for r in ["apne1", "apse1", "euc1", "use1", "usw2"] : r => "/etc/statd/keys/${r}.key" }) &&
      jsonencode([for k in output.statd_config.gkoi_live.keys : k.name]) == jsonencode(["current", "next"])
    )
    error_message = "statd's key files: one per region, and GKOI Live's current + next"
  }
  assert {
    condition     = output.app_env.STATS_COOKIE_SECURE == "true" && output.app_env.STATS_DATABASE_PASSWORD_FILE == "/run/stats/db_password"
    error_message = "the app: a Secure cookie, the database password from a file"
  }
  assert {
    condition = jsonencode({ for k, s in output.services : k => [s.service, s.family] }) == jsonencode({
      statd     = ["statd", "gkoi-prod2-statd"]
      stats-app = ["stats-app", "gkoi-prod2-stats-app"]
    })
    error_message = "the service and family names: ${jsonencode(output.services)}"
  }
}

run "idle_boot_runs_the_app_only" {
  command = apply
  variables {
    control_idle_boot = ["engine-api", "fm-api", "cms-api", "cms", "stats-app"]
  }

  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 0, stats-app = 1 })
    error_message = "P7: the app alone, though hold names it (hold counts only at use1): ${jsonencode(output.control)}"
  }
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.https) == 0
    error_message = "the idle boot stays closed"
  }
}

run "statd_is_never_idle_booted" {
  command = plan
  variables {
    control_idle_boot = ["stats-app", "statd"]
  }
  expect_failures = [output.control]
}

# ---------------------------------------------------------------------------------------------------------------
# home = use1, on the same state.
# ---------------------------------------------------------------------------------------------------------------
run "the_flip_with_everything_held" {
  command = apply
  variables {
    control_home = "use1"
  }

  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 0, stats-app = 0 })
    error_message = "S0 starts nothing: ${jsonencode(output.control)}"
  }
  # (Secrets by name: the mock makes a new ARN in every run.)
  assert {
    condition = alltrue([for s in ["statd", "stats-app"] :
      jsonencode([for c in jsondecode(output.container_definitions[s]) : merge(c, { secrets = [for x in try(c.secrets, []) : x.name] })]) ==
      jsonencode([for c in jsondecode(run.before_the_switch.container_definitions[s]) : merge(c, { secrets = [for x in try(c.secrets, []) : x.name] })])
    ])
    error_message = "the containers already have their live settings"
  }
  assert {
    condition     = jsonencode({ for k, r in aws_vpc_security_group_egress_rule.https : k => "${r.security_group_id} ${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}" }) == jsonencode({ app = "sg-stats-app tcp 443-443 0.0.0.0/0", statd = "sg-statd tcp 443-443 0.0.0.0/0" })
    error_message = "at use1 HTTPS is open for both"
  }
  assert {
    condition = (
      jsonencode({ for k, r in aws_vpc_security_group_egress_rule.https_vpc : k => "${r.security_group_id} ${r.cidr_ipv4}" }) == jsonencode({ app = "sg-stats-app 10.60.0.0/16", statd = "sg-statd 10.60.0.0/16" }) &&
      jsonencode({ for k, r in aws_vpc_security_group_egress_rule.https_s3 : k => "${r.security_group_id} ${r.prefix_list_id}" }) == jsonencode({ app = "sg-stats-app pl-s3use1", statd = "sg-statd pl-s3use1" })
    )
    error_message = "the flip only creates: the closed rules stay"
  }
}

run "hold_is_per_service" {
  command = apply
  variables {
    control_home      = "use1"
    control_idle_boot = ["stats-app"]
    control_hold      = ["stats-app"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\"}" }
  }
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 1, stats-app = 0 })
    error_message = "a held name is at 0 whatever idle_boot says, the other runs: ${jsonencode(output.control)}"
  }
}

run "nothing_held_runs_both" {
  command = apply
  variables {
    control_home = "use1"
    control_hold = []
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\",\"boxes\":5,\"started.stats\":\"2026-12-24T06:10:00Z\"}" }
  }
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 1, stats-app = 1 }) && output.services.statd.running && output.services["stats-app"].running
    error_message = "S15: one task each: ${jsonencode(output.control)}"
  }
}

run "app_parked_holds_the_app_only" {
  command = apply
  variables {
    control_home = "use1"
    control_hold = []
    app_parked   = true
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\"}" }
  }
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 1, stats-app = 0 })
    error_message = "app_parked: ${jsonencode(output.control)}"
  }
}

run "parked_holds_both" {
  command = apply
  variables {
    control_home = "use1"
    control_hold = []
    parked       = true
  }
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 0, stats-app = 0 })
    error_message = "parked: ${jsonencode(output.control)}"
  }
}

# --- the switch file --------------------------------------------------------------------------------------------------

run "committed_switch" {
  command = plan
  variables {
    control_home      = null
    control_idle_boot = null
    control_hold      = null
  }
  # It must pass at every step the file will be committed at: a full hold (S0, nothing started) and an empty one (S15).
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\"}" }
  }
  assert {
    condition     = jsonencode([output.control.home, output.control.idle_boot, output.control.hold]) == jsonencode([for k in ["home", "idle_boot", "hold"] : jsondecode(file("${path.module}/../control-home.json"))[k]])
    error_message = "without the variables the stack follows envs/prod2/control-home.json"
  }
}

run "unknown_home_refused" {
  command = plan
  variables {
    control_home = "usw1"
  }
  expect_failures = [output.control]
}

run "misspelt_service_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["stats_app", "statd"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\"}" }
  }
  expect_failures = [output.control]
}

# --- the markers of the move ------------------------------------------------------------------------------------------
# Each refusal below lacks ONE marker (or has one too many) and is otherwise a plan that passes.

run "usw2_does_not_read_the_markers" {
  command = plan
  variables {
    control_idle_boot = ["stats-app"]
  }
  assert {
    condition     = length(data.aws_ssm_parameter.move_state) == 0
    error_message = "before the switch no plan needs the parameter"
  }
}

run "the_app_needs_the_database_only" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["statd"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"started.cms\":\"2026-12-24T06:10:00Z\"}" }
  }
  assert {
    condition     = jsonencode(output.control.capacity) == jsonencode({ statd = 0, stats-app = 1 })
    error_message = "stats-app mounts no copied disk, and another product's start is not this stack's: ${jsonencode(output.control)}"
  }
}

run "the_app_without_the_final_database_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["statd"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"ready\",\"efs.stats\":\"final\"}" }
  }
  expect_failures = [output.control]
}

run "statd_without_the_final_database_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["stats-app"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"efs.stats\":\"final\"}" }
  }
  expect_failures = [output.control]
}

run "statd_without_the_final_disk_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["stats-app"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"copied\",\"efs.stats.at\":\"final\"}" }
  }
  expect_failures = [output.control]
}

run "markers_that_are_not_json_are_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "db.stats final" }
  }
  expect_failures = [output.control]
}

run "markers_that_are_not_an_object_are_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "[\"final\"]" }
  }
  expect_failures = [output.control]
}

# S8 on: the services run, started by the tool, and the file still holds them until S15.
run "holding_the_live_stats_is_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\",\"started.stats\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [output.control]
}

run "holding_one_of_the_two_live_stats_services_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = ["statd"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\",\"started.stats\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [output.control]
}

run "parking_the_live_stats_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    control_hold = []
    parked       = true
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\",\"started.stats\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [output.control]
}

# --- refusals ---------------------------------------------------------------------------------------------------------

run "second_statd_refused" {
  command = plan
  variables {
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
