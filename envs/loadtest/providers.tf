locals {
  tags = {
    project      = "gkoi"
    env          = "loadtest"
    purpose      = "loadtest"
    stack        = "loadtest"
    "managed-by" = "terraform"
  }
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]
  default_tags { tags = local.tags }
}
