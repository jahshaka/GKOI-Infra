# stats — the statistics system on prod 2 (GKOIBuilder_AI docs/specs/SPEC-STATS-ON-AWS-V1.md §0 AMENDMENT): statd (the
# receiver, 0.5.0) + the stats app (0.4.0, the database writer + admin pages), stats.gkoi.com. Both images are built
# from GKOI_Analytics tag stats-0.5.0-app-0.4.0 (= 9f6179c) and run pinned by digest.
#
# A STAND-ALONE stack that only ADDS: it reads network / compute / edge-alb / data by remote state (and the zone + the
# internal ALB by data source) and never re-applies a shared stack. On the shared security groups (public ALB, RDS,
# internal ALB) it adds SEPARATE rule resources only; on the public ALB's HTTPS listener it adds rules 500–509 and an
# extra certificate (aws_lb_listener_certificate); on the internal ALB one new listener (:8860). Everything it creates
# is its own: ECR repos, EFS, SGs, secrets (EMPTY), roles, log groups, task definitions, services, target groups,
# CloudFront, Route 53 records.
#
#   stage = "repos"  → only the two ECR repositories (the first apply; then push the images from the box)
#   stage = "full"   → the rest (module "stack"), services held at 0 while parked = true
#
# The whole non-repo part is ONE module call with count, so the repos-only apply is one switch, not a count on every
# resource. README.md here: the apply order, the expected plan, the secrets, what breaks with each piece off.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/data/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "compute" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/compute/terraform.tfstate"
    region = "us-west-2"
  }
}

# The move to Virginia (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B9): envs/prod2/control-home.json says where the control plane lives.
#   usw2 → this stack runs statd + the app, as before.
#   use1 → envs/prod2/va-stats runs them: both services here are held at 0 (whatever `parked` says) and stats-origin /
#          stats-admin point at the new public load balancer. CloudFront, its certificate, the stats.gkoi.com records,
#          the origin lock's value and the repositories stay HERE for good.
locals {
  # The committed file, unless the variable is set (tests).
  control_home = var.control_home != null ? var.control_home : jsondecode(file("${path.module}/../control-home.json")).home
  at_use1      = local.control_home == "use1"
  parked       = var.parked || local.at_use1

  # What stats-origin + stats-admin point at.
  alb_target = {
    dns_name = local.at_use1 ? data.terraform_remote_state.va_edge[0].outputs.alb_dns_name : data.terraform_remote_state.edge.outputs.alb_dns_name
    zone_id  = local.at_use1 ? data.terraform_remote_state.va_edge[0].outputs.alb_zone_id : data.terraform_remote_state.edge.outputs.alb_zone_id
  }
}

# The new public load balancer. Read only at use1, so a plan at usw2 needs no new state.
data "terraform_remote_state" "va_edge" {
  count   = local.at_use1 ? 1 : 0
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

# =================================================================================================================
# ECR (the registry stack's pattern: immutable tags, scan on push, AES256, keep the last 20). The registry stack's
# replication rule (prefix gkoi/) copies new pushes to the edge regions too — harmless, a few cents.
# =================================================================================================================

locals {
  repo_names = ["statd", "stats-app"]
}

resource "aws_ecr_repository" "stats" {
  for_each             = toset(local.repo_names)
  name                 = "gkoi/${each.value}"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "stats" {
  for_each   = aws_ecr_repository.stats
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 20 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 20 }
      action       = { type = "expire" }
    }]
  })
}

# Push rights for the box's images (README step 2). The orchestrator role's own IAM grants ECR push only on the repos it
# was given by hand; rather than widen that role, each stats repo carries a REPOSITORY policy letting exactly that role
# push and pull it (proven needed 2026-11-30: the first push was refused, ecr:GetDownloadUrlForLayer). Same account, so
# the resource policy alone is enough; nothing else gains any right.
data "aws_iam_role" "orchestrator" {
  name = "gkoi-orchestrator"
}

resource "aws_ecr_repository_policy" "stats_push" {
  for_each   = aws_ecr_repository.stats
  repository = each.value.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "OrchestratorPushesTheStatsImages"
      Effect    = "Allow"
      Principal = { AWS = data.aws_iam_role.orchestrator.arn }
      Action = [
        "ecr:BatchCheckLayerAvailability",
        "ecr:GetDownloadUrlForLayer",
        "ecr:BatchGetImage",
        "ecr:InitiateLayerUpload",
        "ecr:UploadLayerPart",
        "ecr:CompleteLayerUpload",
        "ecr:PutImage",
      ]
    }]
  })
}

# =================================================================================================================
# Everything else (stage = "full")
# =================================================================================================================

module "stack" {
  source = "./stack"
  count  = var.stage == "full" ? 1 : 0

  providers = {
    aws      = aws
    aws.use1 = aws.use1
  }

  account_id = var.account_id
  net        = data.terraform_remote_state.network.outputs
  edge       = data.terraform_remote_state.edge.outputs
  data       = data.terraform_remote_state.data.outputs
  compute    = data.terraform_remote_state.compute.outputs
  repos      = { for k, r in aws_ecr_repository.stats : k => { name = r.name, url = r.repository_url, arn = r.arn } }

  alb_target = local.alb_target

  parked               = local.parked
  app_parked           = var.app_parked
  statd_image_tag      = var.statd_image_tag
  stats_app_image_tag  = var.stats_app_image_tag
  postgres_image_tag   = var.postgres_image_tag
  zone_name            = var.zone_name
  public_host          = var.public_host
  origin_host          = var.origin_host
  admin_host           = var.admin_host
  statd_regions        = var.statd_regions
  statd_regions_staged = var.statd_regions_staged
  statd_origins        = var.statd_origins
  statd_identity       = var.statd_identity
  statd_buffer_mb      = var.statd_buffer_mb
  gkoi_live_enabled    = var.gkoi_live_enabled
  statd_desired_count  = var.statd_desired_count
  stats_admin_user     = var.stats_admin_user
  log_retention_days   = var.log_retention_days
  price_class          = var.cloudfront_price_class
}
