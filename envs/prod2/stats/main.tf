# stats — the part of the statistics system that is not in a region: the image repositories, stats.gkoi.com's CloudFront
# distribution with its certificate and origin lock, and the stats* DNS records. statd and the stats app, their load
# balancer rules, disk, roles and logs are envs/prod2/va-stats' (us-east-1), which reads this stack's origin_lock.
#
# The old us-west-2 half (services, roles, target groups, rules, disk, security groups, secrets) was removed from here by
# SPEC-PROD-OREGON-REMOVAL-V1 A5. What is left of it: the five MATCHD_KEY_* secrets (until B3).
#
#   stage = "repos"  → only the two ECR repositories
#   stage = "full"   → the rest (module "stack"): the live value

# The public load balancer stats-origin + stats-admin point at.
data "terraform_remote_state" "va_edge" {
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

# Push rights for the box's images. The orchestrator role's own IAM grants ECR push only on the repos it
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

  alb_target = {
    dns_name = data.terraform_remote_state.va_edge.outputs.alb_dns_name
    zone_id  = data.terraform_remote_state.va_edge.outputs.alb_zone_id
  }

  zone_name     = var.zone_name
  public_host   = var.public_host
  origin_host   = var.origin_host
  admin_host    = var.admin_host
  statd_regions = var.statd_regions
  price_class   = var.cloudfront_price_class
}

# =================================================================================================================
# Let go of, NOT deleted (SPEC-PROD-OREGON-REMOVAL-V1 A5)
# =================================================================================================================

# The validation CNAMEs of stats-origin + stats-admin: ACM's record for a name is the same for every certificate of that
# name in the account, so these also renew the us-east-1 certificate. Deleted, that renewal fails months later.
removed {
  from = module.stack.aws_route53_record.alb_validation
  lifecycle {
    destroy = false
  }
}

# The old side's logs, kept until their date (B5: on or after 2027-01-23).
removed {
  from = module.stack.aws_cloudwatch_log_group.stats
  lifecycle {
    destroy = false
  }
}
