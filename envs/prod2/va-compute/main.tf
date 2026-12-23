# va-compute — the control plane's ECS services in us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B7), copied from
# envs/prod2/compute: the same services, task definitions, migrators, scaling limits and environment, at the same release
# pins. Reads va-network, va-edge-alb, va-data and registry state (all states are in us-west-2). NOT here: the cluster
# (va-network), the secrets (va-secrets), every log group but one (va-observability; apply it first).
#
# WHAT RUNS is envs/prod2/control-home.json's to say ("parking" below). Before the switch: nothing but `idle_boot`, never a
# worker. "edge-alb", "data" and "network" in the comments copied from compute mean this side's va-* stacks; "README" is
# envs/prod2/README.md.
#
# DURING THE SWITCH: no apply of va-compute between S8 and S15 unless control-home.json hold is already []. The services are
# started by tools/gkoi-home-services while `hold` still names them, so an apply would put them back to 0 / 0. The plan
# refuses that per product from its first start on (marker started.<product>; the workers do not count), and for every name
# in `hold` from the first box that rolls (S10, no return). The one exception is a repair in S8 or S9 (a bad environment
# value): an apply with `hold` = the three workers. The plan also refuses to start a service whose data is not final here
# ("the markers of the move" below).

# The markers of the move (JSON; written by tools/gkoi-move-db, gkoi-move-efs, gkoi-media-move and gkoi-home-services). Read
# only at home = use1. va-move's aws_ssm_parameter.state makes it ("{}") in wave 3, long before S0 commits use1. Missing or
# unreadable = the plan stops. DELETE this block, move_* and their three preconditions BEFORE va-move is destroyed (it takes
# the parameter with it).
data "aws_ssm_parameter" "move_state" {
  count = local.at_home ? 1 : 0
  name  = "/gkoi/prod2/move/state"
}

data "terraform_remote_state" "network" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "edge" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-edge-alb/terraform.tfstate"
    region = "us-west-2"
  }
}

data "terraform_remote_state" "data" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/va-data/terraform.tfstate"
    region = "us-west-2"
  }
}

# The OLD data stack still owns the buckets it made (the recordings archive, the rehearsal's scratch bucket). Nothing else
# is read from it.
data "terraform_remote_state" "data_usw2" {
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
  region = "us-east-1"
  net    = data.terraform_remote_state.network.outputs
  edge   = data.terraform_remote_state.edge.outputs
  data   = data.terraform_remote_state.data.outputs
  # registry names the us-west-2 repositories; ECR replicates each into the same name here.
  repos = { for k, url in data.terraform_remote_state.registry.outputs.repositories : k => replace(url, ".dkr.ecr.us-west-2.", ".dkr.ecr.${local.region}.") }

  # The site's source addresses as engine.gkoi.com / files.gkoi.com see them (audit 2026-11-11 B3-5): the home NAT, which
  # every ECS task leaves by. For the engine edge's EDGE_ALLOW_CIDR / _2 and the api's TRUSTED_PROXIES.
  cms_source_cidrs = [for ip in local.net.home_nat_public_ips : "${ip}/32"]

  subnets  = local.net.home_private_subnet_ids
  tasks_sg = [local.net.ecs_tasks_security_group_id]
  vpc_cidr = local.net.home_cidr
  tg       = local.edge.target_groups

  # --- each product's own task SG and Postgres (SPEC-PROD-NO-CROSSOVER-V1) --------------------------------------
  # network's per-product task SGs and data's per-product stores. Each app talks ONLY to its own instance (the old
  # shared gkoi-prod2-pg and the db_home switch were retired on 2026-12-18; docs/runbooks/RETIRE-OLD-SHARED-STORES.md).
  # Read with try so a missing entry reaches the preflight's message instead of an attribute error.
  products       = ["cms", "engine", "fm"]
  product_sg_ids = try(local.net.product_task_security_group_ids, {})
  product_db     = try(local.data.product_db, {})
  # Every task of an app (services, migrator, one-off run-task) carries [shared, its own product SG]. The shared tasks
  # SG stays: the CMS EFS still admits it (data efs_from_tasks); dropping it would roll every service (not this change).
  app_sgs = { for p in local.products : p => concat(local.tasks_sg, contains(keys(local.product_sg_ids), p) ? [local.product_sg_ids[p]] : []) }
  # The Postgres each app talks to: its own store. Without it the host is UNRESOLVED-… and the preflight stops the plan.
  app_db = { for p in local.products : p => (
    contains(keys(local.product_db), p) ? { host = local.product_db[p].endpoint, port = local.product_db[p].port } : { host = "UNRESOLVED-product-db-${p}", port = 5432 }
  ) }
  db_missing_store = sort([for p in local.products : p if !contains(keys(local.product_db), p)])
  db_missing_sg    = sort([for p in local.products : p if !contains(keys(local.product_sg_ids), p)])
  # The *_env variables are merged LAST: they must not carry an app's DB host or port (they would win).
  db_env_conflicts = sort(concat(
    [for k in ["DB_HOST", "DB_PORT"] : "cms_server_env.${k}" if contains(keys(var.cms_server_env), k)],
    [for k in ["POSTGRES_HOST", "POSTGRES_PORT"] : "engine_env.${k}" if contains(keys(var.engine_env), k)],
    [for k in ["POSTGRES_HOST", "POSTGRES_PORT"] : "fm_env.${k}" if contains(keys(var.fm_env), k)],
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
  # Before the switch the site gets NO address of a live service: both point at this side's internal ALB, whatever the
  # flags or var.cms_server_env say. APP_SERVICE_PUBLIC_URLS is only told to apps, never called; the site refuses to boot
  # on a plain-http entry or without one (aisolver-www packages/app-api/src/env.ts), hence https on the same host.
  idle_cms_urls = local.at_home || local.private_svc == null ? {} : {
    MIKAIDO_ENGINE_URL = local.private_svc.engine_url
    FILES_SERVICE_URL  = local.private_svc.files_url
    APP_SERVICE_PUBLIC_URLS = jsonencode({
      mikaido = replace(local.private_svc.engine_url, "http://", "https://")
      files   = replace(local.private_svc.files_url, "http://", "https://")
    })
  }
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

  # Every image a task here runs, as "<name>@<digest>" (or "<name>:<tag>" for a var.images tag): each is looked up in this
  # region (data aws_ecr_image.replica), so a release that has not replicated yet stops the plan. The worker has no nginx.
  # A missing image or a malformed pin is left to the preflight, which names it.
  replica_refs = toset([
    for i in concat(
      [for n, i in local.image : i if !contains(["cms-server", "cms-nginx"], n)],
      flatten([for r, m in local.cms_role_image : [for n, i in m : i if !(r == "worker" && n == "cms-nginx")]]),
    ) : element(split("/gkoi/", i), 1) if !startswith(i, "UNRESOLVED/") && can(regex("(:[A-Za-z0-9_][A-Za-z0-9_.-]*|@sha256:[0-9a-f]{64})$", i))
  ])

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
    contains(var.parked_services, "cms-worker") ? "cms-worker is parked: nothing would lead" : "", # parked by control-home.json: meant so
  ]) : []

  # --- secrets -----------------------------------------------------------------------------------------------
  secret_keys = toset(flatten([for app, names in merge(var.secrets, { for a, n in var.extra_secrets : a => concat(lookup(var.secrets, a, []), n) }) : [for n in names : "${app}/${n}"]]))

  secret_arn = { for k, s in data.aws_secretsmanager_secret.app : k => s.arn }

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

  # envs/prod2/control-home.json (the committed step), unless the variables are set (tests):
  #   home = usw2   every service is at 0 / 0 but the names in `idle_boot`, and never a worker: this side's database is empty
  #                 or a copy, and a worker would act on PROD from it. The roles cannot write to the buckets (iam.tf) and the
  #                 site gets no live address (idle_cms_urls).
  #   home = use1   the live environment and rights. The names in `hold` are still at 0 / 0; parked_services adds to them.
  control_switches = jsondecode(file("${path.module}/../control-home.json"))
  control_home     = var.control_home != null ? var.control_home : local.control_switches.home
  idle_boot        = var.idle_boot != null ? var.idle_boot : toset(local.control_switches.idle_boot)
  hold             = var.hold != null ? var.hold : toset(local.control_switches.hold)
  at_home          = local.control_home == "use1"
  is_parked = { for n in local.service_names : n => (
    contains(var.parked_services, n) || (local.at_home ? contains(local.hold, n) : !contains(local.idle_boot, n))
  ) }
  workers          = ["cms-worker", "engine-worker", "fm-worker"]
  idle_workers     = sort([for n in local.idle_boot : n if contains(local.workers, n)])
  unknown_switches = sort([for n in setunion(local.idle_boot, local.hold) : n if !contains(concat(local.service_names, ["stats-app", "statd"]), n)])

  # The markers of the move: what must be true before a service may run at home = use1; the marker rules of
  # `tools/gkoi-home-services start`. null = not one flat JSON object, or `boxes` is not a number.
  move_state = local.at_home ? try({ for k in keys(jsondecode(data.aws_ssm_parameter.move_state[0].insecure_value)) : k => tostring(jsondecode(data.aws_ssm_parameter.move_state[0].insecure_value)[k]) }, null) : {}
  move_boxes = try(tonumber(lookup(local.move_state, "boxes", "0")), null)
  move_needs = {
    cms           = { "db.cms" = "final", "efs.cms" = "final" }
    cms-api       = { "db.cms" = "final", "efs.cms" = "final" }
    cms-worker    = { "db.cms" = "final", "efs.cms" = "final" }
    engine-api    = { "db.engine" = "final" }
    engine-worker = { "db.engine" = "final", "boxes" = "5" }
    fm-api        = { "db.fm" = "final" }
    fm-worker     = { "db.fm" = "final" }
    fm-web        = { "db.fm" = "final" }
  }
  move_problems = !local.at_home ? [] : local.move_state == null || local.move_boxes == null ? ["the parameter is not one flat JSON object with a number in boxes"] : flatten([
    for n in local.service_names : [
      for k, want in local.move_needs[n] : "${n} needs ${k} = ${want}, it is ${coalesce(lookup(local.move_state, k, null), "not set")}" if lookup(local.move_state, k, null) != want
    ] if !local.is_parked[n] && (n != "fm-web" || var.fm_web_enabled)
  ])
  # started.<product> = when gkoi-home-services first had a service of it healthy here. From then on this stack may not put
  # an API-type service of that product at 0 / 0: product → its services that `hold` or parked_services would. The workers do
  # not count: they start at S12 only, and an apply that holds just them is how a bad environment is mended in S8 and S9.
  move_product = { cms = "cms", cms-api = "cms", cms-worker = "cms", engine-api = "engine", engine-worker = "engine", fm-api = "fm", fm-worker = "fm", fm-web = "fm" }
  move_parked_live = { for p in local.products : p => [
    for n in local.service_names : n if local.move_product[n] == p && !contains(local.workers, n) && local.is_parked[n] && (n != "fm-web" || var.fm_web_enabled)
  ] if try(local.move_state["started.${p}"], null) != null }
  move_reparked = [for p, names in local.move_parked_live : "the new side of ${p} is live since ${local.move_state["started.${p}"]}; remove it from hold first (held or parked: ${join(", ", names)})" if length(names) > 0]

  # Running beside the engine in rehearsal mode would put a live-bucket service next to a scratch-bucket engine.
  # cms-api / cms-worker only when they exist (cms_split).
  rehearsal_must_park = [for n in concat(["cms", "fm-api", "fm-worker", "fm-web"], local.cms_split ? ["cms-api", "cms-worker"] : []) : n if !local.is_parked[n]]
  # The OLD data stack's scratch bucket (null without it).
  rehearsal_bucket = try(data.terraform_remote_state.data_usw2.outputs.rehearsal_vods_bucket.name, null)
  # S3_BUCKET of the engine: the scratch bucket in rehearsal mode, else the live one.
  engine_bucket = var.rehearsal ? coalesce(local.rehearsal_bucket, "UNRESOLVED-rehearsal-bucket") : var.engine_vod_bucket
  # Rehearsal: no vod.gkoi.com (its origin is the LIVE bucket) — recording URLs are the scratch bucket's own, and the
  # engine never invalidates the live distribution. Merged over the defaults, under var.engine_env.
  rehearsal_engine_env = var.rehearsal ? { CDN_DOWNLOAD_BASE = "", CDN_DISTRIBUTION_ID = "" } : {}
  # var.engine_env is merged last: in rehearsal mode it must not bring a bucket or the CDN back.
  rehearsal_env_conflicts = var.rehearsal ? sort([for k in ["S3_BUCKET", "VOD_BUCKETS", "CDN_DOWNLOAD_BASE", "CDN_DISTRIBUTION_ID", "VOD_ARCHIVE_BUCKET"] : k if contains(keys(var.engine_env), k)]) : []

  # 1.1.8 P7 — the private archive of deleted recordings (the OLD data stack's vod-archive-bucket.tf: the bucket stays).
  # VOD_ARCHIVE_BUCKET on the api + worker (+ the migrator: one engine env) and the task roles' grants. Not in
  # rehearsal mode: the scratch engine archives state-only and its roles never reach the live archive.
  vod_archive_bucket = try(data.terraform_remote_state.data_usw2.outputs.vod_archive_bucket.name, null)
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
    local.idle_cms_urls,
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
        local.cms_source_cidrs,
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
      EDGE_ALLOW_CIDR   = local.cms_source_cidrs[0]
      EDGE_ALLOW_CIDR_2 = length(local.cms_source_cidrs) > 1 ? local.cms_source_cidrs[1] : local.cms_source_cidrs[0]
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
    # The move to us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3, section B).
    precondition {
      condition     = contains(["usw2", "use1"], local.control_home)
      error_message = "envs/prod2/control-home.json: home must be usw2 or use1 (got \"${local.control_home}\")."
    }
    precondition {
      condition     = length(local.idle_workers) == 0
      error_message = "envs/prod2/control-home.json: idle_boot names a worker (${join(", ", local.idle_workers)}). A worker here before the final copy deletes PROD's files and pays, publishes and ends streams from a database that is not PROD's. Never."
    }
    precondition {
      condition     = length(local.unknown_switches) == 0
      error_message = "envs/prod2/control-home.json: idle_boot / hold name no such service: ${join(", ", local.unknown_switches)} (a mistyped hold would START the service)."
    }
    precondition {
      condition     = length(local.move_problems) == 0
      error_message = "SSM /gkoi/prod2/move/state (us-east-1) does not allow these services to run: ${join("; ", local.move_problems)}. On a database or disk that is not the final copy a worker deletes PROD's live files. cms, cms-api and cms-worker need db.cms and efs.cms = final; fm-api and fm-worker db.fm = final; engine-api db.engine = final; engine-worker db.engine = final and boxes = 5. Until then keep them in control-home.json's hold."
    }
    precondition {
      condition     = !local.at_home || length(local.hold) == 0 || coalesce(local.move_boxes, 0) < 1
      error_message = "The switch is past the point of no return (marker boxes >= 1 in SSM /gkoi/prod2/move/state) and control-home.json still holds ${join(", ", local.hold)}: this apply would put the live services back to 0 / 0. No apply of va-compute between S8 and S15 unless control-home.json hold is already []."
    }
    precondition {
      condition     = length(local.move_reparked) == 0
      error_message = "${join("; ", local.move_reparked)}. This apply would put it back to 0 / 0 (markers started.* in SSM /gkoi/prod2/move/state, written by gkoi-home-services). Before the first box rolls hold may still name the three workers."
    }
    precondition {
      condition     = local.at_home || local.private_svc != null
      error_message = "Before the switch the site's engine and file-server addresses are va-edge-alb's private listeners: it has no output private_services (apply it with create_private_service_listeners = true). Without them the site would get the LIVE addresses."
    }
    precondition {
      condition     = length(local.site_role_problems) == 0
      error_message = "SERVER_ROLE of the site's containers: ${join("; ", local.site_role_problems)}. Unset or `all` is a second worker: envs/prod2/site-roles.json needs split = true and frontend_role = \"frontend\"."
    }
    precondition {
      condition     = length(local.cms_source_cidrs) >= 1 && length(local.cms_source_cidrs) <= 2
      error_message = "va-network has ${length(local.cms_source_cidrs)} NAT addresses; the engine edge's allow-list takes one or two."
    }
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
    # SPEC-PROD-NO-CROSSOVER-V1: every app runs on its own Postgres, reached through its own task SG.
    precondition {
      condition     = length(local.db_missing_store) == 0
      error_message = "each app's own Postgres is missing from the data stack's product_db for: ${join(", ", local.db_missing_store)}."
    }
    precondition {
      condition     = length(local.db_missing_sg) == 0
      error_message = "network's product_task_security_group_ids has no entry for: ${join(", ", local.db_missing_sg)}: without it the task cannot reach its own instance."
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
      error_message = "the DB host and port come from each app's own store; remove from the env variables: ${join(", ", local.db_env_conflicts)}."
    }
  }
}

# =================================================================================================================
# The images in this region's ECR: the plan stops on one that is not here
# =================================================================================================================

data "aws_ecr_image" "replica" {
  for_each        = local.replica_refs
  repository_name = "gkoi/${split(strcontains(each.value, "@") ? "@" : ":", each.value)[0]}"
  image_digest    = strcontains(each.value, "@") ? split("@", each.value)[1] : null
  image_tag       = strcontains(each.value, "@") ? null : split(":", each.value)[1]
}

# =================================================================================================================
# Secrets: va-secrets makes them; only name and ARN are read here, never a value
# =================================================================================================================

data "aws_secretsmanager_secret" "app" {
  for_each = local.secret_keys
  name     = "gkoi/prod2/${each.value}"
}

# =================================================================================================================
# Log groups the observability stack does not create (its /gkoi/prod2/ecs/<name> list predates the edge sidecar).
# =================================================================================================================

resource "aws_cloudwatch_log_group" "engine_edge" {
  name              = "/gkoi/prod2/ecs/engine-edge"
  retention_in_days = 30
}
