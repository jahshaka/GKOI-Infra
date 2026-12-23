# Security groups. The stats tasks get their OWN groups (not the shared gkoi-prod2-ecs-tasks, which reaches the media
# boxes and the other products). The groups other stacks own — the public ALB's, the internal ALB's, the stats
# database's, the buffer disk's — gain only SEPARATE rule resources, so this stack never rewrites a rule it does not own.

locals {
  alb_sg      = local.edge.alb_security_group_id
  internal_sg = one(data.aws_lb.internal.security_groups)
  efs_sg      = local.data.stats_efs_security_group_id
  vpc_id      = local.net.home_vpc_id
}

resource "aws_security_group" "statd" {
  name        = "gkoi-prod2-statd"
  description = "statd tasks: 8997/8998 from the public ALB; out to the app (internal ALB), its EFS, HTTPS"
  vpc_id      = local.vpc_id
  tags        = { Name = "gkoi-prod2-statd" }
}

resource "aws_security_group" "app" {
  name        = "gkoi-prod2-stats-app"
  description = "stats-app tasks: 8860 from the public ALB (admin) and the internal ALB (statd); out to RDS, HTTPS"
  vpc_id      = local.vpc_id
  tags        = { Name = "gkoi-prod2-stats-app" }
}

# --- HTTPS out, ALWAYS, on both sides of the switch: this VPC (the ECR / logs / Secrets Manager endpoints) and S3 in
# us-east-1 (image layers). With the rules to named groups below, that is ALL a task reaches while home = usw2 (the
# outbound block of proof P7). They stay after the switch: the flip then only creates rules, never deletes one.

data "aws_ec2_managed_prefix_list" "s3" {
  name = "com.amazonaws.us-east-1.s3"
}

locals {
  task_sg_ids = { statd = aws_security_group.statd.id, app = aws_security_group.app.id }
}

resource "aws_vpc_security_group_egress_rule" "https_vpc" {
  for_each          = local.task_sg_ids
  security_group_id = each.value
  description       = "HTTPS inside the home VPC: ECR / logs / Secrets Manager (endpoints)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = local.net.home_cidr
}

resource "aws_vpc_security_group_egress_rule" "https_s3" {
  for_each          = local.task_sg_ids
  security_group_id = each.value
  description       = "S3 in us-east-1 (ECR image layers, through the gateway endpoint)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.s3.id
}

# OPEN, added when home = use1 (the same rule as envs/prod2/stats).
resource "aws_vpc_security_group_egress_rule" "https" {
  for_each          = { for k, id in local.task_sg_ids : k => id if local.is_home }
  security_group_id = each.value
  description       = "HTTPS: ECR / logs / Secrets Manager (endpoints), S3 layers, the labs JWKS (NAT)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

# --- statd ------------------------------------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "statd_from_alb" {
  for_each                     = { statd = local.statd_port, statd-live = local.statd_live_port }
  security_group_id            = aws_security_group.statd.id
  description                  = "${each.key} ${each.value} from the public ALB"
  ip_protocol                  = "tcp"
  from_port                    = each.value
  to_port                      = each.value
  referenced_security_group_id = local.alb_sg
}

resource "aws_vpc_security_group_egress_rule" "statd_to_internal_alb" {
  security_group_id            = aws_security_group.statd.id
  description                  = "The forward to the app (internal ALB :8860)"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = local.internal_sg
}

resource "aws_vpc_security_group_egress_rule" "statd_to_efs" {
  security_group_id            = aws_security_group.statd.id
  description                  = "NFS to the buffer EFS"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = local.efs_sg
}

# --- the app ----------------------------------------------------------------------------------------------------

resource "aws_vpc_security_group_ingress_rule" "app_from_alb" {
  for_each                     = { public-alb = local.alb_sg, internal-alb = local.internal_sg }
  security_group_id            = aws_security_group.app.id
  description                  = "8860 from the ${each.key}"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = each.value
}

resource "aws_vpc_security_group_egress_rule" "to_rds_own" {
  security_group_id            = aws_security_group.app.id
  description                  = "Postgres (RDS gkoi-prod2-pg-stats)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = local.own_db_sg
}

# =================================================================================================================
# SEPARATE rules on groups OTHER stacks own (additive)
# =================================================================================================================

resource "aws_vpc_security_group_egress_rule" "alb_to_stats" {
  for_each = {
    statd      = { port = local.statd_port, sg = aws_security_group.statd.id }
    statd-live = { port = local.statd_live_port, sg = aws_security_group.statd.id }
    stats-app  = { port = local.app_port, sg = aws_security_group.app.id }
  }
  security_group_id            = local.alb_sg
  description                  = "To the ${each.key} tasks on ${each.value.port} (va-stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = each.value.sg
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_stats_own" {
  security_group_id            = local.own_db_sg
  description                  = "Postgres from stats-app (va-stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = aws_security_group.app.id
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_statd" {
  security_group_id            = local.efs_sg
  description                  = "NFS from the statd tasks"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = aws_security_group.statd.id
}

resource "aws_vpc_security_group_ingress_rule" "internal_alb_from_statd" {
  security_group_id            = local.internal_sg
  description                  = "statd to the stats app listener 8860 (va-stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.statd.id
}

resource "aws_vpc_security_group_egress_rule" "internal_alb_to_app" {
  security_group_id            = local.internal_sg
  description                  = "To the stats app tasks on 8860 (va-stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.app.id
}
