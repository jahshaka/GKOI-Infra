locals {
  tags = {
    project      = "gkoi"
    env          = "prod2"
    "managed-by" = "terraform"
    stack        = "upgrade-page"
  }
}

# Home (us-west-2): the safety-net bucket. CloudFront's KeyValueStore and Function are global (the provider sends them
# to CloudFront's own endpoint whatever the region).
provider "aws" {
  region              = "us-west-2"
  allowed_account_ids = [var.account_id]
  default_tags { tags = local.tags }
}
