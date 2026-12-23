# The two homes of the stats services (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B9; envs/prod2/control-home.json). Mock provider: no
# AWS call, no state. envs/prod2/va-stats is applied here beside this stack, with the same mocks, and the two are compared
# (here and not there, because this stack's lock file also has the random provider).
#   - home = usw2: this stack runs both services and its DNS records keep the old load balancer; no new state is read;
#   - home = use1: both services at 0, the two records on the new load balancer, the global half untouched;
#   - va-stats answers and runs exactly as this stack: rules 500–509, containers, environment, but for region + addresses.
# Delete the comparison together with this stack's regional half.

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
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000001" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { revision = 1 }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/gkoi-prod2-engine-internal/1111111111111111/0000000000008860" }
  }
}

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

# --- this stack ---

override_resource {
  target = aws_ecr_repository.stats["statd"]
  values = { repository_url = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/statd" }
}
override_resource {
  target = aws_ecr_repository.stats["stats-app"]
  values = { repository_url = "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/stats-app" }
}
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
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-old"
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
override_data {
  target = data.terraform_remote_state.va_edge
  values = {
    outputs = {
      alb_dns_name = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com"
      alb_zone_id  = "Z35SXDOTRQ7X7K"
    }
  }
}

# ---------------------------------------------------------------------------------------------------------------
# The new side, as it runs after the move.
# ---------------------------------------------------------------------------------------------------------------
run "va_stats" {
  command = apply
  module {
    source = "../va-stats"
  }
  variables {
    control_home      = "use1"
    control_idle_boot = []
    control_hold      = []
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
    target = data.aws_lb.internal
    values = {
      arn             = "arn:aws:elasticloadbalancing:us-east-1:127214190346:loadbalancer/app/gkoi-prod2-engine-internal/1111111111111111"
      dns_name        = "internal-gkoi-prod2-engine-internal-1.us-east-1.elb.amazonaws.com"
      security_groups = ["sg-internal-alb"]
    }
  }
  override_data {
    target = data.aws_subnet.public
    values = { cidr_block = "10.60.0.0/20" }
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
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db = {
          stats = { instance_id = "gkoi-prod2-pg-stats", endpoint = "gkoi-prod2-pg-stats.abc.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-pg-stats", master_secret_arn = null }
        }
        stats_efs_id                = "fs-stats"
        stats_efs_arn               = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-stats"
        stats_efs_access_point_id   = "fsap-statd"
        stats_efs_access_point_arn  = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-statd"
        stats_efs_security_group_id = "sg-stats-efs"
        efs_allow_conditions        = []
      }
    }
  }
  override_data {
    target = data.terraform_remote_state.stats
    values = { outputs = { origin_lock = "lock0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" } }
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.stats\":\"final\",\"efs.stats\":\"final\"}" }
  }

  assert {
    condition     = output.services.statd.running && output.services["stats-app"].running
    error_message = "home = use1 and nothing held: va-stats runs both"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# home = usw2: as before the move; and va-stats is the same.
# ---------------------------------------------------------------------------------------------------------------
run "home_usw2_runs_here" {
  command = apply
  variables {
    control_home = "usw2"
  }

  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 1, stats-app = 1 }) && !output.stage.parked
    error_message = "at usw2 this stack runs both services: ${jsonencode(module.stack[0].no_crossover.capacity)}"
  }
  assert {
    condition = jsonencode(module.stack[0].alb_host_targets) == jsonencode({
      "stats-admin.gkoi.com"  = "gkoi-prod2-alb-1.us-west-2.elb.amazonaws.com Z1H1FL5HABSF5"
      "stats-origin.gkoi.com" = "gkoi-prod2-alb-1.us-west-2.elb.amazonaws.com Z1H1FL5HABSF5"
    })
    error_message = "at usw2 both records stay on the old load balancer: ${jsonencode(module.stack[0].alb_host_targets)}"
  }
  assert {
    condition     = length(data.terraform_remote_state.va_edge) == 0
    error_message = "at usw2 no state of the new stacks may be read (it may not exist)"
  }
  assert {
    condition     = nonsensitive(length(output.origin_lock)) == 64
    error_message = "origin_lock hands va-stats the 64-character value"
  }

  # --- va-stats against this stack ---
  assert {
    condition     = jsonencode(run.va_stats.listener_rule_table) == jsonencode(output.listener_rule_table) && jsonencode(sort(keys(run.va_stats.listener_rule_table))) == jsonencode(["500", "501", "502", "503", "504", "505", "506", "507", "509"])
    error_message = "rules 500–509 differ: ${jsonencode(run.va_stats.listener_rule_table)}"
  }
  assert {
    condition     = jsonencode(run.va_stats.internal_rule_table) == jsonencode(output.internal_rule_table)
    error_message = "the internal :8860 rule differs"
  }
  assert {
    condition     = jsonencode(run.va_stats.services) == jsonencode(output.services)
    error_message = "service and family names differ: ${jsonencode(run.va_stats.services)}"
  }
  # Every container field and environment value (secrets by name): only the region in host names and the VPC range differ.
  assert {
    condition = alltrue([for s in ["statd", "stats-app"] :
      jsonencode([for c in jsondecode(run.va_stats.container_definitions[s]) : merge(c, { secrets = [for x in try(c.secrets, []) : x.name] })]) ==
      jsonencode([for c in jsondecode(replace(replace(module.stack[0].container_definitions[s], "us-west-2", "us-east-1"), "10.10.", "10.60.")) : merge(c, { secrets = [for x in try(c.secrets, []) : x.name] })])
    ])
    error_message = "a container of va-stats differs from this stack's by more than region and VPC range"
  }
}

# ---------------------------------------------------------------------------------------------------------------
# home = use1, on the same state: the regional half parked, the two records moved, the global half the same objects.
# ---------------------------------------------------------------------------------------------------------------
run "home_use1_parks_here" {
  command = apply
  variables {
    control_home = "use1"
    parked       = false # whatever this says
  }

  assert {
    condition     = jsonencode(module.stack[0].no_crossover.capacity) == jsonencode({ statd = 0, stats-app = 0 }) && output.stage.parked && !output.services.statd.running && !output.services["stats-app"].running
    error_message = "at use1 both services here are at 0: ${jsonencode(module.stack[0].no_crossover.capacity)}"
  }
  assert {
    condition = jsonencode(module.stack[0].alb_host_targets) == jsonencode({
      "stats-admin.gkoi.com"  = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com Z35SXDOTRQ7X7K"
      "stats-origin.gkoi.com" = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com Z35SXDOTRQ7X7K"
    })
    error_message = "at use1 both records are on the new load balancer: ${jsonencode(module.stack[0].alb_host_targets)}"
  }
  assert {
    condition     = jsonencode(output.endpoints) == jsonencode(run.home_usw2_runs_here.endpoints) && jsonencode(output.repositories) == jsonencode(run.home_usw2_runs_here.repositories)
    error_message = "CloudFront, the record names and the repositories stay the same objects"
  }
  assert {
    condition     = nonsensitive(output.origin_lock == run.home_usw2_runs_here.origin_lock)
    error_message = "the origin lock's value does not move"
  }
}

run "committed_switch" {
  command = plan

  assert {
    condition     = length(data.terraform_remote_state.va_edge) == (jsondecode(file("${path.module}/../control-home.json")).home == "use1" ? 1 : 0)
    error_message = "without the variable, the home is envs/prod2/control-home.json's"
  }
}

run "unknown_home_refused" {
  command = plan
  variables {
    control_home = "usw1"
  }
  expect_failures = [output.origin_lock]
}
