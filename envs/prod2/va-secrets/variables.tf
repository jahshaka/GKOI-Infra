variable "account_id" {
  description = "The AWS account the provider is locked to."
  type        = string
  default     = "127214190346"
}

variable "state_bucket" {
  description = "The Terraform state bucket (us-west-2)."
  type        = string
  default     = "gkoi-tfstate-127214190346"
}

variable "control_home" {
  description = "Where the control plane lives: usw2 | use1. null = envs/prod2/control-home.json (the committed switch); only the tests set it."
  type        = string
  default     = null
}

variable "aws_cli_image_tag" {
  description = "gkoi/ci-aws-cli: our mirror of amazon/aws-cli. The plan resolves the tag to its digest in the us-east-1 registry and fails if it is not there."
  type        = string
  default     = "2.22.35"
}
