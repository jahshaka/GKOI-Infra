variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

# =================================================================================================================
# Images — repo name (gkoi/<name>) → an immutable tag or a digest (sha256:…).
# =================================================================================================================

variable "images" {
  description = <<-EOT
    Overrides on top of envs/prod2/releases/*.json (lane C's gkoi-release writes one per repo: images.<name>.digest).
    A value is an ECR tag (gkoi-2026.11.11-1) or a digest (sha256:<64 hex>). Every image an enabled task uses must
    resolve from one of the two, or the plan stops with the list of the missing ones.
  EOT
  type        = map(string)
  default     = {}
  validation {
    condition     = alltrue([for v in values(var.images) : can(regex("^(sha256:[0-9a-f]{64}|[A-Za-z0-9_][A-Za-z0-9_.-]{0,127})$", v))])
    error_message = "Each images value must be an ECR tag or sha256:<64 hex>."
  }
}

# =================================================================================================================
# Switches
# =================================================================================================================

variable "engine_edge_sidecar" {
  description = <<-EOT
    true (SPEC-ENGINE-EDGE-SIDECAR-V1): the engine-api task = api + the gkoi/engine-edge nginx; the ALB forwards to
    the edge on engine_edge_port. false: the ALB forwards to the api on 3000 directly (a rehearsal before the edge image
    exists — the origin-live lock then rests on the ALB rules alone).
  EOT
  type        = bool
  default     = true
}

variable "engine_edge_port" {
  type    = number
  default = 8080
}

variable "fm_web_enabled" {
  description = "Run the FM admin console (fm-web). Nothing routes to it today — see README 'fm-web'. Off (orchestrator 2026-11-10)."
  type        = bool
  default     = false
}

variable "fm_web_attach_lb" {
  description = "Register fm-web in its target group. Only once a listener rule forwards to that group (ECS refuses a target group with no load balancer)."
  type        = bool
  default     = false
}

variable "wait_for_steady_state" {
  description = "true = an apply waits for every changed service to reach a steady deployment (fails on a rollback)."
  type        = bool
  default     = false
}

# =================================================================================================================
# Sizes and counts
# =================================================================================================================

variable "sizes" {
  description = "Fargate task size per task family (cpu units / MiB). NOT the cms service's: that is envs/prod2/site-roles.json cms_size (var.cms_size in tests)."
  type = map(object({
    cpu    = number
    memory = number
  }))
  default = {
    cms-api        = { cpu = 2048, memory = 4096 } # SPEC-SITE-ROLES-V1 (operator 2026-12-18: 2 vCPU / 4 GB each; 4 GiB also gives V8 the full young generation — cms-roles.tf "MEMORY")
    cms-worker     = { cpu = 2048, memory = 4096 } # the same (ffmpeg encodes run here)
    engine-api     = { cpu = 512, memory = 1024 }  # 2026-11-18: was 1024 / 2048; 7-day max CPU 26.9 %, memory 6.9 % (transport audit §4.8-C)
    engine-worker  = { cpu = 1024, memory = 2048 }
    fm-api         = { cpu = 512, memory = 1024 }
    fm-worker      = { cpu = 512, memory = 2048 } # compose: mem_limit 1536m
    fm-web         = { cpu = 256, memory = 512 }
    cms-migrate    = { cpu = 512, memory = 1024 }
    engine-migrate = { cpu = 512, memory = 1024 }
    fm-migrate     = { cpu = 256, memory = 512 }
  }
  validation {
    condition     = !contains(keys(var.sizes), "cms")
    error_message = "sizes: the cms service's size is envs/prod2/site-roles.json cms_size (var.cms_size), not sizes[\"cms\"]."
  }
}

variable "engine_worker_ephemeral_gib" {
  description = <<-EOT
    The engine worker's disk (the Download MP4 build's scratch, VOD_BUILD_DIR). Worst case: a 130-minute recording at
    12 Mb/s = 130 × 60 × 12e6 / 8 ≈ 11.7 GB; the build needs ~2.2 × that ≈ 25.7 GB plus the 2 GB reserve ≈ 27.7 GB,
    plus the image layers (~2 GB, they share this disk). 60 GiB = one worst-case build with 2× headroom (or two at
    once, VOD_MP4_CONCURRENCY=2, just fitting). Fargate allows 21–200.
  EOT
  type        = number
  default     = 60
  validation {
    condition     = var.engine_worker_ephemeral_gib >= 50 && var.engine_worker_ephemeral_gib <= 200
    error_message = "engine_worker_ephemeral_gib must be 50–200 (a 130-minute 12 Mb/s Download build needs ~28 GB free)."
  }
}

variable "worker_capacity" {
  description = "min/max of the services WITHOUT a target group. The load-balanced ones read theirs from edge-alb's outputs (raise them there). NOT cms-worker's: that is envs/prod2/site-roles.json worker (var.cms_worker_capacity in tests)."
  type = map(object({
    min = number
    max = number
  }))
  default = {
    engine-worker = { min = 1, max = 1 }
    fm-worker     = { min = 1, max = 1 }
  }
  validation {
    condition     = !contains(keys(var.worker_capacity), "cms-worker")
    error_message = "worker_capacity: cms-worker's is envs/prod2/site-roles.json worker (var.cms_worker_capacity), not worker_capacity[\"cms-worker\"]."
  }
}

variable "fm_web_capacity" {
  description = "fm-web's bounds when it is not registered in its target group (fm_web_attach_lb = false)."
  type = object({
    min = number
    max = number
  })
  default = { min = 1, max = 1 }
}

variable "cpu_target_percent" {
  type    = number
  default = 60
}

# =================================================================================================================
# Secrets — Secrets Manager entries gkoi/prod2/<app>/<NAME>, created EMPTY (no version). The orchestrator fills each
# before the first task starts (an ECS secret without a value stops the task: ResourceNotFoundException).
# =================================================================================================================

variable "secrets" {
  description = "app → the secret names created under gkoi/prod2/<app>/."
  type        = map(list(string))
  default = {
    cms = [
      "DB_PASSWORD",
      "AUTH_ENCRYPTION_KEY",
      "APP_API_SECRET",
      "LABS_SUB_KEY",
      "APP_UPDATES_SECRET", # seals the app-update signing keys (SPEC-CMS-APP-UPDATER-V2 U4) — filled before the task that reads it
      "COMMERCE_PAYOUT_KEY",
      "RATE_LIMIT_REDIS_URL",
      "SMTP_PASS",
      "APP_SYNC_SECRET",          # 1.1.8 P7: seals the site's sync signing keys (kernel config.ts; unset = every sync 503 sync_signing_unavailable)
      "FILES_CLIENT_KEYS_SECRET", # 1.1.8 P7: seals the file server's client pull keys the site holds (packages/files env.ts)
    ]
    engine = [
      "POSTGRES_APP_PASSWORD",
      "REDIS_URL",
      "SESSION_COOKIE_SECRET",
      "VAULT_MASTER_KEY",
      "GATEWAY_SHARED_SECRET",
      "RELAY_SHARED_SECRET",
      "MK_POOL_READ_SECRET",
      "MK_POOL_API_PASS",
      "PREVIEW_TOKEN_KEY",
      "TWITCH_CLIENT_SECRET",
      "GOOGLE_CLIENT_SECRET",
      "KICK_CLIENT_SECRET",
      "CONTROL_TOKEN_KEY", # 1.1.8 P7: the grant's control token key — the api AND the migrator refuse to boot without it in gateway mode
    ]
    fm = [
      "POSTGRES_APP_PASSWORD",
      "REDIS_URL",
      "SESSION_COOKIE_SECRET",
      "VAULT_MASTER_KEY",
      "GATEWAY_SHARED_SECRET",
      "CDN_PRIVATE_KEY_B64",
    ]
  }
}

variable "extra_secrets" {
  description = "app → MORE names to create (added to var.secrets), e.g. { cms = [\"CMS_LABS_ISOLATION_TOKEN\"] } with cms_nginx_secret_env."
  type        = map(list(string))
  default     = {}
}

variable "secret_recovery_days" {
  type    = number
  default = 7
}

# env var → "<app>/<SECRET NAME>" (one of var.secrets). A value shared by two services is ONE secret: the CMS's
# GATEWAY_SHARED_SECRET IS the engine's; its FILES_SHARED_SECRET IS the file manager's GATEWAY_SHARED_SECRET.
variable "cms_server_secret_env" {
  type = map(string)
  default = {
    DB_PASSWORD           = "cms/DB_PASSWORD"
    AUTH_ENCRYPTION_KEY   = "cms/AUTH_ENCRYPTION_KEY"
    APP_API_SECRET        = "cms/APP_API_SECRET"
    LABS_SUB_KEY          = "cms/LABS_SUB_KEY"
    APP_UPDATES_SECRET    = "cms/APP_UPDATES_SECRET"
    RATE_LIMIT_REDIS_URL  = "cms/RATE_LIMIT_REDIS_URL"
    GATEWAY_SHARED_SECRET = "engine/GATEWAY_SHARED_SECRET"
    FILES_SHARED_SECRET   = "fm/GATEWAY_SHARED_SECRET"
    # 1.1.8 P7. A secret that is not in this map never reaches the container (the dev box's explicit-env trap).
    APP_SYNC_SECRET          = "cms/APP_SYNC_SECRET"
    FILES_CLIENT_KEYS_SECRET = "cms/FILES_CLIENT_KEYS_SECRET"
  }
}

variable "cms_nginx_secret_env" {
  description = "Optional: CMS_LABS_ISOLATION_TOKEN = \"cms/CMS_LABS_ISOLATION_TOKEN\" (and extra_secrets = { cms = [\"CMS_LABS_ISOLATION_TOKEN\"] })."
  type        = map(string)
  default     = {}
}

variable "engine_secret_env" {
  description = "The api, the worker and the migrator share one engine env (as compose's one env file). POSTGRES_PASSWORD is the APP role's password too: the api schema requires it, and the RDS master never reaches a task."
  type        = map(string)
  default = {
    POSTGRES_PASSWORD     = "engine/POSTGRES_APP_PASSWORD"
    POSTGRES_APP_PASSWORD = "engine/POSTGRES_APP_PASSWORD"
    REDIS_URL             = "engine/REDIS_URL"
    SESSION_COOKIE_SECRET = "engine/SESSION_COOKIE_SECRET"
    VAULT_MASTER_KEY      = "engine/VAULT_MASTER_KEY"
    GATEWAY_SHARED_SECRET = "engine/GATEWAY_SHARED_SECRET"
    RELAY_SHARED_SECRET   = "engine/RELAY_SHARED_SECRET"
    MK_POOL_READ_SECRET   = "engine/MK_POOL_READ_SECRET"
    MK_POOL_API_PASS      = "engine/MK_POOL_API_PASS"
    PREVIEW_TOKEN_KEY     = "engine/PREVIEW_TOKEN_KEY"
    # 1.1.8 P7 (engine config.ts: required when AUTH_MODE=gateway, >= 32 bytes). migrate.tf's engine-migrate is built
    # from the same container (merge(local.engine_api, …)), so the migrator carries it too.
    CONTROL_TOKEN_KEY = "engine/CONTROL_TOKEN_KEY"
  }
}

variable "fm_secret_env" {
  description = "fm-api, fm-worker and the migrator share one FM env. POSTGRES_PASSWORD = the app role's (as the engine)."
  type        = map(string)
  default = {
    POSTGRES_PASSWORD     = "fm/POSTGRES_APP_PASSWORD"
    POSTGRES_APP_PASSWORD = "fm/POSTGRES_APP_PASSWORD"
    REDIS_URL             = "fm/REDIS_URL"
    SESSION_COOKIE_SECRET = "fm/SESSION_COOKIE_SECRET"
    VAULT_MASTER_KEY      = "fm/VAULT_MASTER_KEY"
    GATEWAY_SHARED_SECRET = "fm/GATEWAY_SHARED_SECRET"
    CDN_PRIVATE_KEY_B64   = "fm/CDN_PRIVATE_KEY_B64"
  }
}

variable "live_origin_secret_id" {
  description = "The EXISTING origin-live secret (edge-alb reads the same one). Only its ARN is read here, never its value."
  type        = string
  default     = "gkoi/edge/live-origin"
}

variable "live_origin_secret_json_key" {
  description = "null = the secret string IS the value; else the JSON key holding it (as edge-alb)."
  type        = string
  default     = null
}

# =================================================================================================================
# Plain environment. The defaults live in env-defaults.tf (locals); these maps are MERGED on top (a key here wins,
# the other defaults stay). "__SET_ME__" in a default = a value only the operator / the prod box knows: the plan
# refuses to run while any enabled container still carries one. Never put a secret here — secrets go in Secrets Manager.
# =================================================================================================================

variable "cms_server_env" {
  type    = map(string)
  default = {}
}

variable "cms_nginx_env" {
  type    = map(string)
  default = {}
}

variable "engine_env" {
  description = "The api, the worker and the engine migrator share it (compose's one env file)."
  type        = map(string)
  default     = {}
}

# SPEC-ONE-INGEST-ADDRESS-V1 (the 1.1.8 stopped release; envs/prod2/media/README.md "The one ingest address + SRT"):
# the api's AUTOMATIC ingest entry. "" (the default) = off: the engine env is exactly as before. Set it AFTER the media
# agents run with media's ingest_auto_host (mikaido docker/mikaido.engine.env.example: agents first, then the api);
# ROLLBACK: empty it BEFORE rolling any media agent back. A registry-only engine (RELAY_REGISTRY_ONLY=1, prod) needs the
# explicit ports or it hands out no `auto` entry.
variable "ingest_auto_host" {
  description = "INGEST_AUTO_HOST of the api / worker / migrator (stream.gkoi.com); \"\" = unset (today)."
  type        = string
  default     = "stream.gkoi.com"
  validation {
    condition     = var.ingest_auto_host == "" || can(regex("^[a-z0-9-]+(\\.[a-z0-9-]+)+$", var.ingest_auto_host))
    error_message = "ingest_auto_host: \"\" or a bare host name (no scheme, port or path — the api refuses its boot otherwise)."
  }
}

variable "ingest_auto_rtmps_port" {
  description = "INGEST_AUTO_RTMPS_PORT (only with ingest_auto_host): every region's pool-0 RTMPS port (11936)."
  type        = number
  default     = 11936
}

variable "ingest_auto_srt_port" {
  description = "INGEST_AUTO_SRT_PORT (only with ingest_auto_host): every region's pool-0 SRT port (18890, media's ingest_srt). null = unset."
  type        = number
  default     = 18890
}

variable "engine_edge_env" {
  description = "Overrides for the edge sidecar (PROVISIONAL names — SPEC-ENGINE-EDGE-SIDECAR-V1 E1; align with lane B's image)."
  type        = map(string)
  default     = {}
}

variable "fm_env" {
  description = "fm-api, fm-worker and the FM migrator share it."
  type        = map(string)
  default     = {}
}

# 1.1.8 P7: the file server's ops console bootstrap (filemanager apps/api/src/config.ts BOOTSTRAP_ADMIN_EMAIL): the ONLY
# address POST /ops/auth/bootstrap accepts, once, while there is no ops admin. null (the default) = the key is NOT set
# = bootstrap closed (404 bootstrap_not_configured). Never "" — the FM's schema reads "" as an invalid address and the
# api refuses to boot — so the validation refuses it. STAYS null for 1.1.8 (decision after the P7 audit): prod has no
# route to the ops console yet, and while the address is set with no admin, anything leaving through the NAT could
# reach /ops/auth/bootstrap. It is set ONLY together with that route (an after-release decision: ECS Exec
# port-forward or a source-IP rule) — README "1.1.8 release (P7)". No address is ever committed as a default.
variable "fm_bootstrap_admin_email" {
  description = "BOOTSTRAP_ADMIN_EMAIL of fm-api / fm-worker / the FM migrator; null = unset (bootstrap closed)."
  type        = string
  default     = null
  validation {
    # zod's .email() as the file server runs it (zod 3.25.76, v3/types.js:384, read from the fm/api image):
    #   /^(?!\.)(?!.*\.\.)([A-Z0-9_'+\-\.]*)[A-Z0-9_+-]@([A-Z0-9][A-Z0-9\-]*\.)+[A-Z]{2,}$/i
    # RE2 has no look-ahead, so the two (?!…) are the startswith / strcontains checks.
    condition = var.fm_bootstrap_admin_email == null || (
      can(regex("^[A-Za-z0-9_'+.-]*[A-Za-z0-9_+-]@([A-Za-z0-9][A-Za-z0-9-]*\\.)+[A-Za-z]{2,}$", var.fm_bootstrap_admin_email)) &&
      !startswith(coalesce(var.fm_bootstrap_admin_email, "x"), ".") && !strcontains(coalesce(var.fm_bootstrap_admin_email, "x"), "..")
    )
    error_message = "fm_bootstrap_admin_email: null or one e-mail address (never \"\": the file server refuses to boot on an empty value)."
  }
}

# =================================================================================================================
# What the tasks may touch (existing resources, not managed here)
# =================================================================================================================

variable "engine_vod_bucket" {
  description = "The engine's recordings bucket (S3_BUCKET). Existing, us-west-2, SSE-S3."
  type        = string
  default     = "gkoi-beta-vods"
}

variable "engine_extra_vod_buckets" {
  description = "Every other recordings bucket the engine reads (its VOD_BUCKETS allow-list) — the role gets the same access."
  type        = list(string)
  default     = []
}

variable "engine_cloudfront_distribution_ids" {
  description = "Distributions the engine invalidates (CDN_DISTRIBUTION_ID: vod.gkoi.com)."
  type        = list(string)
  default     = ["E2LXDFW5VZ1UHD"]
}

variable "engine_metrics_namespace" {
  description = "The CloudWatch namespace the engine may publish to (METRICS_CLOUDWATCH_NAMESPACE, A7; off until that is set)."
  type        = string
  default     = "GKOI/Engine"
}

variable "engine_media_scaler" {
  description = "true = the engine WORKER's task role may scale the media ASGs (autoscaling SetDesiredCapacity / TerminateInstanceInAutoScalingGroup on gkoi-prod2-media-*, every region; DescribeAutoScalingGroups) — SPEC-MEDIA-MULTI-SERVER-V1 §2.5. Default false = no grant."
  type        = bool
  default     = false
}

variable "fm_assets_bucket" {
  description = "The file manager's assets bucket (S3_ASSETS_BUCKET). Existing, us-west-2, SSE-S3."
  type        = string
  default     = "gkoi-beta-files"
}

variable "parked_services" {
  description = <<-EOT
    The services held at 0 tasks (min = max = 0). Default: ALL of them (the state since 2026-11-11 — the services share
    the LIVE buckets and call the live hosts, so they run only inside a switch-over window). The private go-live
    rehearsal runs the engine alone: ["cms", "fm-api", "fm-worker", "fm-web"] together with rehearsal = true
    (envs/prod2/rehearsal/README.md). The window: []. Replaces the old all-or-nothing `parked` (true = this default,
    false = []).
  EOT
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for s in var.parked_services : contains(["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "fm-web"], s)])
    error_message = "parked_services names services: cms, cms-api, cms-worker, engine-api, engine-worker, fm-api, fm-worker, fm-web."
  }
}

variable "rehearsal" {
  description = <<-EOT
    The private go-live rehearsal (envs/prod2/rehearsal/README.md). true = the engine (api, worker, migrator) records
    into the data stack's SCRATCH bucket (S3_BUCKET = data output rehearsal_vods_bucket; VOD_BUCKETS dropped) and its
    task roles reach ONLY that bucket — gkoi-beta-vods (the live one) is neither configured nor writable; the vod.gkoi.com
    CDN is not used (CDN_DOWNLOAD_BASE and CDN_DISTRIBUTION_ID blank, no invalidation right). The plan refuses it unless
    cms and the file manager stay parked (they share the live buckets). Flip it together with media's `rehearsal`.
    NEVER true in the window: recordings would land in a bucket that expires them after 3 days.
  EOT
  type        = bool
  default     = false
}

variable "cms_source_cidrs" {
  description = <<-EOT
    The CMS's source addresses as engine.gkoi.com / files.gkoi.com see them (audit 2026-11-11 B3-5): the home NAT
    (32.189.104.202 — the CMS on ECS leaves by it; so does every other ECS task). The engine edge's EDGE_ALLOW_CIDR / _2
    and the api's TRUSTED_PROXIES. edge-alb has the same variable (the files allow-list) — keep the two equal. 1–2 IPv4
    CIDRs (the edge template takes two). History: until the P4 window (2026-11-11) the list also held the Lightsail site
    box, 52.24.67.48 — that server was retired on 2026-11-17 and its address released: never add it back.
  EOT
  type        = list(string)
  default     = ["32.189.104.202/32"]
  validation {
    condition = (
      length(var.cms_source_cidrs) >= 1 && length(var.cms_source_cidrs) <= 2 &&
      alltrue([for c in var.cms_source_cidrs : can(regex("^[0-9]{1,3}(\\.[0-9]{1,3}){3}/([89]|[12][0-9]|3[0-2])$", c)) && can(cidrhost(c, 0))])
    )
    error_message = "cms_source_cidrs: 1–2 IPv4 CIDRs, prefix /8–/32 (the api refuses a wider TRUSTED_PROXIES entry)."
  }
}

variable "engine_internal_lb" {
  description = "Register engine-api's api:3000 in edge-alb's INTERNAL target group (the media boxes' /internal/** path, P5). Off = the public target group only."
  type        = bool
  default     = true
}

# --- the site's private calls (SPEC-INFRA-PRIVATE-SERVICE-CALLS-V1 P3; envs/prod2/PRIVATE-SERVICE-CALLS-RUNBOOK.md) --
# Turn on in this order, one apply each: engine_trust_private_callers → private_files_calls → (a day later)
# private_engine_calls. Rollback of a call flag: false + apply (one CMS redeploy). fm-api registers in edge-alb's
# private FM target group on its own as soon as edge-alb's output private_services exists (no flag here).

variable "engine_trust_private_callers" {
  description = <<-EOT
    true = the engine's TRUSTED_PROXIES (api, worker, migrator) also lists the home VPC's private subnets (network
    output home_private_cidrs), so a call through edge-alb's internal ALB (`<viewer>, <cms task>` behind an ALB node,
    both private) still resolves to the viewer. Inert alone: nobody calls privately until private_engine_calls. Needs
    network applied with home_private_cidrs. Must be on before private_engine_calls (the preflight refuses otherwise:
    every proxied viewer would look like one CMS address and the engine's per-address limits would throttle them all).
  EOT
  type        = bool
  default     = true
}

variable "private_files_calls" {
  description = <<-EOT
    true = the CMS's FILES_SERVICE_URL becomes edge-alb's private_services.files_url (the internal ALB's :3200, plain
    HTTP inside the VPC) instead of https://files.gkoi.com through the NAT and the public ALB. APP_SERVICE_PUBLIC_URLS
    and the CSP origins (what apps and browsers see) do not change. Needs edge-alb applied with
    create_private_service_listeners. Rollback: false + apply.
  EOT
  type        = bool
  default     = true
}

variable "private_engine_calls" {
  description = <<-EOT
    true = the CMS's MIKAIDO_ENGINE_URL becomes edge-alb's private_services.engine_url (the internal ALB's :3100 → the
    api's own :3000, /api/* and /ws/* only; the engine edge sidecar is skipped). Needs
    create_private_service_listeners in edge-alb AND engine_trust_private_callers here applied first. Rollback:
    false + apply.
  EOT
  type        = bool
  default     = false
}

# --- SPEC-PROD-NO-CROSSOVER-V1 B3: each product's own Postgres -------------------------------------------------------

variable "db_home" {
  description = <<-EOT
    MIGRATION SWITCH (SPEC-PROD-NO-CROSSOVER-V1 B3, revision 5), deleted by B8 together with the shared instance (rule
    10). null (default) = read envs/prod2/db-home.json, the ONE switch shared with stats, ops, db-restore and
    tools/gkoi-db-split (so the copy task's DB_HOME and these hosts cannot disagree once each stack is applied); a map
    here is for the offline tests only. Per app (cms, engine, fm): "shared" = DB_HOST / POSTGRES_HOST is the shared
    instance (data output db_endpoint), as before; "own" = that product's own instance (data output product_db[<app>]).
    "own" needs both that product_db entry and network's product_task_security_group_ids (the plan refuses
    otherwise), and var.cms_server_env / engine_env / fm_env must not carry the DB host or port for that app.
  EOT
  type        = map(string)
  default     = null
  validation {
    condition = var.db_home == null ? true : (
      jsonencode(sort(keys(var.db_home))) == jsonencode(["cms", "engine", "fm"]) &&
      alltrue([for v in values(var.db_home) : contains(["shared", "own"], v)])
    )
    error_message = "db_home: null (envs/prod2/db-home.json) or exactly the keys cms, engine, fm; each \"shared\" or \"own\"."
  }
}

# =================================================================================================================
# The site's three roles (GKOIBuilder SPEC-SITE-ROLES-V1 §6; docs/runbooks/SITE-ROLES-PROD-SWITCH.md). One image, three
# services: cms (the front end), cms-api, cms-worker. Each switch is its own step of the runbook.
# =================================================================================================================

variable "cms_split" {
  description = <<-EOT
    STEP A: true = the services cms-api (SERVER_ROLE=api + the nginx sidecar, edge-alb's target group cms-api) and
    cms-worker (SERVER_ROLE=worker, no target group) exist BESIDE cms. Nothing about cms changes: while cms is still
    `all` it keeps the timers lock and the worker idles as a standby; no traffic reaches cms-api but edge-alb's private
    door. Needs edge-alb applied with a rule to cms-api (site_roles_door) first: the preflight refuses it otherwise
    (ECS cannot register a service in a target group no listener rule uses). Undo: false (deletes the two services).
  EOT
  type        = bool
  default     = null # null = envs/prod2/site-roles.json `split` decides
}

variable "cms_frontend_role" {
  description = <<-EOT
    STEP D: the role of the cms service. "all" (today: one process that serves everything and leads) or "frontend"
    (pages + admin + the page JSON; never the leader). "frontend" needs cms_split, edge-alb's api paths ON
    (site_roles_api_paths — the front end no longer serves them) and sizes.cms.memory >= 4096; the preflight checks
    all three. Undo (only if the platform breaks, on the operator's word): "all" — the front end serves everything again
    and leads beside the worker (the lock decides).
  EOT
  type        = string
  default     = null # null = envs/prod2/site-roles.json `frontend_role` decides
  validation {
    condition     = contains(["all", "frontend"], coalesce(var.cms_frontend_role, "all")) # null = the file (checked in the preflight)
    error_message = "cms_frontend_role: all or frontend."
  }
}

variable "cms_role_env" {
  description = "Per role, plain env merged OVER the site's env (cms_server_env) for that role's server container. DB_POOL_SIZE: front end 10 (the default), api 12 (audit M3: the api role runs the browser go-lives, floor(pool / 3) slots = 4 — DEV's 8 would give 2), worker 8. SERVER_ROLE is set by the stack, never here."
  type        = map(map(string))
  default = {
    frontend = {}
    api      = { DB_POOL_SIZE = "12" } # 4 browser go-live slots (goLiveSlotsFor = floor(pool / 3)); 8 would give 2, fewer than the one process's 3
    worker   = { DB_POOL_SIZE = "8" }
  }
  validation {
    condition     = alltrue([for r, m in var.cms_role_env : contains(["frontend", "api", "worker"], r) && !contains(keys(m), "SERVER_ROLE")])
    error_message = "cms_role_env: keys frontend / api / worker only, and never SERVER_ROLE (the stack sets it)."
  }
}

variable "cms_roll_order_wait" {
  description = "A release that moves every role rolls cms-worker and cms-api FIRST and the front end (cms) only once both are steady (the spec's \"worker + api first, front end last\"): the apply waits on the two services' deployments. false = the three roll at once."
  type        = bool
  default     = true
}

variable "site_release_path" {
  description = "TEST SEAM: the site's release file the per-role pins are read from (null = envs/prod2/releases/aisolver-www.json). The offline tests point it at a fixture; never set it for a plan."
  type        = string
  default     = null
}

variable "cms_size" {
  description = "The cms service's (the FRONT END's from step D) task size. null = envs/prod2/site-roles.json `cms_size` (2048 / 4096 from step D: the preflight refuses less than 4096 for the front end). Set only in tests."
  type = object({
    cpu    = number
    memory = number
  })
  default = null
}

variable "cms_worker_capacity" {
  description = "cms-worker's min / max. null = envs/prod2/site-roles.json `worker`: 1 / 1 by design (only the timers-lock holder works; a second task idles as a standby, and CPU target tracking would add one exactly when the leader is busy); 2 / 2 = a warm standby — the runbook's step D0, back to 1 / 1 at E. Set only in tests."
  type = object({
    min = number
    max = number
  })
  default = null
}
