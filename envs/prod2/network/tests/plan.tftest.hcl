# Offline checks of the network stack (mock providers: no AWS call, no state): the five media / game VPCs and the outputs
# va-network, media and game read; and none of the old control plane's pieces (NAT, interface endpoints, peerings, task SGs).
# From envs/prod2/network:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/network hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

# The stack's own code needs a few fixed mock values to apply: the vpc module slices two AZ names out of
# aws_availability_zones, the flow-log role needs a JSON policy, and aws_flow_log validates its log-group and role
# ARNs. Everything else is the mock's own.
mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-west-2a", "us-west-2b", "us-west-2c"] }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-flow-logs" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-west-2:127214190346:log-group:flow" }
  }
}
mock_provider "aws" {
  alias = "euc1"
  mock_data "aws_availability_zones" {
    defaults = { names = ["eu-central-1a", "eu-central-1b", "eu-central-1c"] }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-central-1:127214190346:log-group:flow" }
  }
}
mock_provider "aws" {
  alias = "use1"
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b", "us-east-1c"] }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:127214190346:log-group:flow" }
  }
}
mock_provider "aws" {
  alias = "apne1"
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-northeast-1a", "ap-northeast-1c", "ap-northeast-1d"] }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-northeast-1:127214190346:log-group:flow" }
  }
}
mock_provider "aws" {
  alias = "apse1"
  mock_data "aws_availability_zones" {
    defaults = { names = ["ap-southeast-1a", "ap-southeast-1b", "ap-southeast-1c"] }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:ap-southeast-1:127214190346:log-group:flow" }
  }
}

run "five_vpcs_and_nothing_of_the_old_home" {
  command = apply

  # --- what stays ----------------------------------------------------------------------------------------------------
  assert {
    condition = jsonencode({ for k, r in output.regions : k => "${r.region} ${r.cidr}" }) == jsonencode({
      apne1 = "ap-northeast-1 10.40.0.0/16"
      apse1 = "ap-southeast-1 10.50.0.0/16"
      euc1  = "eu-central-1 10.20.0.0/16"
      use1  = "us-east-1 10.30.0.0/16"
      usw2  = "us-west-2 10.10.0.0/16"
    })
    error_message = "the five VPCs: ${jsonencode({ for k, r in output.regions : k => "${r.region} ${r.cidr}" })}"
  }
  # va-network routes 10.60 through every one of these tables; the boxes sit in the public subnets.
  assert {
    condition = alltrue([
      for r in values(output.regions) : length(r.public_subnet_ids) == 2 && length(r.private_subnet_ids) == 2 && r.public_route_table_id != "" && length(r.private_route_table_ids) == 2 && r.vpc_id != ""
    ])
    error_message = "every VPC: two public + two private subnets, one public + two private route tables"
  }
  assert {
    condition     = alltrue([for r in values(output.regions) : try(length(r.s3_endpoint_id) > 0, false)])
    error_message = "every VPC keeps its S3 gateway endpoint"
  }
  assert {
    condition     = output.home_cidr == "10.10.0.0/16" && output.home_vpc_id == output.regions.usw2.vpc_id
    error_message = "home_* are the us-west-2 VPC's"
  }
  assert {
    condition     = aws_iam_role.flow_logs.name == "gkoi-prod2-vpc-flow-logs"
    error_message = "the flow-log role va-network looks up by name"
  }

  # --- what is gone ----------------------------------------------------------------------------------------------------
  assert {
    condition     = alltrue([for r in values(output.regions) : length(r.nat_public_ips) == 0]) && length(output.home_nat_public_ips) == 0
    error_message = "no NAT gateway in any region"
  }
  assert {
    condition     = length(var.home_interface_endpoints) == 0 && output.home_endpoints_security_group_id == null
    error_message = "no interface endpoint, and no security group for them"
  }
  assert {
    condition = jsonencode(sort(flatten([
      for f in fileset(path.module, "*.tf") : [for m in regexall("(?m)^(resource|module) \"([a-z0-9_]+)\"", file("${path.module}/${f}")) : join(".", m)]
      ]))) == jsonencode(sort([
      "module.regions", "module.vpc_usw2", "module.vpc_euc1", "module.vpc_use1", "module.vpc_apne1", "module.vpc_apse1",
      "resource.aws_iam_role", "resource.aws_iam_role_policy",
    ]))
    error_message = "only the VPCs and the flow-log role: no peering (va-network's) and no security group here"
  }
}
