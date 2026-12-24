# The Virginia home network (GKOIBuilder SPEC-PROD-MOVE-TO-VIRGINIA-V3, B2): the control plane's new VPC in us-east-1,
# its peerings to the five media VPCs, the ECS task security groups and the ECS cluster. Copied from envs/prod2/network
# (home part) and the old stack `compute` (cluster; removed, see git). The media / game VPCs, their peerings to us-west-2 and the flow-log
# role stay in envs/prod2/network; this stack only reads them and adds routes to 10.60 in their route tables.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  # THE SWITCH: envs/prod2/control-home.json (the committed step), unless the variable is set (tests).
  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home

  # Outbound is open only when Virginia is the home; any other value keeps it closed.
  egress_open = local.control_home == "use1"

  # The five VPCs the home reaches (us-west-2 holds the fifth media box), as `network` made them.
  edges = {
    for k in ["usw2", "euc1", "use1", "apne1", "apse1"] : k => {
      region          = data.terraform_remote_state.network.outputs.regions[k].region
      vpc_id          = data.terraform_remote_state.network.outputs.regions[k].vpc_id
      cidr            = data.terraform_remote_state.network.outputs.regions[k].cidr
      route_table_ids = concat([data.terraform_remote_state.network.outputs.regions[k].public_route_table_id], data.terraform_remote_state.network.outputs.regions[k].private_route_table_ids)
    }
  }
}

# --- VPC -------------------------------------------------------------------------------------------------------

# IAM is global: `network` owns the one flow-log role, and its policy covers /gkoi/prod2/vpc-flow/* in every region.
data "aws_iam_role" "flow_logs" {
  name = "gkoi-prod2-vpc-flow-logs"
}

module "vpc_home" {
  source                  = "../../../modules/vpc"
  name                    = "gkoi-prod2-home-use1" # gkoi-prod2-use1 is the media / game VPC
  cidr                    = var.home_cidr
  nat_mode                = var.home_nat_mode
  interface_endpoints     = var.home_interface_endpoints
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/home-use1"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = data.aws_iam_role.flow_logs.arn
}

# --- peering: the new home ↔ each media VPC --------------------------------------------------------------------

module "peer_usw2" {
  source                    = "../../../modules/vpc-peering"
  providers                 = { aws.requester = aws, aws.accepter = aws.usw2 }
  name                      = "gkoi-prod2-home-use1-usw2"
  requester_vpc_id          = module.vpc_home.vpc_id
  requester_cidr            = module.vpc_home.cidr
  requester_route_table_ids = module.vpc_home.all_route_table_ids
  accepter_vpc_id           = local.edges.usw2.vpc_id
  accepter_region           = local.edges.usw2.region
  accepter_cidr             = local.edges.usw2.cidr
  accepter_route_table_ids  = local.edges.usw2.route_table_ids
}

module "peer_euc1" {
  source                    = "../../../modules/vpc-peering"
  providers                 = { aws.requester = aws, aws.accepter = aws.euc1 }
  name                      = "gkoi-prod2-home-use1-euc1"
  requester_vpc_id          = module.vpc_home.vpc_id
  requester_cidr            = module.vpc_home.cidr
  requester_route_table_ids = module.vpc_home.all_route_table_ids
  accepter_vpc_id           = local.edges.euc1.vpc_id
  accepter_region           = local.edges.euc1.region
  accepter_cidr             = local.edges.euc1.cidr
  accepter_route_table_ids  = local.edges.euc1.route_table_ids
}

module "peer_apne1" {
  source                    = "../../../modules/vpc-peering"
  providers                 = { aws.requester = aws, aws.accepter = aws.apne1 }
  name                      = "gkoi-prod2-home-use1-apne1"
  requester_vpc_id          = module.vpc_home.vpc_id
  requester_cidr            = module.vpc_home.cidr
  requester_route_table_ids = module.vpc_home.all_route_table_ids
  accepter_vpc_id           = local.edges.apne1.vpc_id
  accepter_region           = local.edges.apne1.region
  accepter_cidr             = local.edges.apne1.cidr
  accepter_route_table_ids  = local.edges.apne1.route_table_ids
}

module "peer_apse1" {
  source                    = "../../../modules/vpc-peering"
  providers                 = { aws.requester = aws, aws.accepter = aws.apse1 }
  name                      = "gkoi-prod2-home-use1-apse1"
  requester_vpc_id          = module.vpc_home.vpc_id
  requester_cidr            = module.vpc_home.cidr
  requester_route_table_ids = module.vpc_home.all_route_table_ids
  accepter_vpc_id           = local.edges.apse1.vpc_id
  accepter_region           = local.edges.apse1.region
  accepter_cidr             = local.edges.apse1.cidr
  accepter_route_table_ids  = local.edges.apse1.route_table_ids
}

# The fifth is inside us-east-1, so modules/vpc-peering does not fit: it tags the two ends side=requester and
# side=accepter, but within one region and account both ends are ONE object with one set of tags, so every plan would
# show an update for ever. Same result here with one resource that accepts itself.
resource "aws_vpc_peering_connection" "use1" {
  vpc_id      = module.vpc_home.vpc_id
  peer_vpc_id = local.edges.use1.vpc_id
  auto_accept = true
  tags        = { Name = "gkoi-prod2-home-use1-use1" }

  requester {
    allow_remote_vpc_dns_resolution = true
  }
  accepter {
    allow_remote_vpc_dns_resolution = true
  }
}

resource "aws_route" "home_to_use1" {
  count                     = length(module.vpc_home.all_route_table_ids)
  route_table_id            = module.vpc_home.all_route_table_ids[count.index]
  destination_cidr_block    = local.edges.use1.cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.use1.id
}

resource "aws_route" "use1_to_home" {
  count                     = length(local.edges.use1.route_table_ids)
  route_table_id            = local.edges.use1.route_table_ids[count.index]
  destination_cidr_block    = module.vpc_home.cidr
  vpc_peering_connection_id = aws_vpc_peering_connection.use1.id
}

# --- the ECS task SGs (ingress rules added by va-edge-alb / va-data) -------------------------------------------

resource "aws_security_group" "ecs_tasks" {
  name        = "gkoi-prod2-ecs-tasks"
  description = "The control-plane ECS tasks. Ingress rules are owned by va-edge-alb; data stores allow this SG."
  vpc_id      = module.vpc_home.vpc_id
  tags        = { Name = "gkoi-prod2-ecs-tasks" }

  lifecycle {
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "control-home.json: home must be usw2 or use1 (got \"${local.control_home}\")."
    }
  }
}

# One task SG per product (SPEC-PROD-NO-CROSSOVER-V1 B1): each app service carries [ecs_tasks, its product SG]; a
# product's own stores admit ONLY its product SG.
resource "aws_security_group" "product_tasks" {
  for_each    = toset(["cms", "engine", "fm"])
  name        = "gkoi-prod2-tasks-${each.key}"
  description = "The ${each.key} ECS tasks own SG: only the ${each.key} data stores admit it. No ingress (ALB rules stay on gkoi-prod2-ecs-tasks)."
  vpc_id      = module.vpc_home.vpc_id
  tags        = { Name = "gkoi-prod2-tasks-${each.key}" }
}

# --- egress: ALWAYS, on both sides of the switch ---
# This VPC (stores, endpoints, load balancers) and S3 in us-east-1 (ECR image layers). While home = usw2 that is ALL a
# task reaches: not the live services, not the live buckets (us-west-2), not the media boxes, not the internet, so a
# parked or idle Virginia task cannot act on PROD. A task carries several of these groups and their rules ADD UP, so
# all four have the same rules. They stay after the switch: the flip then only creates rules, never deletes one.

data "aws_ec2_managed_prefix_list" "s3" {
  name = "com.amazonaws.us-east-1.s3"
}

locals {
  task_sg_ids = merge(
    { ecs_tasks = aws_security_group.ecs_tasks.id },
    { for k, sg in aws_security_group.product_tasks : k => sg.id },
  )
}

resource "aws_vpc_security_group_egress_rule" "tasks_vpc" {
  for_each          = local.task_sg_ids
  security_group_id = each.value
  description       = "The home VPC (stores, endpoints, load balancers)"
  ip_protocol       = "-1"
  cidr_ipv4         = var.home_cidr
}

resource "aws_vpc_security_group_egress_rule" "tasks_s3" {
  for_each          = local.task_sg_ids
  security_group_id = each.value
  description       = "S3 in us-east-1 (ECR image layers, through the gateway endpoint)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.s3.id
}

# --- egress: OPEN, added when home = use1 (the same rules as `network`) ---

resource "aws_vpc_security_group_egress_rule" "ecs_tasks_all" {
  count             = local.egress_open ? 1 : 0
  security_group_id = aws_security_group.ecs_tasks.id
  description       = "All egress (NAT, endpoints, data stores, peered regions)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "product_tasks_all" {
  for_each          = { for k, sg in aws_security_group.product_tasks : k => sg.id if local.egress_open }
  security_group_id = each.value
  description       = "All egress (NAT, endpoints, own data stores, peered regions)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# --- the ECS cluster (here, not in va-compute: the move's copy tasks needed it first) ----------------

resource "aws_ecs_cluster" "this" {
  name = "gkoi-prod2"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  configuration {
    execute_command_configuration {
      logging = "DEFAULT" # ECS Exec sessions: the session is logged through the task's awslogs config
    }
  }

  tags = { Name = "gkoi-prod2" }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
    base              = 0
  }
}
