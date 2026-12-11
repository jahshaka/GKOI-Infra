# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B1: one task SG per product (mock providers: no AWS call, no state).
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

run "product_task_sgs" {
  command = apply

  assert {
    condition     = length(aws_security_group.product_tasks) == 3
    error_message = "exactly 3 product task SGs"
  }
  assert {
    condition = alltrue([
      for p in ["cms", "engine", "fm"] : aws_security_group.product_tasks[p].name == "gkoi-prod2-tasks-${p}"
    ])
    error_message = "the product SGs are named gkoi-prod2-tasks-{cms,engine,fm}"
  }
  assert {
    condition = alltrue([
      for sg in aws_security_group.product_tasks : sg.vpc_id == module.vpc_usw2.vpc_id
    ])
    error_message = "every product SG lives in the home VPC"
  }
  assert {
    condition = alltrue([
      for sg in aws_security_group.product_tasks : length(sg.ingress) == 0
    ])
    error_message = "a product SG has no inline ingress rule"
  }
  assert {
    condition     = length(aws_vpc_security_group_egress_rule.product_tasks_all) == 3
    error_message = "exactly one egress rule per product SG"
  }
  assert {
    condition = alltrue([
      for p in ["cms", "engine", "fm"] : (
        aws_vpc_security_group_egress_rule.product_tasks_all[p].security_group_id == aws_security_group.product_tasks[p].id &&
        aws_vpc_security_group_egress_rule.product_tasks_all[p].ip_protocol == "-1" &&
        aws_vpc_security_group_egress_rule.product_tasks_all[p].cidr_ipv4 == "0.0.0.0/0"
      )
    ])
    error_message = "each product SG's one egress rule is open egress on its own SG (as ecs_tasks_all)"
  }
  assert {
    condition     = sort(keys(output.product_task_security_group_ids)) == tolist(["cms", "engine", "fm"])
    error_message = "the output's keys are exactly cms, engine, fm"
  }
  assert {
    condition = alltrue([
      for p in ["cms", "engine", "fm"] : output.product_task_security_group_ids[p] == aws_security_group.product_tasks[p].id
    ])
    error_message = "the output maps each product to its own SG id"
  }
  assert {
    condition     = length(distinct(values(output.product_task_security_group_ids))) == 3
    error_message = "the three products get three different SGs"
  }
  assert {
    condition     = !contains(values(output.product_task_security_group_ids), output.ecs_tasks_security_group_id)
    error_message = "no product SG is the shared ecs_tasks SG"
  }
  assert {
    condition     = aws_security_group.ecs_tasks.name == "gkoi-prod2-ecs-tasks" && output.ecs_tasks_security_group_id == aws_security_group.ecs_tasks.id
    error_message = "the shared ecs_tasks SG and its output are unchanged"
  }
}
