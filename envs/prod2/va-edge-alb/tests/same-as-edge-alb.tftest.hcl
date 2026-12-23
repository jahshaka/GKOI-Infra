# The new load balancers answer exactly as the old ones (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B5): envs/prod2/edge-alb is planned
# here beside this stack, with the same mocks, and the two are compared. Mock provider: no AWS call, no state.
# Delete this file together with envs/prod2/edge-alb.

mock_provider "aws" {}

# --- both stacks ---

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
  target = aws_lb_target_group.svc["cms-api"]
  values = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-p2-cms-api/0000000000000000" }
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
  target = data.aws_secretsmanager_secret_version.live_origin
  values = { secret_string = "live0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_origin
  values = { secret_string = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" }
}
override_data {
  target = data.aws_secretsmanager_secret_versions.site_origin
  values = { versions = [{ version_id = "v1", version_stages = ["AWSCURRENT"], created_time = "2026-11-17T00:00:00Z", last_accessed_date = "2026-11-17" }] }
}
override_data {
  target = data.aws_secretsmanager_secret_version.site_roles_door
  values = { secret_string = "door0123456789abcdef0123456789abcdef0123456789abcdef0123456789ab" }
}
override_data {
  target = data.aws_cloudfront_distribution.site
  values = { status = "Deployed" }
}

# --- this stack (the old one overrides the network again in its runs) ---

override_data {
  target = data.aws_acm_certificate.alb
  values = { arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000000" }
}
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                 = "vpc-new"
      home_public_subnet_ids      = ["subnet-a", "subnet-b"]
      home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
      home_nat_public_ips         = ["44.200.0.60"]
      ecs_tasks_security_group_id = "sg-tasks"
      edge_cidrs                  = { euc1 = "10.20.0.0/16" }
    }
  }
}

variables {
  create_engine_internal_alb = false
}

# As PROD runs: the switches of envs/prod2/site-roles.json, the site-origin lock at its default.
run "old_as_committed" {
  command = apply
  module {
    source = "../edge-alb"
  }
  override_resource {
    target = aws_acm_certificate.alb
    values = {
      arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [
        for h in ["engine.gkoi.com", "origin-www.gkoi.com", "origin-cdn.gkoi.com", "origin-labs.gkoi.com", "www.gkoi.com", "files.gkoi.com", "origin-live.gkoi.com", "gkoi.com"] :
        { domain_name = h, resource_record_name = "_x.${h}.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." }
      ]
    }
  }
  override_resource {
    target = aws_acm_certificate_validation.alb
    values = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000" }
  }
  override_data {
    target = data.terraform_remote_state.compute
    values = { outputs = {} }
  }
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_vpc_id                 = "vpc-old"
        home_public_subnet_ids      = ["subnet-a", "subnet-b"]
        home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
        home_nat_public_ips         = ["32.189.104.202"]
        ecs_tasks_security_group_id = "sg-tasks"
        edge_cidrs                  = { euc1 = "10.20.0.0/16" }
      }
    }
  }
}

run "new_as_committed" {
  command = apply
  assert {
    condition = (
      { for k, v in output.listener_rule_table : k => v if k != "320" } == { for k, v in run.old_as_committed.listener_rule_table : k => v if k != "320" } &&
      length(output.listener_rule_table) >= 21 && output.listener_rule_count == run.old_as_committed.listener_rule_count
    )
    error_message = "every rule but 320 is the old stack's, line for line"
  }
  assert {
    condition = (
      run.old_as_committed.listener_rule_table["320"] == "host=files.gkoi.com source=32.189.104.202/32 => forward:fm-api" &&
      output.listener_rule_table["320"] == "host=files.gkoi.com source=44.200.0.60/32 => forward:fm-api"
    )
    error_message = "rule 320 differs in the NAT address only"
  }
  assert {
    condition = (
      { for k, t in output.target_groups : k => [t.port, t.hosts, t.min_capacity, t.max_capacity] } ==
      { for k, t in run.old_as_committed.target_groups : k => [t.port, t.hosts, t.min_capacity, t.max_capacity] }
    )
    error_message = "the target groups are the old stack's"
  }
  assert {
    condition     = keys(output.site_roles) == keys(run.old_as_committed.site_roles) && keys(output.site_origin_lock) == keys(run.old_as_committed.site_origin_lock)
    error_message = "site_roles and site_origin_lock keep their shape"
  }
}

# Everything on: the site-origin lock, the private door, the api paths.
run "old_all_on" {
  command = apply
  module {
    source = "../edge-alb"
  }
  variables {
    site_origin_lock     = true
    site_roles_door      = true
    site_roles_api_paths = true
  }
  override_resource {
    target = aws_acm_certificate.alb
    values = {
      arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000"
      domain_validation_options = [
        for h in ["engine.gkoi.com", "origin-www.gkoi.com", "origin-cdn.gkoi.com", "origin-labs.gkoi.com", "www.gkoi.com", "files.gkoi.com", "origin-live.gkoi.com", "gkoi.com"] :
        { domain_name = h, resource_record_name = "_x.${h}.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." }
      ]
    }
  }
  override_resource {
    target = aws_acm_certificate_validation.alb
    values = { certificate_arn = "arn:aws:acm:us-west-2:127214190346:certificate/00000000-0000-0000-0000-000000000000" }
  }
  override_data {
    target = data.terraform_remote_state.compute
    values = { outputs = {} }
  }
  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_vpc_id                 = "vpc-old"
        home_public_subnet_ids      = ["subnet-a", "subnet-b"]
        home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
        home_nat_public_ips         = ["32.189.104.202"]
        ecs_tasks_security_group_id = "sg-tasks"
        edge_cidrs                  = { euc1 = "10.20.0.0/16" }
      }
    }
  }
}

run "new_all_on" {
  command = apply
  variables {
    site_origin_lock     = true
    site_roles_door      = true
    site_roles_api_paths = true
  }
  assert {
    condition = (
      output.listener_rule_table == { for k, v in run.old_all_on.listener_rule_table : k => replace(v, "source=32.189.104.202/32", "source=44.200.0.60/32") } &&
      length(output.listener_rule_table) == 53
    )
    error_message = "lock, door and api paths on: the old stack's 53 rules, except the NAT address"
  }
}

# Nothing was dropped in the copy: the same resources and outputs, less the certificate, its DNS records and the secrets.
run "the_same_resources_and_outputs" {
  command = plan
  assert {
    condition = (
      toset([for r in regexall("(?m)^resource \"([a-z0-9_]+)\" \"([a-z0-9_]+)\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")])) : join(".", r)]) ==
      setsubtract(
        toset([for r in regexall("(?m)^resource \"([a-z0-9_]+)\" \"([a-z0-9_]+)\"", join("\n", [for f in fileset("${path.module}/../edge-alb", "*.tf") : file("${path.module}/../edge-alb/${f}")])) : join(".", r)]),
        ["aws_acm_certificate.alb", "aws_acm_certificate_validation.alb", "aws_route53_record.validation", "aws_secretsmanager_secret.site_origin", "aws_secretsmanager_secret.site_roles_door"],
      )
    )
    error_message = "the resources are edge-alb's, less its certificate, DNS records and secrets"
  }
  assert {
    condition = (
      toset(flatten(regexall("(?m)^output \"([a-z0-9_]+)\"", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")])))) ==
      toset(flatten(regexall("(?m)^output \"([a-z0-9_]+)\"", join("\n", [for f in fileset("${path.module}/../edge-alb", "*.tf") : file("${path.module}/../edge-alb/${f}")]))))
    )
    error_message = "the outputs have edge-alb's names (va-compute, media, va-stats and va-observability read them)"
  }
  assert {
    condition = alltrue([
      for f in ["service-paths.json", "source.json"] : filesha256("${path.module}/site-roles/${f}") == filesha256("${path.module}/../edge-alb/site-roles/${f}")
    ])
    error_message = "the site's vendored api path list differs from edge-alb's: re-vendor BOTH (tools/site-roles-paths-check updates edge-alb's copy only)"
  }
}
