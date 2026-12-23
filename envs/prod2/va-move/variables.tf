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

# --- The database and Valkey tasks (db.tf) -----------------------------------------------------------------------

# Each product's database, its ONE role (the owner AND the role the services connect as) and the secret with its password.
# MUST match envs/prod2/compute/env-defaults.tf (DB_NAME / DB_USER, POSTGRES_DB / POSTGRES_APP_USER) and
# envs/prod2/stats/stack/services.tf (STATS_DATABASE_URL). The copy signs in as this role on the OLD side and gives it the
# SAME password on the NEW one.
variable "databases" {
  type = map(object({
    db        = string
    role      = string
    pw_secret = string
  }))
  default = {
    cms    = { db = "aisolver_cms", role = "cms", pw_secret = "gkoi/prod2/cms/DB_PASSWORD" }
    engine = { db = "mikaido", role = "mikaido_app", pw_secret = "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" }
    fm     = { db = "filemanager", role = "filemanager_app", pw_secret = "gkoi/prod2/fm/POSTGRES_APP_PASSWORD" }
    stats  = { db = "stats", role = "stats_app", pw_secret = "gkoi/prod2/stats/DB_PASSWORD" }
  }
  validation {
    condition     = jsonencode(keys(var.databases)) == jsonencode(["cms", "engine", "fm", "stats"])
    error_message = "databases holds exactly cms, engine, fm and stats."
  }
}

variable "postgres_image_tag" {
  description = "gkoi/ci-postgres: our mirror of postgres:16.15-alpine (pg_dump / pg_restore 16). The plan resolves the tag to its digest in the us-east-1 registry and fails if it is not there."
  type        = string
  default     = "16.15-alpine"
}

variable "engine_old_redis_url_secret" {
  description = "The us-east-1 secret with the OLD engine Valkey address (made by va-secrets, filled by gkoi-move-secrets)."
  type        = string
  default     = "gkoi/prod2/move/engine-old-redis-url"
}

variable "task_size" {
  type = object({
    cpu    = number
    memory = number
  })
  default = { cpu = 512, memory = 1024 }
}

# --- The probes (probes.tf): the two live buckets, both in us-west-2 (they stay there) ------------------------------

variable "files_bucket" {
  description = "The file server's bucket. MUST match envs/prod2/compute fm_assets_bucket."
  type        = string
  default     = "gkoi-beta-files"
}

variable "recordings_bucket" {
  type    = string
  default = "gkoi-beta-vods"
}
