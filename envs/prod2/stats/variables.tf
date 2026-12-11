variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

# -----------------------------------------------------------------------------------------------------------------
# The two switches the apply order walks through (README "Apply order"); each step is a COMMIT of the new value.
# -----------------------------------------------------------------------------------------------------------------

variable "stage" {
  description = <<-EOT
    repos = ONLY the two ECR repositories (the first apply: the images can then be pushed from the box).
    full  = everything (the images must exist: the plan resolves each tag to its digest).
  EOT
  type        = string
  default     = "full"
  validation {
    condition     = contains(["repos", "full"], var.stage)
    error_message = "stage is repos or full."
  }
}

variable "parked" {
  description = "true = both services at 0 tasks (min = max = 0). Unpark once the secrets hold values and the database bootstrap has run."
  type        = bool
  default     = false
}

variable "app_parked" {
  description = "true = ONLY the stats app at 0 tasks; statd keeps running, takes intake and buffers it to its EFS until the app is back (README, what breaks: up to 1 GiB matchd / 256 MiB page / 256 MiB GKOI Live). An operating control, kept after the no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6, X2). parked = true still holds both at 0."
  type        = bool
  default     = false
}

# -----------------------------------------------------------------------------------------------------------------
# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6)
# -----------------------------------------------------------------------------------------------------------------

variable "db_home" {
  description = "MIGRATION SWITCH, deleted by B8 of SPEC-PROD-NO-CROSSOVER-V1 (rule 10). shared = the app, the bootstrap and its IAM use the old shared instance gkoi-prod2-pg; own = the data stack product_db.stats instance (gkoi-prod2-pg-stats). own needs that store to exist."
  type        = string
  default     = "shared"
  validation {
    condition     = contains(["shared", "own"], var.db_home)
    error_message = "db_home is shared or own."
  }
  validation {
    condition     = var.db_home == "shared" || can(data.terraform_remote_state.data.outputs.product_db["stats"].endpoint)
    error_message = "db_home = own needs the data stack output product_db.stats (apply envs/prod2/data with products.stats.create = true first)."
  }
}

# -----------------------------------------------------------------------------------------------------------------
# Images (the War Room's tagged release, built from the kit and pushed from the box; IMMUTABLE tags, pinned by digest)
# -----------------------------------------------------------------------------------------------------------------

variable "statd_image_tag" {
  description = "gkoi/statd tag (statd 0.5.1: app_exit state unclean; two listeners, 8997 + 8998; GKOI_Analytics tag stats-0.5.1-app-0.4.2 = 7d11a08). The plan resolves it to its digest."
  type        = string
  default     = "0.5.1"
}

variable "stats_app_image_tag" {
  description = "gkoi/stats-app tag (the stats app 0.4.2: the per-version x platform crash / unclean view; GKOI_Analytics tag stats-0.5.1-app-0.4.2 = 7d11a08). The plan resolves it to its digest."
  type        = string
  default     = "0.4.2"
}

variable "postgres_image_tag" {
  description = "gkoi/ci-postgres tag for the one-off database bootstrap (the mirror ops and db-restore use)."
  type        = string
  default     = "16.15-alpine"
}

# -----------------------------------------------------------------------------------------------------------------
# Names
# -----------------------------------------------------------------------------------------------------------------

variable "zone_name" {
  type    = string
  default = "gkoi.com"
}

variable "public_host" {
  description = "The CloudFront name every sender uses (the 2.0 game zip has https://stats.gkoi.com written in)."
  type        = string
  default     = "stats"
}

variable "origin_host" {
  description = "CloudFront's origin on the public ALB (locked by the origin header)."
  type        = string
  default     = "stats-origin"
}

variable "admin_host" {
  description = "The admin pages, straight to the public ALB (not through CloudFront)."
  type        = string
  default     = "stats-admin"
}

# -----------------------------------------------------------------------------------------------------------------
# statd's settings (statd.json, DEPLOY.md §4b) — none of them is a secret
# -----------------------------------------------------------------------------------------------------------------

variable "statd_regions" {
  description = "The matchd region codes statd accepts pushes from: ONE key secret each (gkoi/prod2/stats/MATCHD_KEY_<region>). The game stack's enabled regions."
  type        = list(string)
  default     = ["apne1", "euc1", "use1", "usw2"]
  validation {
    condition     = length(var.statd_regions) > 0 && alltrue([for r in var.statd_regions : can(regex("^[a-z0-9]{2,16}$", r))]) && length(distinct(var.statd_regions)) == length(var.statd_regions)
    error_message = "statd_regions: 1+ distinct region codes of [a-z0-9]{2,16}."
  }
}

variable "statd_origins" {
  description = "The game page's exact origins (/v1/collect's CORS). Prod matchd's own list: labs + www."
  type        = list(string)
  default     = ["https://labs.gkoi.com", "https://www.gkoi.com"]
  validation {
    condition     = length(var.statd_origins) > 0 && alltrue([for o in var.statd_origins : can(regex("^https://[a-z0-9.-]+(:[0-9]+)?$", o))])
    error_message = "statd_origins: https origins only, no path."
  }
}

variable "statd_identity" {
  description = "The SAME identity as prod's matchd (ops/warroom-game/config/matchd.beta-*.json): the site's labs JWKS, issuer, audience. default_region: the region a token without one counts under."
  type = object({
    jwks_url       = string
    issuer         = string
    audience       = string
    default_region = string
  })
  default = {
    jwks_url       = "https://www.gkoi.com/.well-known/labs-jwks.json"
    issuer         = "https://www.gkoi.com"
    audience       = "labs:war-room"
    default_region = "euc1"
  }
}

variable "statd_buffer_mb" {
  description = "statd's buffer caps (MiB) per share: matchd's (forward.buffer_max_mb), the page's (forward.page_buffer_max_mb), GKOI Live's (gkoi_live.buffer_max_mb)."
  type = object({
    matchd    = number
    page      = number
    gkoi_live = number
  })
  default = { matchd = 1024, page = 256, gkoi_live = 256 }
}

variable "gkoi_live_enabled" {
  description = "GKOI Live's kill switch (gkoi_live.enabled): false = every GKOI Live request 403 disabled (a task restart)."
  type        = bool
  default     = true
}

variable "statd_desired_count" {
  description = "statd tasks. v1 = 1: a second statd on the same buffer refuses to start (statd.lock). v2 (slot buffers) lifts this."
  type        = number
  default     = 1
  validation {
    condition     = var.statd_desired_count == 1
    error_message = "statd_desired_count must be 1 until the War Room's v2 statd (one buffer slot per task) lands."
  }
}

# -----------------------------------------------------------------------------------------------------------------
# The stats app (DEPLOY.md A3)
# -----------------------------------------------------------------------------------------------------------------

variable "stats_admin_user" {
  description = "STATS_ADMIN_USER: the ONE admin's sign-in name (not a secret; its initial password is gkoi/prod2/stats/ADMIN_INITIAL_PASSWORD)."
  type        = string
  default     = "admin"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "cloudfront_price_class" {
  description = "Players are world-wide (euc1 / use1 / apne1 / usw2): every edge."
  type        = string
  default     = "PriceClass_All"
}
