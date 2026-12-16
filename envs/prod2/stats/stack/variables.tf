# The stats stack's body (envs/prod2/stats/main.tf calls it with count = stage == "full"). Descriptions: ../variables.tf.

variable "account_id" {
  type = string
}

variable "net" {
  description = "The network stack's outputs."
  type        = any
}

variable "edge" {
  description = "The edge-alb stack's outputs."
  type        = any
}

variable "data" {
  description = "The data stack's outputs."
  type        = any
}

variable "compute" {
  description = "The compute stack's outputs."
  type        = any
}

variable "repos" {
  description = "statd / stats-app → { name, url, arn } (the root's ECR repositories)."
  type = map(object({
    name = string
    url  = string
    arn  = string
  }))
}

variable "parked" {
  type = bool
}

variable "app_parked" {
  type = bool
}

variable "db_home" {
  description = "Migration switch (shared | own), deleted by B8 of SPEC-PROD-NO-CROSSOVER-V1."
  type        = string
  validation {
    condition     = contains(["shared", "own"], var.db_home)
    error_message = "db_home is shared or own."
  }
}

variable "statd_image_tag" {
  type = string
}

variable "stats_app_image_tag" {
  type = string
}

variable "postgres_image_tag" {
  type = string
}

variable "zone_name" {
  type = string
}

variable "public_host" {
  type = string
}

variable "origin_host" {
  type = string
}

variable "admin_host" {
  type = string
}

variable "statd_regions" {
  type = list(string)
}

variable "statd_regions_staged" {
  description = "Regions whose MATCHD_KEY secret exists (empty until filled) but statd does not read yet (the root variable says why)."
  type        = list(string)
  default     = []
}

variable "statd_origins" {
  type = list(string)
}

variable "statd_identity" {
  type = object({
    jwks_url       = string
    issuer         = string
    audience       = string
    default_region = string
  })
}

variable "statd_buffer_mb" {
  type = object({
    matchd    = number
    page      = number
    gkoi_live = number
  })
}

variable "gkoi_live_enabled" {
  type = bool
}

variable "statd_desired_count" {
  type = number
}

variable "stats_admin_user" {
  type = string
}

variable "log_retention_days" {
  type = number
}

variable "price_class" {
  type = string
}
