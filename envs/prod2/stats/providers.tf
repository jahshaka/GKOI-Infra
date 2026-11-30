locals {
  tags = {
    project      = "gkoi"
    env          = "prod2"
    "managed-by" = "terraform"
    stack        = "stats"
  }
}

# Home (us-west-2): everything but the CloudFront certificate.
provider "aws" {
  region              = "us-west-2"
  allowed_account_ids = [var.account_id]
  default_tags { tags = local.tags }
}

# us-east-1: ONLY the ACM certificate of the stats.gkoi.com distribution (CloudFront takes certificates from there).
provider "aws" {
  alias               = "use1"
  region              = "us-east-1"
  allowed_account_ids = [var.account_id]
  default_tags { tags = local.tags }
}
