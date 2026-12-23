variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  description = "The Terraform state bucket (us-west-2)."
  type        = string
  default     = "gkoi-tfstate-127214190346"
}

# --- the switch: envs/prod2/control-home.json. null = the committed file; only the offline tests set these three. ---

variable "control_home" {
  description = "Where the control plane lives: usw2 | use1."
  type        = string
  default     = null
}

variable "control_idle_boot" {
  description = "Services that may run here while home = usw2 (proof P7). statd is refused."
  type        = list(string)
  default     = null
}

variable "control_hold" {
  description = "Services held at 0 here although home = use1."
  type        = list(string)
  default     = null
}

# --- operating controls (they work on top of control-home.json) ------------------------------------------------------

variable "parked" {
  description = "true = both services at 0 tasks (min = max = 0)."
  type        = bool
  default     = false
}

variable "app_parked" {
  description = "true = ONLY the stats app at 0 tasks; statd keeps running, takes intake and buffers it to its EFS until the app is back (up to 1 GiB matchd / 256 MiB page / 256 MiB GKOI Live). parked = true still holds both at 0."
  type        = bool
  default     = false
}

# --- images (IMMUTABLE tags, replicated from us-west-2, pinned by digest at plan time) -------------------------------
# While envs/prod2/stats still runs them too, both tags must equal that stack's (its tests compare the two).

variable "statd_image_tag" {
  description = "gkoi/statd tag (GKOI_Analytics tag stats-0.6.0-app-0.5.0 = 3e1fb91)."
  type        = string
  default     = "0.6.0"
}

variable "stats_app_image_tag" {
  description = "gkoi/stats-app tag (GKOI_Analytics tag stats-0.6.0-app-0.5.0 = 3e1fb91)."
  type        = string
  default     = "0.5.0"
}

# --- names (the DNS records belong to envs/prod2/stats) --------------------------------------------------------------

variable "zone_name" {
  type    = string
  default = "gkoi.com"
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

# --- statd's settings (statd.json, DEPLOY.md §4b) — none of them is a secret -----------------------------------------

variable "statd_regions" {
  description = "The matchd region codes statd accepts pushes from: ONE key secret each (gkoi/prod2/stats/MATCHD_KEY_<region>). A new region's secret is made in va-secrets and FILLED before its code goes here: ECS cannot start a task whose secret has no value."
  type        = list(string)
  default     = ["apne1", "apse1", "euc1", "use1", "usw2"]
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
  description = "The SAME identity as prod's matchd: the site's labs JWKS, issuer, audience. default_region: the region a token without one counts under."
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

# --- the stats app (DEPLOY.md A3) ------------------------------------------------------------------------------------

variable "stats_admin_user" {
  description = "STATS_ADMIN_USER: the ONE admin's sign-in name (not a secret; its initial password is gkoi/prod2/stats/ADMIN_INITIAL_PASSWORD)."
  type        = string
  default     = "admin"
}

variable "log_retention_days" {
  type    = number
  default = 30
}
