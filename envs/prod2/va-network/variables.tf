variable "account_id" {
  description = "The AWS account every provider is locked to."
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

variable "home_cidr" {
  description = "The new home VPC's CIDR. Not in modules/regions on purpose: ECR replication is built from that catalogue."
  type        = string
  default     = "10.60.0.0/16"
}

variable "home_nat_mode" {
  description = "NAT in the home region: single (one NAT, ruled 2026-11-10) or per_az (one per AZ, +1 NAT's cost)."
  type        = string
  default     = "single"
}

variable "home_interface_endpoints" {
  description = "Interface endpoints in the home VPC's private subnets (one ENI per AZ each). The same nine as the us-west-2 home."
  type        = list(string)
  default = [
    "ecr.api",
    "ecr.dkr",
    "secretsmanager",
    "logs",
    "ssm",
    "ssmmessages",
    "ec2messages",
    "kms",
    "sts",
  ]
}

variable "flow_log_retention_days" {
  type    = number
  default = 7
}

variable "flow_log_traffic_type" {
  description = "ALL | ACCEPT | REJECT."
  type        = string
  default     = "ALL"
}
