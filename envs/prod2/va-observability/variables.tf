variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

variable "control_home" {
  description = "Where the control plane lives (usw2 | use1). null = envs/prod2/control-home.json; only the offline tests set it."
  type        = string
  default     = null
}

variable "alerts_topic_name" {
  description = "The EXISTING SNS topic in us-east-1 (made by hand). Not managed here."
  type        = string
  default     = "gkoi-ops-alerts"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "ecs_log_streams" {
  description = "The control plane's ECS log groups: /gkoi/prod2/ecs/<name>."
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

# Alarm thresholds (tests/plan.tftest.hcl pins them)
variable "rds_cpu_high_pct" {
  type    = number
  default = 80
}

variable "rds_free_storage_low_bytes" {
  type    = number
  default = 2147483648 # 2 GiB
}

variable "rds_freeable_memory_low_bytes" {
  type    = number
  default = 134217728 # 128 MiB
}

variable "rds_connections_high" {
  description = "db.t4g.small allows ~200 connections."
  type        = number
  default     = 160
}

variable "valkey_memory_high_pct" {
  description = "noeviction: writes FAIL at 100 %, so warn early."
  type        = number
  default     = 75
}

variable "alb_5xx_per_5min" {
  type    = number
  default = 20
}

variable "valkey_replication_lag_high_s" {
  description = "Per product Valkey member, ReplicationLag (seconds, Maximum over 5 minutes, 2 periods) above this alarms. Only the replica reports it."
  type        = number
  default     = 5
}

variable "ecs_cluster_name" {
  description = "va-network's ECS cluster (its metrics' ClusterName)."
  type        = string
  default     = "gkoi-prod2"
}

variable "site_role_services" {
  description = "The site's three ECS services: the dashboard's per-role widget."
  type        = list(string)
  default     = ["cms", "cms-api", "cms-worker"]
}

variable "site_role_target_groups" {
  description = "The site's web target groups (va-edge-alb output keys) that get the no-healthy-target and per-group 5xx alarms."
  type        = list(string)
  default     = ["cms", "cms-api"]
}

variable "cdn_distributions" {
  description = "The CloudFront distributions (made by hand, in no state) that get the additional metrics and a row on gkoi-prod2-cdn: name => id."
  type        = map(string)
  default = {
    labs = "E28154TBILFIGK"
    cdn  = "E16YQ7HYLBQUPQ"
    dl   = "E27Z0UTJK9ZKID"
    www  = "E32GUUVFJFZWS7"
    live = "E18952ZBU48RL9"
    vod  = "E2LXDFW5VZ1UHD"
  }
}
