# Offline checks of envs/loadtest (mock provider: no AWS call, no state). Run from envs/loadtest:
#   docker run --rm --entrypoint sh -v "$PWD/../..":/w -w /w/envs/loadtest hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_ec2_instance_type_offerings" {
    defaults = { locations = ["us-west-2b", "us-west-2a"] }
  }
  mock_data "aws_ami" {
    defaults = { id = "ami-0123456789abcdef0" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/loadtest/gkoi-loadtest-media" }
  }
}

variables {
  operator_cidrs = ["203.0.113.7/32"]
  ssh_public_key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGtestkeyonlyfortheplantest gkoi-loadtest"
}

# The refusals first: they plan against an EMPTY state (the "defaults" run below applies into the test's state).
run "open_to_the_world_refused" {
  command = plan
  variables { operator_cidrs = ["0.0.0.0/0"] }
  expect_failures = [var.operator_cidrs]
}

run "wide_cidr_refused" {
  command = plan
  variables { operator_cidrs = ["203.0.113.0/24"] }
  expect_failures = [var.operator_cidrs]
}

run "defaults" {
  command = apply

  assert {
    condition     = aws_instance.media.instance_type == "m7i.xlarge" && aws_instance.load.instance_type == "c7i.2xlarge"
    error_message = "the box under test must be prod's size (m7i.xlarge), the generator c7i.2xlarge"
  }
  assert {
    condition     = local.mtx_digest == "sha256:696fe5c93b62b6e37bcaf9d17bf7e02b19d0e3a1ff7a0997a942e091e38ca1b1" && endswith(output.run.mediamtx_image, "/gkoi/mediamtx@${local.mtx_digest}")
    error_message = "the image must be prod's gkoi/mediamtx by the digest releases/mikaido.json pins (update this test with a new release pin)"
  }
  assert {
    condition     = local.tags.purpose == "loadtest" && local.tags.env == "loadtest"
    error_message = "every resource carries purpose=loadtest (default_tags)"
  }
  assert {
    condition     = local.az == "us-west-2a"
    error_message = "one AZ: the first that offers both instance types"
  }
  assert {
    condition     = alltrue([for r in values(aws_vpc_security_group_ingress_rule.media_ssh) : r.cidr_ipv4 == "203.0.113.7/32" && r.from_port == 22 && r.to_port == 22]) && alltrue([for r in values(aws_vpc_security_group_ingress_rule.load_ssh) : r.cidr_ipv4 == "203.0.113.7/32" && r.from_port == 22])
    error_message = "the only ingress from outside the VPC is ssh from operator_cidrs"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.media_from_load) == 8 && alltrue([for r in values(aws_vpc_security_group_ingress_rule.media_from_load) : r.cidr_ipv4 == null && r.referenced_security_group_id == aws_security_group.load.id])
    error_message = "the pool ports (4 per pool, 2 pools) are open to the load box's SG only"
  }
  assert {
    condition     = toset([for r in values(aws_vpc_security_group_ingress_rule.media_from_load) : "${r.ip_protocol}/${r.from_port}"]) == toset(["tcp/11935", "tcp/11936", "tcp/18888", "udp/18890", "tcp/21935", "tcp/21936", "tcp/28888", "udp/28890"])
    error_message = "prod's per-pool port numbering"
  }
  assert {
    condition     = alltrue([for r in values(aws_vpc_security_group_egress_rule.media_world) : contains([80, 443], r.from_port) && r.from_port == r.to_port])
    error_message = "the media box's egress to the world is http/https only"
  }
  assert {
    condition     = aws_instance.media.instance_initiated_shutdown_behavior == "terminate" && aws_instance.load.instance_initiated_shutdown_behavior == "terminate"
    error_message = "the lifetime cap's shutdown must terminate"
  }
  assert {
    condition     = aws_instance.media.metadata_options[0].http_tokens == "required" && aws_instance.load.metadata_options[0].http_tokens == "required"
    error_message = "IMDSv2 only"
  }
  assert {
    condition     = strcontains(aws_iam_role_policy.media_ecr.policy, "repository/gkoi/mediamtx") && !strcontains(aws_iam_role_policy.media_ecr.policy, "s3:") && !strcontains(aws_iam_role_policy.media_ecr.policy, "ssm:")
    error_message = "the media role pulls gkoi/mediamtx and nothing else (no S3, no SSM)"
  }
}

run "more_pools" {
  command = plan
  variables { pool_count = 3 }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.media_from_load) == 12 && length(aws_vpc_security_group_egress_rule.load_to_media) == 12
    error_message = "4 ports per pool, both directions"
  }
}
