# Stage 1 — network: one VPC per enabled media / game region, with its flow log. The control plane's own VPC (us-east-1,
# 10.60) and its peerings to these five are envs/prod2/va-network's, which puts its routes in the route tables made here.
# "home" below is still us-west-2, the old home: a media / game region like the others since 2026-12-23; its NAT, interface
# endpoints, peerings and task security groups were removed by SPEC-PROD-OREGON-REMOVAL-V1 B4.

module "regions" {
  source = "../../../modules/regions"
}

locals {
  r    = module.regions.all
  home = module.regions.home_key
}

# --- flow-log role (IAM is global; one role serves every region) --------------------------------------------------

data "aws_iam_policy_document" "flow_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.account_id]
    }
  }
}

resource "aws_iam_role" "flow_logs" {
  name               = "gkoi-prod2-vpc-flow-logs"
  path               = "/gkoi/"
  assume_role_policy = data.aws_iam_policy_document.flow_assume.json
}

data "aws_iam_policy_document" "flow_write" {
  statement {
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogGroups",
      "logs:DescribeLogStreams",
    ]
    resources = [
      "arn:aws:logs:*:${var.account_id}:log-group:/gkoi/prod2/vpc-flow/*",
      "arn:aws:logs:*:${var.account_id}:log-group:/gkoi/prod2/vpc-flow/*:*",
    ]
  }
}

resource "aws_iam_role_policy" "flow_logs" {
  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs.id
  policy = data.aws_iam_policy_document.flow_write.json
}

# --- VPCs ------------------------------------------------------------------------------------------------------

module "vpc_usw2" {
  source                  = "../../../modules/vpc"
  name                    = "gkoi-prod2-usw2"
  cidr                    = local.r.usw2.cidr
  azs                     = local.r.usw2.azs
  nat_mode                = var.home_nat_mode
  interface_endpoints     = var.home_interface_endpoints
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/usw2"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = aws_iam_role.flow_logs.arn
}

module "vpc_euc1" {
  source                  = "../../../modules/vpc"
  count                   = local.r.euc1.enabled ? 1 : 0
  providers               = { aws = aws.euc1 }
  name                    = "gkoi-prod2-euc1"
  cidr                    = local.r.euc1.cidr
  azs                     = local.r.euc1.azs
  nat_mode                = var.edge_nat_mode
  map_public_ip_on_launch = true
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/euc1"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = aws_iam_role.flow_logs.arn
}

module "vpc_use1" {
  source                  = "../../../modules/vpc"
  count                   = local.r.use1.enabled ? 1 : 0
  providers               = { aws = aws.use1 }
  name                    = "gkoi-prod2-use1"
  cidr                    = local.r.use1.cidr
  azs                     = local.r.use1.azs
  nat_mode                = var.edge_nat_mode
  map_public_ip_on_launch = true
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/use1"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = aws_iam_role.flow_logs.arn
}

module "vpc_apne1" {
  source                  = "../../../modules/vpc"
  count                   = local.r.apne1.enabled ? 1 : 0
  providers               = { aws = aws.apne1 }
  name                    = "gkoi-prod2-apne1"
  cidr                    = local.r.apne1.cidr
  azs                     = local.r.apne1.azs
  nat_mode                = var.edge_nat_mode
  map_public_ip_on_launch = true
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/apne1"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = aws_iam_role.flow_logs.arn
}

module "vpc_apse1" {
  source                  = "../../../modules/vpc"
  count                   = local.r.apse1.enabled ? 1 : 0
  providers               = { aws = aws.apse1 }
  name                    = "gkoi-prod2-apse1"
  cidr                    = local.r.apse1.cidr
  azs                     = local.r.apse1.azs
  nat_mode                = var.edge_nat_mode
  map_public_ip_on_launch = true
  flow_log_group_name     = "/gkoi/prod2/vpc-flow/apse1"
  flow_log_retention_days = var.flow_log_retention_days
  flow_log_traffic_type   = var.flow_log_traffic_type
  flow_log_role_arn       = aws_iam_role.flow_logs.arn
}
