# Offline checks of SPEC-PROD-MOVE-TO-VIRGINIA-V3 B2 (mock providers: no AWS call, no state). Every run pins
# control_home except committed_switch, which follows the committed file whatever it says. tf-run.sh runs these before
# each plan, so they must pass on both sides of the switch.

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1c", "us-east-1a", "us-east-1b"] }
  }
  mock_data "aws_region" {
    defaults = { name = "us-east-1" }
  }
  mock_data "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-vpc-flow-logs" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-s3use1" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:127214190346:log-group:flow" }
  }
}
mock_provider "aws" { alias = "usw2" }
mock_provider "aws" { alias = "euc1" }
mock_provider "aws" { alias = "apne1" }
mock_provider "aws" { alias = "apse1" }

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      regions = {
        usw2  = { region = "us-west-2", vpc_id = "vpc-usw2", cidr = "10.10.0.0/16", public_route_table_id = "rtb-usw2-pub", private_route_table_ids = ["rtb-usw2-a", "rtb-usw2-b"] }
        euc1  = { region = "eu-central-1", vpc_id = "vpc-euc1", cidr = "10.20.0.0/16", public_route_table_id = "rtb-euc1-pub", private_route_table_ids = ["rtb-euc1-a", "rtb-euc1-b"] }
        use1  = { region = "us-east-1", vpc_id = "vpc-use1", cidr = "10.30.0.0/16", public_route_table_id = "rtb-use1-pub", private_route_table_ids = ["rtb-use1-a", "rtb-use1-b"] }
        apne1 = { region = "ap-northeast-1", vpc_id = "vpc-apne1", cidr = "10.40.0.0/16", public_route_table_id = "rtb-apne1-pub", private_route_table_ids = ["rtb-apne1-a", "rtb-apne1-b"] }
        apse1 = { region = "ap-southeast-1", vpc_id = "vpc-apse1", cidr = "10.50.0.0/16", public_route_table_id = "rtb-apse1-pub", private_route_table_ids = ["rtb-apse1-a", "rtb-apse1-b"] }
      }
    }
  }
}

run "egress_closed_while_home_is_usw2" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.ecs_tasks_all) == 0 && length(aws_vpc_security_group_egress_rule.product_tasks_all) == 0
    error_message = "no task SG may have an all-egress rule before the switch"
  }
  assert {
    condition = alltrue([
      for rules in [aws_vpc_security_group_egress_rule.tasks_vpc, aws_vpc_security_group_egress_rule.tasks_s3] :
      { for k, r in rules : k => r.security_group_id } == merge({ ecs_tasks = output.ecs_tasks_security_group_id }, output.product_task_security_group_ids)
    ])
    error_message = "all four task SGs (ecs_tasks, cms, engine, fm) get both closed rules, each on its own SG"
  }
  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_egress_rule.tasks_vpc : r.cidr_ipv4 == "10.60.0.0/16" && r.prefix_list_id == null
    ])
    error_message = "the first closed rule reaches 10.60.0.0/16 only"
  }
  assert {
    condition = alltrue([
      for r in aws_vpc_security_group_egress_rule.tasks_s3 : r.prefix_list_id == "pl-s3use1" && r.cidr_ipv4 == null && r.from_port == 443 && r.to_port == 443
    ])
    error_message = "the second closed rule reaches the S3 prefix list on 443 only"
  }
  assert {
    condition     = data.aws_ec2_managed_prefix_list.s3.name == "com.amazonaws.us-east-1.s3"
    error_message = "the prefix list is S3 in us-east-1 (the live buckets are in us-west-2)"
  }
}

run "egress_open_when_home_is_use1" {
  command = apply
  variables { control_home = "use1" }

  assert {
    condition = (
      length(aws_vpc_security_group_egress_rule.ecs_tasks_all) == 1 &&
      aws_vpc_security_group_egress_rule.ecs_tasks_all[0].cidr_ipv4 == "0.0.0.0/0" &&
      aws_vpc_security_group_egress_rule.ecs_tasks_all[0].ip_protocol == "-1" &&
      aws_vpc_security_group_egress_rule.ecs_tasks_all[0].security_group_id == output.ecs_tasks_security_group_id
    )
    error_message = "ecs_tasks has open egress at use1"
  }
  assert {
    condition = (
      { for k, r in aws_vpc_security_group_egress_rule.product_tasks_all : k => r.security_group_id } == output.product_task_security_group_ids &&
      alltrue([for r in aws_vpc_security_group_egress_rule.product_tasks_all : r.cidr_ipv4 == "0.0.0.0/0" && r.ip_protocol == "-1"])
    )
    error_message = "each product SG has open egress at use1"
  }
  # The flip removes nothing: this run applies on top of the usw2 run's state, and every closed rule is still there.
  assert {
    condition = alltrue([
      for rules in [aws_vpc_security_group_egress_rule.tasks_vpc, aws_vpc_security_group_egress_rule.tasks_s3] :
      { for k, r in rules : k => r.security_group_id } == merge({ ecs_tasks = output.ecs_tasks_security_group_id }, output.product_task_security_group_ids)
    ])
    error_message = "all four task SGs keep both closed rules at use1"
  }
  assert {
    condition = (
      alltrue([for r in aws_vpc_security_group_egress_rule.tasks_vpc : r.cidr_ipv4 == "10.60.0.0/16"]) &&
      alltrue([for r in aws_vpc_security_group_egress_rule.tasks_s3 : r.prefix_list_id == "pl-s3use1" && r.from_port == 443 && r.to_port == 443])
    )
    error_message = "the closed rules are unchanged at use1"
  }
}

run "committed_switch" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_egress_rule.ecs_tasks_all) == (jsondecode(file("${path.module}/../control-home.json")).home == "use1" ? 1 : 0)
    error_message = "without the variable, egress follows envs/prod2/control-home.json"
  }
}

run "unknown_home_refused" {
  command = plan
  variables { control_home = "virginia" }
  expect_failures = [aws_security_group.ecs_tasks]
}

run "network_and_cluster" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = output.home_cidr == "10.60.0.0/16" && output.home_private_cidrs == ["10.60.128.0/20", "10.60.144.0/20"]
    error_message = "the home VPC is 10.60.0.0/16 with two private /20s"
  }
  assert {
    condition     = length(output.home_public_subnet_ids) == 2 && length(output.home_private_subnet_ids) == 2 && length(output.home_nat_public_ips) == 1
    error_message = "two AZs, a public and a private subnet in each, one NAT address"
  }
  assert {
    condition = toset(var.home_interface_endpoints) == toset([
      "ecr.api", "ecr.dkr", "secretsmanager", "logs", "ssm", "ssmmessages", "ec2messages", "kms", "sts",
    ])
    error_message = "the nine interface endpoints of the us-west-2 home"
  }
  assert {
    condition     = output.home_endpoints_security_group_id != null && module.vpc_home.s3_endpoint_id != null
    error_message = "the stack's VPC has interface endpoints and the S3 gateway endpoint"
  }
  assert {
    condition = alltrue([
      for sg in concat([aws_security_group.ecs_tasks], values(aws_security_group.product_tasks)) : sg.vpc_id == output.home_vpc_id && length(sg.ingress) == 0
    ])
    error_message = "every task SG is in the new VPC and has no ingress here"
  }
  assert {
    condition = (
      aws_security_group.ecs_tasks.name == "gkoi-prod2-ecs-tasks" &&
      { for k, sg in aws_security_group.product_tasks : k => sg.name } == { cms = "gkoi-prod2-tasks-cms", engine = "gkoi-prod2-tasks-engine", fm = "gkoi-prod2-tasks-fm" }
    )
    error_message = "the task SG names are the ones in us-west-2"
  }

  assert {
    condition     = output.cluster_name == "gkoi-prod2" && output.cluster_arn == aws_ecs_cluster.this.arn
    error_message = "one cluster, named gkoi-prod2"
  }
  assert {
    condition     = one([for s in aws_ecs_cluster.this.setting : s.value if s.name == "containerInsights"]) == "enabled"
    error_message = "Container Insights is on"
  }
  assert {
    condition     = aws_ecs_cluster_capacity_providers.this.cluster_name == "gkoi-prod2" && aws_ecs_cluster_capacity_providers.this.capacity_providers == toset(["FARGATE"])
    error_message = "the cluster runs FARGATE only"
  }
}

run "five_peerings" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition     = keys(output.peering_ids) == ["apne1", "apse1", "euc1", "use1", "usw2"] && length(distinct(values(output.peering_ids))) == 5
    error_message = "five different peerings, one per media region"
  }
  assert {
    condition = output.edge_cidrs == {
      usw2 = "10.10.0.0/16", euc1 = "10.20.0.0/16", use1 = "10.30.0.0/16", apne1 = "10.40.0.0/16", apse1 = "10.50.0.0/16"
    }
    error_message = "edge_cidrs lists all five media CIDRs"
  }
  assert {
    condition     = alltrue([for k, e in local.edges : e.route_table_ids == ["rtb-${k}-pub", "rtb-${k}-a", "rtb-${k}-b"]])
    error_message = "each far side gets routes in its public and both private route tables"
  }
  assert {
    condition = (
      aws_vpc_peering_connection.use1.vpc_id == output.home_vpc_id && aws_vpc_peering_connection.use1.peer_vpc_id == "vpc-use1" &&
      aws_vpc_peering_connection.use1.auto_accept
    )
    error_message = "the same-region peering joins the new home and the media VPC, and accepts itself"
  }
  assert {
    condition = (
      length(aws_route.home_to_use1) == 3 && alltrue([for r in aws_route.home_to_use1 : r.destination_cidr_block == "10.30.0.0/16"]) &&
      [for r in aws_route.use1_to_home : r.route_table_id] == ["rtb-use1-pub", "rtb-use1-a", "rtb-use1-b"] &&
      alltrue([for r in aws_route.use1_to_home : r.destination_cidr_block == "10.60.0.0/16"])
    )
    error_message = "the same-region peering has routes both ways, in every route table"
  }
}

# A test cannot see inside a child module, so this runs the VPC module itself with this stack's values. (The peering
# module cannot be run alone: terraform test refuses a module that takes its providers as aliases.)
run "vpc_module_makes_nine_endpoints_and_the_gateway" {
  command = apply
  module { source = "../../../modules/vpc" }
  variables {
    name                = "gkoi-prod2-home-use1"
    cidr                = "10.60.0.0/16"
    nat_mode            = "single"
    interface_endpoints = ["ecr.api", "ecr.dkr", "secretsmanager", "logs", "ssm", "ssmmessages", "ec2messages", "kms", "sts"]
    flow_log_group_name = "/gkoi/prod2/vpc-flow/home-use1"
    flow_log_role_arn   = "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-vpc-flow-logs"
  }

  assert {
    condition     = length(aws_vpc_endpoint.interface) == 9 && alltrue([for k, e in aws_vpc_endpoint.interface : e.service_name == "com.amazonaws.us-east-1.${k}" && e.private_dns_enabled])
    error_message = "nine interface endpoints in us-east-1, with private DNS"
  }
  assert {
    condition     = aws_vpc_endpoint.s3.vpc_endpoint_type == "Gateway" && aws_vpc_endpoint.s3.service_name == "com.amazonaws.us-east-1.s3" && length(aws_vpc_endpoint.s3.route_table_ids) == 3
    error_message = "the S3 gateway endpoint is on all three route tables"
  }
  assert {
    condition     = length(aws_nat_gateway.this) == 1 && length(aws_route.private_nat) == 2
    error_message = "one NAT, used by both private subnets"
  }
}

# us-west-2 holds the live home: this stack may put only the far end of a peering and its routes there. The test
# language does not tell which provider a resource uses, so this reads the source.
run "nothing_else_in_us_west_2" {
  command = plan
  variables { control_home = "usw2" }

  assert {
    condition     = length(regexall("aws\\.usw2", join("\n", [for f in fileset(path.module, "*.tf") : file("${path.module}/${f}")]))) == 1
    error_message = "the usw2 provider is used exactly once"
  }
  assert {
    condition     = length(regexall("module \"peer_usw2\" \\{[^}]*aws\\.accepter = aws\\.usw2 \\}", file("${path.module}/main.tf"))) == 1
    error_message = "… and that is as the accepter of peer_usw2"
  }
  assert {
    condition = sort([
      for m in regexall("resource \"(\\w+)\" \"\\w+\" \\{\\s+provider\\s+= aws\\.accepter", file("${path.module}/../../../modules/vpc-peering/main.tf")) : m[0]
    ]) == tolist(["aws_route", "aws_vpc_peering_connection_accepter", "aws_vpc_peering_connection_options"])
    error_message = "the peering module's accepter side is the accepter, its DNS option and its routes"
  }
}
