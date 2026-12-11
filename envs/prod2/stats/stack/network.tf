# Security groups. The stats tasks get their OWN groups (not the shared gkoi-prod2-ecs-tasks, which reaches Valkey and
# the CMS EFS). The SHARED groups — the public ALB's, RDS's, the internal ALB's — gain only SEPARATE rule resources
# (none of them uses inline rules), so this stack never rewrites a rule it does not own.

locals {
  alb_sg      = local.edge.alb_security_group_id
  internal_sg = one(data.aws_lb.internal.security_groups)
  rds_sg      = local.data.db_security_group_id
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

resource "aws_security_group" "bootstrap" {
  name        = "gkoi-prod2-stats-db-bootstrap"
  description = "The one-off stats database bootstrap: out to RDS and HTTPS only, no ingress"
  vpc_id      = local.vpc_id
  tags        = { Name = "gkoi-prod2-stats-db-bootstrap" }
}

resource "aws_security_group" "efs" {
  name        = "gkoi-prod2-stats-efs"
  description = "statd buffer EFS: NFS from the statd tasks only"
  vpc_id      = local.vpc_id
  tags        = { Name = "gkoi-prod2-stats-efs" }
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
  referenced_security_group_id = aws_security_group.efs.id
}

resource "aws_vpc_security_group_egress_rule" "https" {
  for_each          = { statd = aws_security_group.statd.id, app = aws_security_group.app.id, bootstrap = aws_security_group.bootstrap.id }
  security_group_id = each.value
  description       = "HTTPS: ECR / logs / Secrets Manager (endpoints), S3 layers, the labs JWKS (NAT)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "efs_from_statd" {
  security_group_id            = aws_security_group.efs.id
  description                  = "NFS from the statd tasks"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = aws_security_group.statd.id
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

resource "aws_vpc_security_group_egress_rule" "to_rds" {
  for_each                     = { app = aws_security_group.app.id, bootstrap = aws_security_group.bootstrap.id }
  security_group_id            = each.value
  description                  = "Postgres (RDS)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = local.rds_sg
}

# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6, X1): 5432 out to the stats OWN instance SG, beside to_rds
# (which stays until B8). Only once the data stack holds product_db.stats.
resource "aws_vpc_security_group_egress_rule" "to_rds_own" {
  for_each                     = { for k, v in { app = aws_security_group.app.id, bootstrap = aws_security_group.bootstrap.id } : k => v if local.own_db != null }
  security_group_id            = each.value
  description                  = "Postgres (RDS gkoi-prod2-pg-stats)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = local.own_db_sg
}

# =================================================================================================================
# SEPARATE rules on the SHARED groups (additive)
# =================================================================================================================

resource "aws_vpc_security_group_egress_rule" "alb_to_stats" {
  for_each = {
    statd      = { port = local.statd_port, sg = aws_security_group.statd.id }
    statd-live = { port = local.statd_live_port, sg = aws_security_group.statd.id }
    stats-app  = { port = local.app_port, sg = aws_security_group.app.id }
  }
  security_group_id            = local.alb_sg
  description                  = "To the ${each.key} tasks on ${each.value.port} (stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = each.value.sg
}

resource "aws_vpc_security_group_ingress_rule" "rds_from_stats" {
  for_each                     = { stats-app = aws_security_group.app.id, stats-db-bootstrap = aws_security_group.bootstrap.id }
  security_group_id            = local.rds_sg
  description                  = "Postgres from ${each.key} (stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = each.value
}

# The same two on the stats OWN instance SG (owned by the data stack, B2, created with no ingress). rds_from_stats
# stays until B8.
resource "aws_vpc_security_group_ingress_rule" "rds_from_stats_own" {
  for_each                     = { for k, v in { stats-app = aws_security_group.app.id, stats-db-bootstrap = aws_security_group.bootstrap.id } : k => v if local.own_db != null }
  security_group_id            = local.own_db_sg
  description                  = "Postgres from ${each.key} (stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  referenced_security_group_id = each.value
}

resource "aws_vpc_security_group_ingress_rule" "internal_alb_from_statd" {
  security_group_id            = local.internal_sg
  description                  = "statd to the stats app listener 8860 (stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.statd.id
}

resource "aws_vpc_security_group_egress_rule" "internal_alb_to_app" {
  security_group_id            = local.internal_sg
  description                  = "To the stats app tasks on 8860 (stats stack)"
  ip_protocol                  = "tcp"
  from_port                    = local.app_port
  to_port                      = local.app_port
  referenced_security_group_id = aws_security_group.app.id
}
