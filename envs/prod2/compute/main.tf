# Stage 3 — compute: the ECS Fargate control plane in us-west-2 (cluster gkoi-prod2), its services behind the edge-alb
# target groups, the one-off migrator task definitions, the per-app Secrets Manager entries (created EMPTY) and the
# /gkoi/ roles. Reads network, edge-alb, data and registry state; the log groups come from observability (apply it
# first). Every service min 1 / max 1 (operator 2026-11-10); a deploy surges to 200 %.

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/data/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "registry" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/registry/terraform.tfstate"
    region = "us-west-2"
  }
}

# The origin-live secret's METADATA only (its ARN); the value never enters this state.
data "aws_secretsmanager_secret" "live_origin" {
  name = var.live_origin_secret_id
}

locals {
  region = "us-west-2"
  net    = data.terraform_remote_state.network.outputs
  edge   = data.terraform_remote_state.edge.outputs
  data   = data.terraform_remote_state.data.outputs
  repos  = data.terraform_remote_state.registry.outputs.repositories

  subnets  = local.net.home_private_subnet_ids
  tasks_sg = [local.net.ecs_tasks_security_group_id]
  vpc_cidr = local.net.home_cidr
  tg       = local.edge.target_groups

  # --- each product's own task SG and Postgres (SPEC-PROD-NO-CROSSOVER-V1 B3) ---------------------------------
  # network's per-product task SGs (B1) and data's per-product stores (B2). Read with try: {} until those stacks are
  # applied with them (product_db holds only the products created there). db_home = "own" needs both (preflight).
  products = ["cms", "engine", "fm"]
  # Where each app's database lives: envs/prod2/db-home.json (the ONE switch, shared with stats, ops, db-restore and
  # tools/gkoi-db-split); var.db_home overrides it only for the offline tests.
  db_home        = var.db_home != null ? var.db_home : { for p in local.products : p => jsondecode(file("${path.module}/../db-home.json"))[p] }
  product_sg_ids = try(local.net.product_task_security_group_ids, {})
  product_db     = try(local.data.product_db, {})
  # Every task of an app (services, migrator, one-off run-task) carries [shared, its own product SG]. The shared SG
  # stays until B8 (the old instance, Valkey and EFS admit it). Before network has B1's output: [shared], as before.
  app_sgs = { for p in local.products : p => concat(local.tasks_sg, contains(keys(local.product_sg_ids), p) ? [local.product_sg_ids[p]] : []) }
  # The Postgres each app talks to. "own" without its store resolves to UNRESOLVED-… and the preflight stops the plan.
  app_db = { for p in local.products : p => (
    local.db_home[p] == "own"
    ? (contains(keys(local.product_db), p) ? { host = local.product_db[p].endpoint, port = local.product_db[p].port } : { host = "UNRESOLVED-product-db-${p}", port = 5432 })
    : { host = local.data.db_endpoint, port = local.data.db_port }
  ) }
  db_home_missing_store = sort([for p in local.products : p if local.db_home[p] == "own" && !contains(keys(local.product_db), p)])
  db_home_missing_sg    = sort([for p in local.products : p if local.db_home[p] == "own" && !contains(keys(local.product_sg_ids), p)])
  # The *_env variables are merged LAST: for an "own" app they must not carry its DB host or port (they would win).
  db_env_conflicts = sort(concat(
    local.db_home["cms"] == "own" ? [for k in ["DB_HOST", "DB_PORT"] : "cms_server_env.${k}" if contains(keys(var.cms_server_env), k)] : [],
    local.db_home["engine"] == "own" ? [for k in ["POSTGRES_HOST", "POSTGRES_PORT"] : "engine_env.${k}" if contains(keys(var.engine_env), k)] : [],
    local.db_home["fm"] == "own" ? [for k in ["POSTGRES_HOST", "POSTGRES_PORT"] : "fm_env.${k}" if contains(keys(var.fm_env), k)] : [],
  ))
  # edge-alb's internal ALB target group for the media boxes (P5); null while edge-alb has no such output yet, or off.
  engine_internal_tg = var.engine_internal_lb ? try(local.edge.engine_internal.target_group_arn, null) : null

  # --- the site's private calls (SPEC-INFRA-PRIVATE-SERVICE-CALLS-V1 P3) ---------------------------------------
  # edge-alb's private listeners on the internal ALB; null while edge-alb has no such output yet, or its flag is off.
  private_svc = try(local.edge.private_services, null)
  # network's private subnet CIDRs (the internal ALB's nodes + every task); [] until network is applied with them.
  home_private_cidrs = try(local.net.home_private_cidrs, [])
  # The CMS's private URLs, only for the flags that are on. Merged AFTER default_cms_server_env (which holds the public
  # URLs): placed in the computed base they would be overwritten by the defaults. var.cms_server_env still wins.
  private_cms_urls = merge(
    var.private_files_calls && local.private_svc != null ? { FILES_SERVICE_URL = local.private_svc.files_url } : {},
    var.private_engine_calls && local.private_svc != null ? { MIKAIDO_ENGINE_URL = local.private_svc.engine_url } : {},
  )
  # fm-api's registration in the private FM target group (services.tf); [] = the module's default, today's service.
  fm_private_lbs = local.private_svc == null ? [] : [{
    target_group_arn = local.private_svc.fm_target_group_arn
    container_name   = "api"
    container_port   = 3200
  }]

  # --- images ------------------------------------------------------------------------------------------------
  # envs/prod2/releases/<repo>.json (gkoi-release): { images: { <name>: { digest, image } } }; var.images wins.
  release_files = fileset("${path.module}/../releases", "*.json")
  release_refs = merge([
    for f in local.release_files : {
      for name, img in jsondecode(file("${path.module}/../releases/${f}")).images : name => img.digest
    }
  ]...)
  image_refs = merge(local.release_refs, var.images)

  # Which images the enabled tasks need.
  needed_images = toset(compact(concat(
    ["cms-server", "cms-nginx", "engine-api", "engine-worker", "fm-api", "fm-worker"],
    var.engine_edge_sidecar ? ["engine-edge"] : [],
    var.fm_web_enabled ? ["fm-web"] : [],
  )))
  missing_images = sort([for n in local.needed_images : n if !contains(keys(local.image_refs), n)])
  missing_repos  = sort([for n in local.needed_images : n if !contains(keys(local.repos), n)])

  image = {
    for n in local.needed_images : n => (
      !contains(keys(local.image_refs), n) ? "UNRESOLVED/gkoi/${n}" :
      "${lookup(local.repos, n, "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com/gkoi/${n}")}${startswith(local.image_refs[n], "sha256:") ? "@" : ":"}${local.image_refs[n]}"
    )
  }

  # --- THE SITE ROLES' SWITCHES: envs/prod2/site-roles.json (the committed step of the runbook), unless the variable is
  # set (the offline tests pin their own values and never depend on the file's content) -------------------------
  site_roles_switches = jsondecode(file("${path.module}/../site-roles.json"))
  cms_split           = var.cms_split != null ? var.cms_split : local.site_roles_switches.split
  cms_frontend_role   = var.cms_frontend_role != null ? var.cms_frontend_role : local.site_roles_switches.frontend_role
  cms_size            = var.cms_size != null ? var.cms_size : local.site_roles_switches.cms_size
  cms_worker_capacity = var.cms_worker_capacity != null ? var.cms_worker_capacity : local.site_roles_switches.worker

  # --- the site's per-SERVICE pins (SPEC-SITE-ROLES-V1 §6 (5); tools/gkoi-release --only) ------------------------
  # releases/aisolver-www.json `roles.<frontend|api|worker>.images.<cms-server|cms-nginx>.digest`: the image each
  # service runs. A role without a pin (or a file without `roles`) runs the file's top-level images — the last full
  # release, as before. var.images still wins over everything (an override, for every role).
  site_release_file = coalesce(var.site_release_path, "${path.module}/../releases/aisolver-www.json")
  site_release      = jsondecode(fileexists(local.site_release_file) ? file(local.site_release_file) : "{}")
  site_role_pins    = try(local.site_release.roles, {})
  cms_roles         = ["frontend", "api", "worker"]
  cms_role_image = { for r in local.cms_roles : r => { for n in ["cms-server", "cms-nginx"] : n => (
    contains(keys(var.images), n) || try(local.site_role_pins[r].images[n].digest, null) == null
    ? local.image[n]
    : "${lookup(local.repos, n, "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com/gkoi/${n}")}@${local.site_role_pins[r].images[n].digest}"
  ) } }
  bad_role_pins = sort(flatten([for r, p in local.site_role_pins : [for n, i in try(p.images, {}) : "${r}.${n}" if !can(regex("^sha256:[0-9a-f]{64}$", try(i.digest, "")))]]))

  # THE PIN RULE (audit of c5cab21, B1) — a role pin may differ from the file's top level (the last build) ONLY as a
  # page-only release leaves it, and never before the split:
  #   no `roles`                       every role runs the top level (the fallback above) — always allowed;
  #   `only` absent or "all"           (a full release) EVERY role pin = the top level: same tag, same two digests;
  #   `only` = "frontend"              (gkoi-release --only frontend) the front end's pin = the top level, and the api's
  #                                    and the worker's pins are the SAME (tag + commit + digests) — the code they ran;
  #   any other `only`                 refused (the spec has one partial release: page-only);
  #   cms_split = false                no pin may differ from the top level at all (there is only `cms`, an `all`).
  # So the migrator (the worker's pin) runs the top level's code after every full release, and a merged, older roles
  # block can never quietly roll `cms` back: it no longer matches the newer top level and the plan stops.
  site_release_only = try(local.site_release.only, "all")
  site_top_pin      = { tag = try(local.site_release.tag, null), images = { for n in ["cms-server", "cms-nginx"] : n => try(local.site_release.images[n].digest, null) } }
  site_pin_of       = { for r, p in local.site_role_pins : r => { tag = try(p.tag, null), images = { for n in ["cms-server", "cms-nginx"] : n => try(p.images[n].digest, null) } } }
  site_pin_is_top   = { for r, p in local.site_pin_of : r => jsonencode(p) == jsonencode(local.site_top_pin) }
  role_pin_problems = length(local.site_role_pins) == 0 ? [] : compact(concat(
    [for r in local.cms_roles : contains(keys(local.site_role_pins), r) ? "" : "roles.${r} is missing (a release writes all three)"],
    contains(["all", "frontend"], local.site_release_only) ? [] : ["only = \"${local.site_release_only}\": the only partial release is page-only (frontend)"],
    local.site_release_only == "all" ? [for r, ok in local.site_pin_is_top : ok ? "" : "roles.${r} is not the top level (${try(local.site_pin_of[r].tag, "?")} vs ${try(local.site_top_pin.tag, "?")}) in a full release"] : [],
    local.site_release_only == "frontend" ? [
      try(local.site_pin_is_top.frontend, false) ? "" : "only = frontend but roles.frontend is not the top level",
      jsonencode(try(local.site_role_pins.api, null)) == jsonencode(try(local.site_role_pins.worker, null)) ? "" : "only = frontend but roles.api and roles.worker differ (they must run the same code)",
    ] : [],
    local.cms_split ? [] : [for r, ok in local.site_pin_is_top : ok ? "" : "cms_split is off but roles.${r} is not the top level (it would roll cms to ${try(local.site_pin_of[r].tag, "?")})"],
  ))
  # Per role, the site commit it runs (the release file's; a role without a pin = the top-level commit).
  cms_role_commit = { for r in local.cms_roles : r => try(local.site_role_pins[r].commit, try(local.site_release.commit, "unknown")) }

  # --- the site roles on edge-alb (its output site_roles; absent until edge-alb is applied with it) -------------
  edge_roles      = try(local.edge.site_roles, { door = false, api_paths = false, api_tg_routed = false })
  edge_has_api_tg = contains(keys(local.tg), "cms-api")
  cms_split_missing = local.cms_split ? compact([
    local.edge_has_api_tg ? "" : "edge-alb has no target group cms-api (apply edge-alb with services.cms-api first)",
    local.edge_roles.api_tg_routed ? "" : "no edge-alb rule forwards to cms-api yet (apply edge-alb with site_roles_door = true first)",
  ]) : []
  cms_frontend_missing = local.cms_frontend_role == "frontend" ? compact([
    local.cms_split ? "" : "cms_split is off (no worker would hold the timers lock, no api service would answer the api paths)",
    local.edge_roles.api_paths ? "" : "edge-alb's api paths are not on (site_roles_api_paths): the front end would be sent the api paths it no longer serves",
    local.cms_size.memory >= 4096 ? "" : "cms_size.memory (site-roles.json) is ${local.cms_size.memory}: the front end needs >= 4096 (below it V8 halves its young generation — cms-roles.tf \"MEMORY\")",
    local.is_parked["cms-worker"] ? "cms-worker is parked: nothing would lead" : "",
  ]) : []

  # --- secrets -----------------------------------------------------------------------------------------------
  secret_keys = toset(flatten([for app, names in merge(var.secrets, { for a, n in var.extra_secrets : a => concat(lookup(var.secrets, a, []), n) }) : [for n in names : "${app}/${n}"]]))

  secret_arn = { for k, s in aws_secretsmanager_secret.app : k => s.arn }

  live_origin_value_from = (
    var.live_origin_secret_json_key == null
    ? data.aws_secretsmanager_secret.live_origin.arn
    : "${data.aws_secretsmanager_secret.live_origin.arn}:${var.live_origin_secret_json_key}::"
  )

  # Every "<app>/<NAME>" a container references must be a created secret.
  referenced_secret_keys = toset(concat(
    values(var.cms_server_secret_env), values(var.cms_nginx_secret_env),
    values(var.engine_secret_env), values(var.fm_secret_env),
  ))
  unknown_secret_refs = sort([for k in local.referenced_secret_keys : k if !contains(local.secret_keys, k)])

  # --- parking + the rehearsal switch ------------------------------------------------------------------------
  # Every ECS service this stack can run (the parked_services names; variables.tf validates against the same list).
  service_names = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "fm-web"]
  is_parked     = { for n in local.service_names : n => contains(var.parked_services, n) }
  # Running beside the engine in rehearsal mode would put a live-bucket service next to a scratch-bucket engine.
  # cms-api / cms-worker only when they exist (cms_split).
  rehearsal_must_park = [for n in concat(["cms", "fm-api", "fm-worker", "fm-web"], local.cms_split ? ["cms-api", "cms-worker"] : []) : n if !local.is_parked[n]]
  # The data stack's scratch bucket (null until data is applied with it).
  rehearsal_bucket = try(local.data.rehearsal_vods_bucket.name, null)
  # S3_BUCKET of the engine: the scratch bucket in rehearsal mode, else the live one.
  engine_bucket = var.rehearsal ? coalesce(local.rehearsal_bucket, "UNRESOLVED-rehearsal-bucket") : var.engine_vod_bucket
  # Rehearsal: no vod.gkoi.com (its origin is the LIVE bucket) — recording URLs are the scratch bucket's own, and the
  # engine never invalidates the live distribution. Merged over the defaults, under var.engine_env.
  rehearsal_engine_env = var.rehearsal ? { CDN_DOWNLOAD_BASE = "", CDN_DISTRIBUTION_ID = "" } : {}
  # var.engine_env is merged last: in rehearsal mode it must not bring a bucket or the CDN back.
  rehearsal_env_conflicts = var.rehearsal ? sort([for k in ["S3_BUCKET", "VOD_BUCKETS", "CDN_DOWNLOAD_BASE", "CDN_DISTRIBUTION_ID", "VOD_ARCHIVE_BUCKET"] : k if contains(keys(var.engine_env), k)]) : []

  # 1.1.8 P7 — the private archive of deleted recordings (data stack, vod-archive-bucket.tf; null until data is applied
  # with it). VOD_ARCHIVE_BUCKET on the api + worker (+ the migrator: one engine env) and the task roles' grants. Not in
  # rehearsal mode: the scratch engine archives state-only and its roles never reach the live archive.
  vod_archive_bucket = try(local.data.vod_archive_bucket.name, null)
  engine_archive_env = var.rehearsal ? {} : { VOD_ARCHIVE_BUCKET = coalesce(local.vod_archive_bucket, "UNRESOLVED-vod-archive-bucket") }

  # --- plain environment (computed base, then the variable maps on top) -------------------------------------
  cms_server_env = merge(
    {
      DB_HOST = local.app_db["cms"].host
      DB_PORT = tostring(local.app_db["cms"].port)
    },
    local.default_cms_server_env,
    local.private_cms_urls,
    var.cms_server_env,
  )

  cms_nginx_env = merge(
    { CMS_REALIP_FROM = local.vpc_cidr },
    local.default_cms_nginx_env,
    var.cms_nginx_env,
  )

  engine_env = merge(
    {
      POSTGRES_HOST       = local.app_db["engine"].host
      POSTGRES_PORT       = tostring(local.app_db["engine"].port)
      POSTGRES_USER       = lookup(merge(local.default_engine_env, var.engine_env), "POSTGRES_APP_USER", "mikaido_app")
      S3_BUCKET           = local.engine_bucket
      CDN_DISTRIBUTION_ID = length(var.engine_cloudfront_distribution_ids) > 0 ? var.engine_cloudfront_distribution_ids[0] : ""
      # With the edge sidecar the api's first proxy is 127.0.0.1 (the edge rebuilds X-Forwarded-For); without it the
      # ALB nodes (in this VPC) write X-Forwarded-For. PLUS the CMS's addresses (audit B3-5, prod: TRUSTED_PROXIES =
      # the edge + 172.26.10.107/32): the edge keeps the allow-listed CMS's chain `<viewer>, <cms>` and appends <cms>
      # again, so the api walks past the CMS hops down to the viewer the CMS wrote. Any other caller's chain is its
      # own socket address only (edge-maps-cidr.conf.template), so this trusts nothing a stranger writes.
      # engine_trust_private_callers adds the private subnets: on the internal ALB's :3100 the socket is an ALB node and
      # the chain `<viewer>, <cms task>` (both private) walks down to the viewer. cms_source_cidrs stays (the public
      # door is the rollback).
      TRUSTED_PROXIES = join(",", concat(
        [var.engine_edge_sidecar ? "127.0.0.1" : local.vpc_cidr],
        var.cms_source_cidrs,
        var.engine_trust_private_callers ? local.home_private_cidrs : [],
      ))
    },
    local.default_engine_env,
    local.rehearsal_engine_env,
    local.ingest_engine_env,
    local.engine_archive_env,
    var.engine_env,
  )
  # SPEC-ONE-INGEST-ADDRESS-V1 (1.1.8): empty at the defaults (the task definitions do not change).
  ingest_engine_env = var.ingest_auto_host == "" ? {} : merge(
    { INGEST_AUTO_HOST = var.ingest_auto_host, INGEST_AUTO_RTMPS_PORT = tostring(var.ingest_auto_rtmps_port) },
    var.ingest_auto_srt_port == null ? {} : { INGEST_AUTO_SRT_PORT = tostring(var.ingest_auto_srt_port) },
  )

  engine_edge_env = merge(
    {
      EDGE_REALIP_FROM = local.vpc_cidr
      # The CMS-IP allow-list (audit B3-5; prod: the site box). Behind the ALB (REALIP_MODE=alb) the edge's realip
      # walks X-Forwarded-For right to left past EDGE_REALIP_FROM, so these are matched against the address the ALB
      # appended — the caller's own. _2 = _1 when only one is given (the sidecar's default too).
      EDGE_ALLOW_CIDR   = var.cms_source_cidrs[0]
      EDGE_ALLOW_CIDR_2 = length(var.cms_source_cidrs) > 1 ? var.cms_source_cidrs[1] : var.cms_source_cidrs[0]
    },
    local.default_engine_edge_env,
    var.engine_edge_env,
  )

  fm_env = merge(
    {
      POSTGRES_HOST    = local.app_db["fm"].host
      POSTGRES_PORT    = tostring(local.app_db["fm"].port)
      POSTGRES_USER    = lookup(merge(local.default_fm_env, var.fm_env), "POSTGRES_APP_USER", "filemanager_app")
      S3_ASSETS_BUCKET = var.fm_assets_bucket
      S3_CREATE_BUCKET = "0" # the bucket exists; its CORS is configured outside the app (S3_MANAGE_CORS=0)
      S3_MANAGE_CORS   = "0"
      TRUSTED_PROXIES  = local.vpc_cidr # the ALB nodes
    },
    local.default_fm_env,
    # 1.1.8 P7: absent (not "") while the variable is null — an empty value stops the FM's boot.
    var.fm_bootstrap_admin_email == null ? {} : { BOOTSTRAP_ADMIN_EMAIL = var.fm_bootstrap_admin_email },
    var.fm_env,
  )

  # The plain env maps a running container carries (for the __SET_ME__ check).
  env_in_use = merge(
    { for k, v in local.cms_server_env : "cms-server.${k}" => v },
    { for k, v in local.cms_nginx_env : "cms-nginx.${k}" => v },
    { for k, v in local.engine_env : "engine.${k}" => v },
    var.engine_edge_sidecar ? { for k, v in local.engine_edge_env : "engine-edge.${k}" => v } : {},
    { for k, v in local.fm_env : "fm.${k}" => v },
  )
  unset_env = sort([for k, v in local.env_in_use : k if v == "__SET_ME__"])
}

# =================================================================================================================
# Preflight: the plan stops here, naming what is missing, before any task definition could point at nothing.
# =================================================================================================================

resource "terraform_data" "preflight" {
  input = {
    images = local.image
  }

  lifecycle {
    precondition {
      condition     = length(local.missing_images) == 0
      error_message = "No image tag/digest for: ${join(", ", local.missing_images)}. Release them (envs/prod2/releases/<repo>.json via tools/gkoi-release) or pass var.images = { <name> = \"<tag>|sha256:…\" }."
    }
    precondition {
      condition     = length(local.missing_repos) == 0
      error_message = "No ECR repository in the registry stack for: ${join(", ", local.missing_repos)}. Add it to registry's build_projects (engine-edge → mikaido) and apply registry first."
    }
    precondition {
      condition     = length(local.unknown_secret_refs) == 0
      error_message = "Container secrets reference entries not in var.secrets: ${join(", ", local.unknown_secret_refs)}."
    }
    precondition {
      condition     = !var.rehearsal || local.rehearsal_bucket != null
      error_message = "rehearsal = true needs the data stack's scratch bucket (output rehearsal_vods_bucket): apply data first."
    }
    precondition {
      condition     = !var.rehearsal || length(local.rehearsal_must_park) == 0
      error_message = "rehearsal = true runs the engine alone; these share the LIVE buckets and must stay in parked_services: ${join(", ", local.rehearsal_must_park)}."
    }
    precondition {
      condition     = var.rehearsal || local.vod_archive_bucket != null
      error_message = "The engine's VOD_ARCHIVE_BUCKET needs the data stack's archive bucket (output vod_archive_bucket): apply data first (1.1.8 P7)."
    }
    precondition {
      condition     = length(local.rehearsal_env_conflicts) == 0
      error_message = "rehearsal = true sets the engine's bucket and CDN itself; remove from var.engine_env: ${join(", ", local.rehearsal_env_conflicts)}."
    }
    precondition {
      condition     = length(local.unset_env) == 0
      error_message = "These environment values are still __SET_ME__: ${join(", ", local.unset_env)}. Set them in the *_env variables (values from the prod box's env; never commit a secret — secrets go in Secrets Manager)."
    }
    # The site's private calls (SPEC-INFRA-PRIVATE-SERVICE-CALLS-V1; envs/prod2/PRIVATE-SERVICE-CALLS-RUNBOOK.md).
    precondition {
      condition     = !(var.private_files_calls || var.private_engine_calls) || local.private_svc != null
      error_message = "private_files_calls / private_engine_calls need edge-alb's private listeners: edge-alb has no output private_services (apply edge-alb with create_private_service_listeners = true first)."
    }
    precondition {
      condition     = !var.private_engine_calls || var.engine_trust_private_callers
      error_message = "private_engine_calls needs engine_trust_private_callers = true, applied first: without it every proxied viewer reaches the engine as one CMS address and its per-address limits throttle everyone."
    }
    precondition {
      condition     = !var.engine_trust_private_callers || length(local.home_private_cidrs) > 0
      error_message = "engine_trust_private_callers needs network's output home_private_cidrs: apply network first."
    }
    # SPEC-PROD-NO-CROSSOVER-V1 B3: an app moves to its own Postgres only once its store and its task SG exist.
    precondition {
      condition     = alltrue([for p in local.products : contains(["shared", "own"], local.db_home[p])])
      error_message = "envs/prod2/db-home.json: cms, engine and fm must each be \"shared\" or \"own\"."
    }
    precondition {
      condition     = length(local.db_home_missing_store) == 0
      error_message = "db_home = \"own\" needs the data stack's product_db entry for: ${join(", ", local.db_home_missing_store)} (apply data with products.<app>.create = true first)."
    }
    precondition {
      condition     = length(local.db_home_missing_sg) == 0
      error_message = "db_home = \"own\" needs network's product_task_security_group_ids entry for: ${join(", ", local.db_home_missing_sg)} (apply network first): without it the task cannot reach its own instance."
    }
    # The site's three roles (SPEC-SITE-ROLES-V1 §6; docs/runbooks/SITE-ROLES-PROD-SWITCH.md).
    precondition {
      condition     = contains(["all", "frontend"], local.cms_frontend_role) && local.cms_worker_capacity.min >= 0 && local.cms_worker_capacity.max >= local.cms_worker_capacity.min && local.cms_size.cpu >= 256 && local.cms_size.memory >= 512
      error_message = "envs/prod2/site-roles.json (or the cms_* variables): frontend_role all | frontend, worker 0 <= min <= max, cms_size a Fargate size."
    }
    precondition {
      condition     = length(local.cms_split_missing) == 0
      error_message = "cms_split = true: ${join("; ", local.cms_split_missing)}."
    }
    precondition {
      condition     = length(local.cms_frontend_missing) == 0
      error_message = "cms_frontend_role = \"frontend\": ${join("; ", local.cms_frontend_missing)}."
    }
    precondition {
      condition     = length(local.bad_role_pins) == 0
      error_message = "releases/aisolver-www.json roles: these pins are not sha256 digests: ${join(", ", local.bad_role_pins)} (tools/gkoi-release writes them)."
    }
    precondition {
      condition     = length(local.role_pin_problems) == 0
      error_message = "releases/aisolver-www.json breaks the pin rule (compute main.tf \"THE PIN RULE\"): ${join("; ", local.role_pin_problems)}."
    }
    precondition {
      condition     = length(local.db_env_conflicts) == 0
      error_message = "db_home = \"own\" sets the DB host and port itself; remove from the env variables: ${join(", ", local.db_env_conflicts)}."
    }
  }
}

# =================================================================================================================
# Cluster
# =================================================================================================================

resource "aws_ecs_cluster" "this" {
  name = "gkoi-prod2"

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  configuration {
    execute_command_configuration {
      logging = "DEFAULT" # ECS Exec sessions: the session is logged through the task's awslogs config
    }
  }

  tags = { Name = "gkoi-prod2" }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name       = aws_ecs_cluster.this.name
  capacity_providers = ["FARGATE"]

  default_capacity_provider_strategy {
    capacity_provider = "FARGATE"
    weight            = 1
    base              = 0
  }
}

# =================================================================================================================
# Secrets (EMPTY: no aws_secretsmanager_secret_version — the orchestrator fills each value; none is in this state)
# =================================================================================================================

resource "aws_secretsmanager_secret" "app" {
  for_each                = local.secret_keys
  name                    = "gkoi/prod2/${each.value}"
  description             = "GKOI prod2 ${each.value} (an ECS secret). The value is put by the orchestrator, never by Terraform."
  recovery_window_in_days = var.secret_recovery_days
}

# =================================================================================================================
# Log groups the observability stack does not create (its /gkoi/prod2/ecs/<name> list predates the edge sidecar).
# =================================================================================================================

resource "aws_cloudwatch_log_group" "engine_edge" {
  name              = "/gkoi/prod2/ecs/engine-edge"
  retention_in_days = 30
}

# After P4 the CMS (and every ECS task) reaches engine.gkoi.com / files.gkoi.com from the home NAT: warn when the
# network stack's NAT addresses are not all in cms_source_cidrs (the edge would 403 the CMS).
check "cms_source_cidrs_cover_nat" {
  assert {
    condition     = alltrue([for ip in local.net.home_nat_public_ips : contains(var.cms_source_cidrs, "${ip}/32")])
    error_message = "cms_source_cidrs does not hold every home NAT address (network output home_nat_public_ips) as /32."
  }
}
