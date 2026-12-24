variable "account_id" {
  description = "The AWS account the provider is locked to."
  type        = string
  default     = "127214190346"
}

variable "control_home" {
  description = "Where the control plane lives: usw2 | use1. null = envs/prod2/control-home.json (the committed switch); only the tests set it."
  type        = string
  default     = null
}
