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
  default     = true # C1 of the database split (2026-12-17): parked for the copy; back to false at the unpark
}

# -----------------------------------------------------------------------------------------------------------------
# The no-crossover split (SPEC-PROD-NO-CROSSOVER-V1 B6)
# -----------------------------------------------------------------------------------------------------------------

variable "db_home" {
  description = <<-EOT
    MIGRATION SWITCH, deleted by B8 of SPEC-PROD-NO-CROSSOVER-V1 (rule 10). null (default) = the "stats" entry of
    envs/prod2/db-home.json, the ONE switch shared with compute, ops, db-restore and tools/gkoi-db-split; a value here is
    for the offline tests only. shared = the stats APP uses the old shared instance gkoi-prod2-pg; own = the data stack
    product_db.stats instance (gkoi-prod2-pg-stats). It moves the app only: the one-off bootstrap ALWAYS targets the
    shared instance (revision 5 audit B1: the own instance's stats database is made by the copy task alone, so the live
    app can never be pointed at a bootstrap-made EMPTY database). own needs that store and its managed master.
  EOT
  type        = string
  default     = null
  validation {
    condition     = contains(["shared", "own"], coalesce(var.db_home, jsondecode(file("${path.module}/../db-home.json")).stats))
    error_message = "db_home (or db-home.json's stats) is shared or own."
  }
  validation {
    condition     = coalesce(var.db_home, jsondecode(file("${path.module}/../db-home.json")).stats) != "own" || can(data.terraform_remote_state.data.outputs.product_db["stats"].endpoint)
    error_message = "db_home = own needs the data stack output product_db.stats (apply envs/prod2/data with products.stats.create = true first)."
  }
  # Revision 5: the own instance is created EMPTY with an RDS-managed master; the home is never reached with the old one.
  validation {
    condition     = coalesce(var.db_home, jsondecode(file("${path.module}/../db-home.json")).stats) != "own" || try(data.terraform_remote_state.data.outputs.product_db["stats"].master_secret_arn != null, false)
    error_message = "db_home = own needs product_db.stats.master_secret_arn (the own instance's RDS-managed master)."
  }
}

# -----------------------------------------------------------------------------------------------------------------
# Images (the War Room's tagged release, built from the kit and pushed from the box; IMMUTABLE tags, pinned by digest)
# -----------------------------------------------------------------------------------------------------------------

variable "statd_image_tag" {
  description = "gkoi/statd tag (statd 0.6.0: the War Room 2.0.3.0 analytics — content_load.route cdn | url | base, matchd no_connect + match_end fields; GKOI_Analytics tag stats-0.6.0-app-0.5.0 = 3e1fb91). The plan resolves it to its digest."
  type        = string
  default     = "0.6.0"
}

variable "stats_app_image_tag" {
  description = "gkoi/stats-app tag (the stats app 0.5.0, with statd 0.6.0; GKOI_Analytics tag stats-0.6.0-app-0.5.0 = 3e1fb91; run the app's rebuild ONCE after the deploy). The plan resolves it to its digest."
  type        = string
  default     = "0.5.0"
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
  default     = ["apne1", "apse1", "euc1", "use1", "usw2"] # apse1: Singapore (War Room 2.0.3.0), after its secret had a value
  validation {
    condition     = length(var.statd_regions) > 0 && alltrue([for r in var.statd_regions : can(regex("^[a-z0-9]{2,16}$", r))]) && length(distinct(var.statd_regions)) == length(var.statd_regions)
    error_message = "statd_regions: 1+ distinct region codes of [a-z0-9]{2,16}."
  }
}

variable "statd_regions_staged" {
  description = <<-EOT
    Region codes whose MATCHD_KEY_<region> secret is CREATED (empty) but NOT yet given to statd. A new game region goes
    here first: apply (one secret, statd untouched), put the value, THEN move the code into statd_regions (statd's task
    definition replaced; the deployment is min 0 % / max 100 %, so an EMPTY secret there would stop statd: ECS cannot
    start a task whose secret has no value). The same key keeps the same secret resource across the move (no recreate).
  EOT
  type        = list(string)
  default     = [] # empty: apse1 (Singapore) moved into statd_regions once MATCHD_KEY_apse1 had its value
  validation {
    condition     = alltrue([for r in var.statd_regions_staged : can(regex("^[a-z0-9]{2,16}$", r))]) && length(setintersection(var.statd_regions_staged, var.statd_regions)) == 0
    error_message = "statd_regions_staged: region codes of [a-z0-9]{2,16}, none of them already in statd_regions."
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
