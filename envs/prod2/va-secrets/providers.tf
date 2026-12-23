provider "aws" {
  region              = "us-east-1"
  allowed_account_ids = [var.account_id]
  default_tags {
    tags = {
      project      = "gkoi"
      env          = "prod2"
      "managed-by" = "terraform"
      stack        = "va-secrets"
    }
  }
}
