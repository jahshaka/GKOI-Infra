variable "account_id" {
  description = "The AWS account every provider is locked to."
  type        = string
  default     = "127214190346"
}

variable "home_nat_mode" {
  description = "NAT in us-west-2. none: only the media and game boxes are left there, in public subnets with public IPs."
  type        = string
  default     = "none"
}

variable "edge_nat_mode" {
  description = "NAT in the media/game regions. none: their boxes sit in public subnets with public IPs."
  type        = string
  default     = "none"
}

variable "home_interface_endpoints" {
  description = "Interface endpoints in the us-west-2 VPC's private subnets (one ENI per AZ each). [] = the boxes reach AWS over the internet gateway, as in the other media / game regions. Until B4: ecr.api, ecr.dkr, secretsmanager, logs, ssm, ssmmessages, ec2messages, kms, sts."
  type        = list(string)
  default     = []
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
