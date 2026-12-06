terraform {
  required_version = "= 1.9.8"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 6.0"
    }
  }

  # Its OWN state key (operator ruling 2026-12-05: shares nothing with prod2's state). The bucket + lock table are the
  # account's Terraform plumbing, not prod2 state; no prod2 stack reads this key and this stack reads no prod2 state.
  backend "s3" {
    bucket         = "gkoi-tfstate-127214190346"
    key            = "loadtest/terraform.tfstate"
    region         = "us-west-2"
    dynamodb_table = "gkoi-tflock"
    encrypt        = true
  }
}
