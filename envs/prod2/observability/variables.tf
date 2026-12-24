variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "alerts_topic_name" {
  description = "The EXISTING per-region SNS topic (usw2 / euc1 / use1 / apne1, + apse1 when enabled — each made by hand). Not managed here."
  type        = string
  default     = "gkoi-ops-alerts"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "ecs_log_streams" {
  description = "The OLD us-west-2 control plane's ECS log groups, kept until their dates: /gkoi/prod2/ecs/<name>."
  type        = list(string)
  default = [
    "cms-server",
    "cms-nginx",
    "cms-migrate",
    "engine-api",
    "engine-worker",
    "engine-web",
    "engine-migrate",
    "fm-api",
    "fm-worker",
    "fm-web",
    "fm-migrate",
  ]
}

variable "box_log_streams" {
  description = "Per enabled region: /gkoi/prod2/{media,game}/<region>/<name> for the EC2 boxes' CloudWatch agent."
  type        = list(string)
  default     = ["container", "syslog", "bootstrap"]
}
