# Offline checks of who reaches the pools' private ports (mock provider, no AWS call): the first home (its CIDR, or on the
# usw2 box the ECS tasks SG) and extra_home_cidrs beside it. The runs share one state, and a rule carries the
# name of the run that created it, so a replaced rule shows: adding or removing a second home must leave the first home's
# rules alone (these boxes carry live streams).
# Run from modules/media-box: see slots.tftest.hcl.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-cloudfront" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
}

variables {
  key                         = "euc1"
  region                      = "eu-central-1"
  account_id                  = "127214190346"
  is_home                     = false
  vpc_id                      = "vpc-euc1"
  public_subnet_ids           = ["subnet-c", "subnet-d"]
  home_cidr                   = "10.10.0.0/16"
  instance_type               = "m6in.xlarge"
  root_volume_gib             = 100
  ami_ssm_parameter           = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
  min_size                    = 1
  max_size                    = 1
  desired_capacity            = 1
  pool_count                  = 2
  origin_ingress_cidrs        = []
  origin_open_to_world        = false
  rehearsal_records           = []
  zone_id                     = "Z07245612XI342WI698UZ"
  acme_names                  = ["stream-euc1.gkoi.com"]
  secret_arns                 = ["arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf"]
  recordings_buckets          = ["gkoi-beta-vods"]
  bundle_object_arns          = ["arn:aws:s3:::gkoi-build-sources-127214190346/gkoi-infra/media-box/*"]
  ecr_repositories            = ["gkoi/media-agent"]
  lifecycle_heartbeat_seconds = 900
  config                      = { v = 1, key = "euc1" }
  user_data                   = "#!/bin/bash\n"
}

run "one_home" {
  command = apply
  override_resource {
    target = aws_vpc_security_group_ingress_rule.engine_cidr
    values = { security_group_rule_id = "made-in-run-1" }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.engine_cidr) == 6 && length(aws_vpc_security_group_ingress_rule.engine_extra_cidr) == 0
    error_message = "no extra home: today's six rules only"
  }
}

run "second_home_added" {
  command = apply
  override_resource {
    target = aws_vpc_security_group_ingress_rule.engine_cidr
    values = { security_group_rule_id = "made-in-run-2" }
  }
  variables {
    extra_home_cidrs = ["10.60.0.0/16"]
  }
  assert {
    condition     = toset([for r in aws_vpc_security_group_ingress_rule.engine_extra_cidr : "${r.ip_protocol} ${r.from_port}-${r.to_port} ${r.cidr_ipv4}"]) == toset([for p in [18888, 18889, 19997, 28888, 28889, 29997] : "tcp ${p}-${p} 10.60.0.0/16"])
    error_message = "the second home: HLS, signalling and control API of both pools, nothing else"
  }
  assert {
    condition     = alltrue([for r in aws_vpc_security_group_ingress_rule.engine_extra_cidr : r.security_group_id == aws_security_group.box.id])
    error_message = "on the box's group, not the origin's"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.engine_cidr) == 6 && alltrue([for r in aws_vpc_security_group_ingress_rule.engine_cidr : r.security_group_rule_id == "made-in-run-1"])
    error_message = "the first home's rules were replaced"
  }
}

run "second_home_removed" {
  command = apply
  override_resource {
    target = aws_vpc_security_group_ingress_rule.engine_cidr
    values = { security_group_rule_id = "made-in-run-3" }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.engine_extra_cidr) == 0 && length(aws_vpc_security_group_ingress_rule.engine_cidr) == 6 && alltrue([for r in aws_vpc_security_group_ingress_rule.engine_cidr : r.security_group_rule_id == "made-in-run-1"])
    error_message = "taking the second home away touches only its own rules"
  }
}

# The box inside the old home VPC keeps its rule by security group and gets the second home by CIDR.
run "usw2_box" {
  command = plan
  variables {
    key                         = "usw2"
    region                      = "us-west-2"
    is_home                     = true
    ecs_tasks_security_group_id = "sg-tasks"
    extra_home_cidrs            = ["10.60.0.0/16"]
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.engine_sg) == 6 && alltrue([for r in aws_vpc_security_group_ingress_rule.engine_sg : r.referenced_security_group_id == "sg-tasks"])
    error_message = "the ECS tasks' rules stay"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.engine_cidr) == 0 && length(aws_vpc_security_group_ingress_rule.engine_extra_cidr) == 6
    error_message = "the second home by CIDR"
  }
}
