variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

variable "cluster_name" {
  description = "The ECS cluster the one-off split tasks run in (the compute stack's). Read at RUN time only (run config)."
  type        = string
  default     = "gkoi-prod2"
}

variable "transit_bucket" {
  description = "The private transit bucket of the 2026-11 Lightsail → RDS move (kept; no task reads it since revision 5): SSE-S3, objects expired after transit_days."
  type        = string
  default     = "gkoi-prod2-db-transit-127214190346"
}

variable "transit_days" {
  type    = number
  default = 7
}

# App → database, its ONE role (the owner AND the role the services connect as — the repos' C-4 rule: mikaido +
# filemanager infra/postgres/app-role.sql, aisolver-www scripts/db/owner-role.sql) and the secret holding its password.
# MUST match the compute stack's env (env-defaults.tf: DB_NAME/DB_USER, POSTGRES_DB/POSTGRES_APP_USER) and its secrets.
# The copy task dumps as this role on the OLD instance and gives it the SAME password on the NEW one.
variable "apps" {
  type = map(object({
    db        = string
    role      = string
    pw_secret = string
  }))
  default = {
    cms    = { db = "aisolver_cms", role = "cms", pw_secret = "gkoi/prod2/cms/DB_PASSWORD" }
    engine = { db = "mikaido", role = "mikaido_app", pw_secret = "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" }
    fm     = { db = "filemanager", role = "filemanager_app", pw_secret = "gkoi/prod2/fm/POSTGRES_APP_PASSWORD" }
  }
  validation {
    condition     = alltrue([for k in ["cms", "engine", "fm"] : contains(keys(var.apps), k)])
    error_message = "apps must hold cms, engine and fm (the copy tasks' products)."
  }
}

# The mirror pushed once by the orchestrator (registry extra_repositories). The plan resolves the tag to its digest
# (data.aws_ecr_image) and fails if it was not pushed.
variable "postgres_image_tag" {
  description = "gkoi/ci-postgres: postgres:16.15-alpine (prod's 16.15; pg_dump / pg_restore 16), pulled by digest sha256:aa6cb33cf4c19c765cefcf48d96176258800870a9a1e930ad126200f9d825139."
  type        = string
  default     = "16.15-alpine"
}

variable "task_size" {
  type = object({
    cpu    = number
    memory = number
  })
  default = { cpu = 512, memory = 1024 }
}

variable "engine_redis_url_secret" {
  description = "The secret holding the engine's REDIS_URL (with its db number), created by the compute stack. The key carry's OLD side (audit N9)."
  type        = string
  default     = "gkoi/prod2/engine/REDIS_URL"
}

variable "db_home" {
  description = "null (default) = envs/prod2/db-home.json (the ONE switch, shared with compute, stats, ops and tools/gkoi-db-split). A map { cms, engine, fm } here is for the offline tests only."
  type        = map(string)
  default     = null
  validation {
    condition     = var.db_home == null ? true : (jsonencode(sort(keys(var.db_home))) == jsonencode(["cms", "engine", "fm"]) && alltrue([for v in values(var.db_home) : contains(["shared", "own"], v)]))
    error_message = "db_home: null or exactly cms, engine, fm; each shared or own."
  }
}
