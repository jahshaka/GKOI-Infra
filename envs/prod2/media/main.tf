# Stage P5 — media: the GKOI media boxes on EC2, one ASG (min/max 1; up to max_boxes) per enabled region of var.media_regions, each
# REGISTERING its pools with the engine (SPEC-ENGINE-DYNAMIC-REGIONS-V1 C1: MEDIA_BOX_INSTANCES, no static list), plus
# the private path to the engine api (internal-alb.tf) and the box's Valkey rule. README.md has the order, the
# rehearsal, the window and the rollback.

module "regions" {
  source = "../../../modules/regions"
}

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

data "terraform_remote_state" "observability" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/observability/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  net  = data.terraform_remote_state.network.outputs
  data = data.terraform_remote_state.data.outputs
  obs  = data.terraform_remote_state.observability.outputs
  # edge-alb's internal ALB (the media boxes' path to the engine api's /internal/**); null until edge-alb has it
  engine_internal = try(data.terraform_remote_state.edge.outputs.engine_internal, null)
  home_key        = module.regions.home_key

  # Enabled = asked for here AND the region is enabled in the catalogue (its VPC exists).
  enabled = { for k, v in var.media_regions : k => v if v.enabled && contains(keys(module.regions.enabled), k) }

  # ---- the engine release (gkoi-release wrote it; the boxes pull the same digests the release recorded) ----------
  release = jsondecode(file("${path.module}/../releases/mikaido.json"))
  image_ref = {
    for n in ["media-agent", "mediamtx"] : n => lookup(var.images, n, try(local.release.images[n].digest, ""))
  }
  missing_images = [for n, v in local.image_ref : n if v == ""]
  engine_source = {
    tag    = local.release.tag
    commit = local.release.commit
    s3_uri = "s3://${var.bundle_bucket}/mikaido/${local.release.tag}/source.zip"
    sha256 = local.release.source_sha256
  }

  # ---- the box bundle: every file of box/ except the user-data template, at STABLE keys (a change is an in-place
  # update, never a delete — tools/tf-run.sh refuses deletes without ALLOW_DESTROY); the config carries each file's
  # sha256 and the box refuses a file that does not match it.
  bundle_files  = sort([for f in fileset("${path.module}/box", "*") : f if !endswith(f, ".tftpl")])
  bundle_sha    = { for f in local.bundle_files : f => filesha256("${path.module}/box/${f}") }
  bundle_hash   = substr(sha256(join("\n", [for f in local.bundle_files : "${f} ${local.bundle_sha[f]}"])), 0, 16)
  bundle_prefix = "${var.bundle_prefix}/"

  # ---- the rehearsal switch (envs/prod2/rehearsal/README.md) ------------------------------------------------------
  # The data stack's scratch bucket (null until data is applied with it). Rehearsal: every box records there, its role
  # reaches ONLY it (the live gkoi-beta-vods is neither configured nor writable), and the home NAT's addresses may
  # reach each origin's 443 (the rehearsal driver runs in an ECS task and leaves by the NAT).
  rehearsal_bucket  = try(local.data.rehearsal_vods_bucket.name, null)
  recordings_bucket = var.rehearsal ? coalesce(local.rehearsal_bucket, "UNRESOLVED-rehearsal-bucket") : var.recordings_bucket
  extra_vod_buckets = var.rehearsal ? [] : var.extra_vod_buckets
  rehearsal_origin  = var.rehearsal ? [for ip in try(local.net.home_nat_public_ips, []) : "${ip}/32"] : []
  rehearsal_on_live = var.rehearsal ? [for k, v in local.enabled : k if v.serve_live_names || v.manage_live_records] : []
  origin_ingress    = { for k, v in local.enabled : k => distinct(concat(v.origin_ingress_cidrs, local.rehearsal_origin)) }

  # ---- the engine's private api address -------------------------------------------------------------------------
  portal_internal_url = var.engine_internal_url_override != "" ? var.engine_internal_url_override : try(local.engine_internal.url, "")

  # ---- the media origin's nginx: our ECR mirror (gkoi/ci-nginx, replicated) by the digest each region's replica has
  origin_image = {
    for k, v in local.enabled : k => var.media_origin_image_override != "" ? var.media_origin_image_override : (
      "${var.account_id}.dkr.ecr.${module.regions.all[k].region}.amazonaws.com/${var.media_origin_ecr_repo}@${local.origin_digest[k]}"
    )
  }
  origin_digest = merge(
    length(data.aws_ecr_image.origin_usw2) > 0 ? { usw2 = data.aws_ecr_image.origin_usw2[0].image_digest } : {},
    length(data.aws_ecr_image.origin_euc1) > 0 ? { euc1 = data.aws_ecr_image.origin_euc1[0].image_digest } : {},
    length(data.aws_ecr_image.origin_use1) > 0 ? { use1 = data.aws_ecr_image.origin_use1[0].image_digest } : {},
    length(data.aws_ecr_image.origin_apne1) > 0 ? { apne1 = data.aws_ecr_image.origin_apne1[0].image_digest } : {},
    length(data.aws_ecr_image.origin_apse1) > 0 ? { apse1 = data.aws_ecr_image.origin_apse1[0].image_digest } : {},
  )

  agent_env = merge({
    APP_ENV                   = "production"
    LOG_LEVEL                 = "info"
    ENGINE_HOME_REGION        = var.engine_home_region
    MK_POOL_API_USER          = "mkpool" # = prod's (compute env-defaults MK_POOL_API_USER)
    MK_POOL_REQUIRE_AUTH      = "1"
    MK_RECORDINGS_DISK_CAP_MB = "2048" # = the live box
    # G4/G6: every call to the api reuses its connection (Frankfurt paid a new TCP handshake per 5-s call: 290 vs 148 ms).
    # Below the internal ALB's 60 s idle timeout, as the api's own HTTP_KEEPALIVE_MS (55000).
    HTTP_KEEPALIVE_MS    = "55000"
    S3_ENDPOINT_INTERNAL = "https://s3.${var.recordings_bucket_region}.amazonaws.com"
    S3_ENDPOINT_PUBLIC   = "https://s3.${var.recordings_bucket_region}.amazonaws.com"
    S3_REGION            = var.recordings_bucket_region
    S3_BUCKET            = local.recordings_bucket
    # S3_ACCESS_KEY / S3_SECRET_KEY deliberately absent: the AWS SDK's default chain = the instance role (D3).
  }, length(local.extra_vod_buckets) > 0 ? { VOD_BUCKETS = jsonencode([for b in local.extra_vod_buckets : { bucket = b }]) } : {}, local.ingest_agent_env, var.agent_env)

  # ---- SPEC-ONE-INGEST-ADDRESS-V1 (1.1.8; variables.tf "ingest_*") — every map below is EMPTY at the defaults ---------
  ingest_auto_on = var.ingest_auto_host != ""
  ingest_agent_env = merge(
    local.ingest_auto_on ? {
      INGEST_AUTO_HOST        = var.ingest_auto_host # the accepting check reads pool 0's served certificate for it
      INGEST_ACCEPTING_METRIC = "1"                  # one log line a minute → the module's metric filters
    } : {},
    var.ingest_geoip_country_file != "" ? { GEOIP_COUNTRY_FILE = var.ingest_geoip_country_file } : {},
  )
  # The live stream name each region's box takes when it serves its live names: its regional name if one is given
  # (Oregon: stream-usw2), else live_stream_host (today).
  stream_host_live = { for k, v in local.enabled : k => lookup(var.ingest_regional_stream_hosts, k, v.live_stream_host) }
  # A renamed region keeps the OLD name's plain A record (still managed, prevent_destroy) until the latency set replaces
  # it: dropping it from the map earlier would stop the plan.
  old_live_record = {
    for k, v in local.enabled : k => (local.stream_host_live[k] != v.live_stream_host && !var.ingest_auto_latency_records ? [v.live_stream_host] : [])
  }
  # Regions whose live stream name IS the automatic name (a latency set cannot share the name with a plain record).
  auto_name_clash = [for k, v in local.enabled : k if local.ingest_auto_on && local.stream_host_live[k] == var.ingest_auto_host]

  # ---- per-region config (the SSM parameter's body; the module adds the EIP + ASG facts) ------------------------
  config = {
    for k, v in local.enabled : k => merge({
      v                   = 1
      key                 = k
      region              = module.regions.all[k].region
      home_region         = var.engine_home_region
      label               = v.label
      stream_host         = v.serve_live_names ? local.stream_host_live[k] : v.rehearsal_stream_host
      origin_host         = v.serve_live_names ? v.live_origin_host : v.rehearsal_origin_host
      cert_hosts          = distinct([v.rehearsal_stream_host, v.rehearsal_origin_host, local.stream_host_live[k], v.live_origin_host])
      pool_count          = v.pool_count
      portal_internal_url = local.portal_internal_url
      live_origin_base    = var.live_origin_base
      ecr_registry        = "${var.account_id}.dkr.ecr.${module.regions.all[k].region}.amazonaws.com"
      images = {
        media-agent  = "${var.account_id}.dkr.ecr.${module.regions.all[k].region}.amazonaws.com/gkoi/media-agent${startswith(local.image_ref["media-agent"], "sha256:") ? "@" : ":"}${local.image_ref["media-agent"]}"
        mediamtx     = "${var.account_id}.dkr.ecr.${module.regions.all[k].region}.amazonaws.com/gkoi/mediamtx${startswith(local.image_ref["mediamtx"], "sha256:") ? "@" : ":"}${local.image_ref["mediamtx"]}"
        media-origin = local.origin_image[k]
      }
      engine_source = local.engine_source
      bundle = {
        bucket = var.bundle_bucket
        region = "us-west-2"
        prefix = local.bundle_prefix
        files  = local.bundle_sha
        # a reference, so the config (and through it the ASG) waits for the uploads — no module-level depends_on,
        # which would defer the module's data sources and re-version the launch template on every apply
        uploaded = length([for o in aws_s3_object.bundle : o.key])
      }
      secrets_region = "us-west-2"
      secrets = merge(
        { for n, s in var.engine_secrets : n => data.aws_secretsmanager_secret.engine[n].arn },
        { MEDIA_ORIGIN_VERIFY_SECRET = data.aws_secretsmanager_secret.origin_verify[k].arn },
      )
      origin_verify_json_key      = var.origin_verify_secret_json_key
      agent_env                   = local.agent_env
      origin_max_conns_per_viewer = var.origin_max_conns_per_viewer
      acme                        = { email = var.acme_email, staging = var.acme_staging }
      cw                          = { namespace = "GKOI/Media", log_prefix = "/gkoi/prod2/media/${k}" }
      drain_max_minutes           = var.drain_max_minutes
      udp_buffer_bytes            = var.udp_buffer_bytes
      },
      # 1.1.8 keys — ABSENT at the defaults (the box then behaves exactly as before; media-bootstrap.sh reads them with //):
      # cert_sans: lineage (the served stream host) → the extra names its certificate must carry (the automatic name);
      # srt: the pools publish :8890/udp at (i+1)8890 and register publicSrtPort.
      local.ingest_auto_on ? { cert_sans = { (v.serve_live_names ? local.stream_host_live[k] : v.rehearsal_stream_host) = [var.ingest_auto_host] } } : {},
      var.ingest_srt ? { srt = true } : {},
      # the optional per-flow fq maxrate (variables.tf) — absent at the default 0 (fq + BBR pacing only)
      var.fq_flow_maxrate_mbit > 0 ? { fq_flow_maxrate_mbit = var.fq_flow_maxrate_mbit } : {},
      # (max_boxes > 1: the module adds `slots` + `cert_cache`; media_probe_port: `probe_port` — absent at the defaults)
    )
  }

  user_data = {
    for k, v in local.enabled : k => templatefile("${path.module}/box/user-data.sh.tftpl", {
      region       = module.regions.all[k].region
      config_param = "/gkoi/prod2/media/${k}/config"
    })
  }

  # ---- SPEC-MEDIA-MULTI-SERVER-V1 (media_regions.*.max_boxes / weighted_dns) — EMPTY at max_boxes = 1 ------------------
  # Slot k's static name: stream-<key>-<k>.gkoi.com (a DNS-01 name too: it is on the slot's certificate lineage).
  slot_hosts = { for k, v in local.enabled : k => v.max_boxes > 1 ? [for i in range(1, v.max_boxes + 1) : "stream-${k}-${i}.gkoi.com"] : [] }
  # weighted_dns: the region's live stream + origin names leave the plain live records and become weighted per slot.
  weighted_records = { for k, v in local.enabled : k => v.max_boxes > 1 && v.weighted_dns ? distinct([local.stream_host_live[k], v.live_origin_host]) : [] }

  rehearsal_records = { for k, v in local.enabled : k => [v.rehearsal_stream_host, v.rehearsal_origin_host] }
  live_records = { for k, v in local.enabled : k => v.manage_live_records ? [
    for n in distinct(concat([local.stream_host_live[k], v.live_origin_host], local.old_live_record[k])) : n if !contains(local.weighted_records[k], n)
  ] : [] }
  # The DNS-01 scope (IAM) = every certificate name: the cert hosts, the old live stream name of a renamed region (its
  # lineage still renews on the box) and the automatic name (a SAN of the stream lineage). At the defaults = cert_hosts.
  acme_names = { for k, v in local.enabled : k => distinct(concat(local.config[k].cert_hosts, [v.live_stream_host], local.ingest_auto_on ? [var.ingest_auto_host] : [], local.slot_hosts[k])) }

  secret_arns = {
    for k, v in local.enabled : k => concat(
      [for n, s in var.engine_secrets : data.aws_secretsmanager_secret.engine[n].arn],
      [data.aws_secretsmanager_secret.origin_verify[k].arn],
    )
  }

  bundle_object_arns = [
    "arn:aws:s3:::${var.bundle_bucket}/${var.bundle_prefix}/*",
    "arn:aws:s3:::${var.bundle_bucket}/mikaido/*/source.zip",
  ]
  recordings_buckets = distinct(concat([local.recordings_bucket], local.extra_vod_buckets))
  ecr_repositories   = distinct(["gkoi/media-agent", "gkoi/mediamtx", var.media_origin_ecr_repo])
}

# The plan stops here, naming what is missing, before anything is created (a failed precondition fails the plan).
resource "terraform_data" "preflight" {
  input = local.bundle_hash
  lifecycle {
    precondition {
      condition     = length(local.missing_images) == 0
      error_message = "No image digest for: ${join(", ", local.missing_images)} (releases/mikaido.json or var.images)."
    }
    precondition {
      condition     = can(regex("^[0-9a-f]{64}$", local.engine_source.sha256)) && local.engine_source.tag != ""
      error_message = "releases/mikaido.json has no tag / source_sha256: the boxes fetch the engine's config files from that release's source.zip."
    }
    precondition {
      condition     = local.portal_internal_url != ""
      error_message = "No PORTAL_INTERNAL_URL: apply edge-alb (its engine_internal output — the internal ALB) first, or set engine_internal_url_override."
    }
    precondition {
      condition     = !var.rehearsal || local.rehearsal_bucket != null
      error_message = "rehearsal = true needs the data stack's scratch bucket (output rehearsal_vods_bucket): apply data first."
    }
    precondition {
      condition     = length(local.rehearsal_on_live) == 0
      error_message = "rehearsal = true with live names (serve_live_names / manage_live_records) on: ${join(", ", local.rehearsal_on_live)} — live recordings would land in the 3-day scratch bucket. Turn rehearsal off first."
    }
    precondition {
      condition     = !var.rehearsal || length(setintersection(keys(var.agent_env), ["S3_BUCKET", "VOD_BUCKETS", "S3_REGION"])) == 0
      error_message = "rehearsal = true sets the agents' bucket itself; remove S3_BUCKET / VOD_BUCKETS / S3_REGION from var.agent_env."
    }
    precondition {
      condition     = !var.ingest_auto_latency_records || local.ingest_auto_on
      error_message = "ingest_auto_latency_records = true needs ingest_auto_host (the name of the latency set and its health checks)."
    }
    precondition {
      condition     = !var.ingest_auto_latency_records || length(local.auto_name_clash) == 0
      error_message = "ingest_auto_latency_records = true while ${join(", ", local.auto_name_clash)} still serves ${var.ingest_auto_host} as its live stream name: give it its regional name first (ingest_regional_stream_hosts)."
    }
    precondition {
      condition     = length(local.enabled) == length({ for k, v in var.media_regions : k => v if v.enabled })
      error_message = "A media region is enabled here but paused in modules/regions (no VPC): ${join(", ", [for k, v in var.media_regions : k if v.enabled && !contains(keys(module.regions.enabled), k)])}."
    }
  }
}

# --- the media origin's image in each box region's ECR (a missing push / replica stops the plan here) -----------

data "aws_ecr_image" "origin_usw2" {
  count           = var.media_origin_image_override == "" && contains(keys(local.enabled), "usw2") ? 1 : 0
  repository_name = var.media_origin_ecr_repo
  image_tag       = var.media_origin_image_tag
}

data "aws_ecr_image" "origin_euc1" {
  count           = var.media_origin_image_override == "" && contains(keys(local.enabled), "euc1") ? 1 : 0
  provider        = aws.euc1
  repository_name = var.media_origin_ecr_repo
  image_tag       = var.media_origin_image_tag
}

data "aws_ecr_image" "origin_use1" {
  count           = var.media_origin_image_override == "" && contains(keys(local.enabled), "use1") ? 1 : 0
  provider        = aws.use1
  repository_name = var.media_origin_ecr_repo
  image_tag       = var.media_origin_image_tag
}

data "aws_ecr_image" "origin_apne1" {
  count           = var.media_origin_image_override == "" && contains(keys(local.enabled), "apne1") ? 1 : 0
  provider        = aws.apne1
  repository_name = var.media_origin_ecr_repo
  image_tag       = var.media_origin_image_tag
}

data "aws_ecr_image" "origin_apse1" {
  count           = var.media_origin_image_override == "" && contains(keys(local.enabled), "apse1") ? 1 : 0
  provider        = aws.apse1
  repository_name = var.media_origin_ecr_repo
  image_tag       = var.media_origin_image_tag
}

# --- the secrets (EXISTING, us-west-2 — read by ARN; values never enter this state) -----------------------------

data "aws_secretsmanager_secret" "engine" {
  for_each = var.engine_secrets
  name     = each.value
}

data "aws_secretsmanager_secret" "origin_verify" {
  for_each = local.enabled
  name     = each.value.origin_verify_secret
}

# --- the box bundle (box/*: the bootstrap, roll, hooks) in the release bucket ------------------------------------

resource "aws_s3_object" "bundle" {
  for_each     = toset(local.bundle_files)
  bucket       = var.bundle_bucket
  key          = "${local.bundle_prefix}${each.value}"
  source       = "${path.module}/box/${each.value}"
  etag         = filemd5("${path.module}/box/${each.value}")
  content_type = "text/plain"
}

# --- one box per enabled region ------------------------------------------------------------------------------------

module "box_usw2" {
  source = "../../../modules/media-box"
  count  = contains(keys(local.enabled), "usw2") ? 1 : 0

  key                         = "usw2"
  region                      = module.regions.all.usw2.region
  account_id                  = var.account_id
  is_home                     = local.home_key == "usw2"
  vpc_id                      = local.net.regions.usw2.vpc_id
  public_subnet_ids           = local.net.regions.usw2.public_subnet_ids
  home_cidr                   = local.net.home_cidr
  ecs_tasks_security_group_id = local.net.ecs_tasks_security_group_id
  instance_type               = coalesce(local.enabled.usw2.instance_type, var.default_instance_type)
  root_volume_gib             = local.enabled.usw2.root_volume_gib
  ami_ssm_parameter           = var.ami_ssm_parameter
  min_size                    = local.enabled.usw2.min_size
  max_size                    = local.enabled.usw2.max_size
  desired_capacity            = local.enabled.usw2.desired_capacity
  pool_count                  = local.enabled.usw2.pool_count
  origin_ingress_cidrs        = local.origin_ingress.usw2
  origin_open_to_world        = local.enabled.usw2.origin_open_to_world
  rehearsal_records           = local.rehearsal_records.usw2
  live_records                = local.live_records.usw2
  zone_id                     = var.zone_id
  acme_names                  = local.acme_names.usw2
  secret_arns                 = local.secret_arns.usw2
  recordings_buckets          = local.recordings_buckets
  bundle_object_arns          = local.bundle_object_arns
  ecr_repositories            = local.ecr_repositories
  alarm_topic_arn             = try(local.obs.alerts_topic_arns.usw2, null)
  lifecycle_heartbeat_seconds = var.lifecycle_heartbeat_seconds
  config                      = local.config.usw2
  user_data                   = local.user_data.usw2
  srt_enabled                 = var.ingest_srt
  auto_host                   = var.ingest_auto_host
  auto_latency_record         = var.ingest_auto_latency_records
  log_prefix                  = local.config.usw2.cw.log_prefix
  cert_renewal_alarm          = var.cert_renewal_alarms
  max_boxes                   = local.enabled.usw2.max_boxes
  slot_hosts                  = local.slot_hosts.usw2
  weighted_dns                = local.enabled.usw2.weighted_dns
  weighted_records            = local.weighted_records.usw2
  auto_alias_name             = local.stream_host_live.usw2
  probe_port                  = var.media_probe_port
  stream_cost                 = local.enabled.usw2.stream_cost
  box_base                    = local.enabled.usw2.box_base
  scale_in_minutes            = local.enabled.usw2.scale_in_minutes
  scale_in_cooldown           = local.enabled.usw2.scale_in_cooldown
  warm_pool                   = local.enabled.usw2.warm_pool
}

module "box_euc1" {
  source    = "../../../modules/media-box"
  count     = contains(keys(local.enabled), "euc1") ? 1 : 0
  providers = { aws = aws.euc1 }

  key                         = "euc1"
  region                      = module.regions.all.euc1.region
  account_id                  = var.account_id
  is_home                     = false
  vpc_id                      = local.net.regions.euc1.vpc_id
  public_subnet_ids           = local.net.regions.euc1.public_subnet_ids
  home_cidr                   = local.net.home_cidr
  instance_type               = coalesce(local.enabled.euc1.instance_type, var.default_instance_type)
  root_volume_gib             = local.enabled.euc1.root_volume_gib
  ami_ssm_parameter           = var.ami_ssm_parameter
  min_size                    = local.enabled.euc1.min_size
  max_size                    = local.enabled.euc1.max_size
  desired_capacity            = local.enabled.euc1.desired_capacity
  pool_count                  = local.enabled.euc1.pool_count
  origin_ingress_cidrs        = local.origin_ingress.euc1
  origin_open_to_world        = local.enabled.euc1.origin_open_to_world
  rehearsal_records           = local.rehearsal_records.euc1
  live_records                = local.live_records.euc1
  zone_id                     = var.zone_id
  acme_names                  = local.acme_names.euc1
  secret_arns                 = local.secret_arns.euc1
  recordings_buckets          = local.recordings_buckets
  bundle_object_arns          = local.bundle_object_arns
  ecr_repositories            = local.ecr_repositories
  alarm_topic_arn             = try(local.obs.alerts_topic_arns.euc1, null)
  lifecycle_heartbeat_seconds = var.lifecycle_heartbeat_seconds
  config                      = local.config.euc1
  user_data                   = local.user_data.euc1
  srt_enabled                 = var.ingest_srt
  auto_host                   = var.ingest_auto_host
  auto_latency_record         = var.ingest_auto_latency_records
  log_prefix                  = local.config.euc1.cw.log_prefix
  cert_renewal_alarm          = var.cert_renewal_alarms
  max_boxes                   = local.enabled.euc1.max_boxes
  slot_hosts                  = local.slot_hosts.euc1
  weighted_dns                = local.enabled.euc1.weighted_dns
  weighted_records            = local.weighted_records.euc1
  auto_alias_name             = local.stream_host_live.euc1
  probe_port                  = var.media_probe_port
  stream_cost                 = local.enabled.euc1.stream_cost
  box_base                    = local.enabled.euc1.box_base
  scale_in_minutes            = local.enabled.euc1.scale_in_minutes
  scale_in_cooldown           = local.enabled.euc1.scale_in_cooldown
  warm_pool                   = local.enabled.euc1.warm_pool
}

module "box_use1" {
  source    = "../../../modules/media-box"
  count     = contains(keys(local.enabled), "use1") ? 1 : 0
  providers = { aws = aws.use1 }

  key                         = "use1"
  region                      = module.regions.all.use1.region
  account_id                  = var.account_id
  is_home                     = false
  vpc_id                      = local.net.regions.use1.vpc_id
  public_subnet_ids           = local.net.regions.use1.public_subnet_ids
  home_cidr                   = local.net.home_cidr
  instance_type               = coalesce(local.enabled.use1.instance_type, var.default_instance_type)
  root_volume_gib             = local.enabled.use1.root_volume_gib
  ami_ssm_parameter           = var.ami_ssm_parameter
  min_size                    = local.enabled.use1.min_size
  max_size                    = local.enabled.use1.max_size
  desired_capacity            = local.enabled.use1.desired_capacity
  pool_count                  = local.enabled.use1.pool_count
  origin_ingress_cidrs        = local.origin_ingress.use1
  origin_open_to_world        = local.enabled.use1.origin_open_to_world
  rehearsal_records           = local.rehearsal_records.use1
  live_records                = local.live_records.use1
  zone_id                     = var.zone_id
  acme_names                  = local.acme_names.use1
  secret_arns                 = local.secret_arns.use1
  recordings_buckets          = local.recordings_buckets
  bundle_object_arns          = local.bundle_object_arns
  ecr_repositories            = local.ecr_repositories
  alarm_topic_arn             = try(local.obs.alerts_topic_arns.use1, null)
  lifecycle_heartbeat_seconds = var.lifecycle_heartbeat_seconds
  config                      = local.config.use1
  user_data                   = local.user_data.use1
  srt_enabled                 = var.ingest_srt
  auto_host                   = var.ingest_auto_host
  auto_latency_record         = var.ingest_auto_latency_records
  log_prefix                  = local.config.use1.cw.log_prefix
  cert_renewal_alarm          = var.cert_renewal_alarms
  max_boxes                   = local.enabled.use1.max_boxes
  slot_hosts                  = local.slot_hosts.use1
  weighted_dns                = local.enabled.use1.weighted_dns
  weighted_records            = local.weighted_records.use1
  auto_alias_name             = local.stream_host_live.use1
  probe_port                  = var.media_probe_port
  stream_cost                 = local.enabled.use1.stream_cost
  box_base                    = local.enabled.use1.box_base
  scale_in_minutes            = local.enabled.use1.scale_in_minutes
  scale_in_cooldown           = local.enabled.use1.scale_in_cooldown
  warm_pool                   = local.enabled.use1.warm_pool
}

module "box_apne1" {
  source    = "../../../modules/media-box"
  count     = contains(keys(local.enabled), "apne1") ? 1 : 0
  providers = { aws = aws.apne1 }

  key                         = "apne1"
  region                      = module.regions.all.apne1.region
  account_id                  = var.account_id
  is_home                     = false
  vpc_id                      = local.net.regions.apne1.vpc_id
  public_subnet_ids           = local.net.regions.apne1.public_subnet_ids
  home_cidr                   = local.net.home_cidr
  instance_type               = coalesce(local.enabled.apne1.instance_type, var.default_instance_type)
  root_volume_gib             = local.enabled.apne1.root_volume_gib
  ami_ssm_parameter           = var.ami_ssm_parameter
  min_size                    = local.enabled.apne1.min_size
  max_size                    = local.enabled.apne1.max_size
  desired_capacity            = local.enabled.apne1.desired_capacity
  pool_count                  = local.enabled.apne1.pool_count
  origin_ingress_cidrs        = local.origin_ingress.apne1
  origin_open_to_world        = local.enabled.apne1.origin_open_to_world
  rehearsal_records           = local.rehearsal_records.apne1
  live_records                = local.live_records.apne1
  zone_id                     = var.zone_id
  acme_names                  = local.acme_names.apne1
  secret_arns                 = local.secret_arns.apne1
  recordings_buckets          = local.recordings_buckets
  bundle_object_arns          = local.bundle_object_arns
  ecr_repositories            = local.ecr_repositories
  alarm_topic_arn             = try(local.obs.alerts_topic_arns.apne1, null)
  lifecycle_heartbeat_seconds = var.lifecycle_heartbeat_seconds
  config                      = local.config.apne1
  user_data                   = local.user_data.apne1
  srt_enabled                 = var.ingest_srt
  auto_host                   = var.ingest_auto_host
  auto_latency_record         = var.ingest_auto_latency_records
  log_prefix                  = local.config.apne1.cw.log_prefix
  cert_renewal_alarm          = var.cert_renewal_alarms
  max_boxes                   = local.enabled.apne1.max_boxes
  slot_hosts                  = local.slot_hosts.apne1
  weighted_dns                = local.enabled.apne1.weighted_dns
  weighted_records            = local.weighted_records.apne1
  auto_alias_name             = local.stream_host_live.apne1
  probe_port                  = var.media_probe_port
  stream_cost                 = local.enabled.apne1.stream_cost
  box_base                    = local.enabled.apne1.box_base
  scale_in_minutes            = local.enabled.apne1.scale_in_minutes
  scale_in_cooldown           = local.enabled.apne1.scale_in_cooldown
  warm_pool                   = local.enabled.apne1.warm_pool
}

# Singapore (SPEC-MEDIA-SCALING-V1 §9) — defined, OFF (media_regions.apse1.enabled + modules/regions apse1.enabled).
# Key apse1 (names, box id); the engine's live-origin slug is aps1 (README "Adding Singapore (apse1)").
module "box_apse1" {
  source    = "../../../modules/media-box"
  count     = contains(keys(local.enabled), "apse1") ? 1 : 0
  providers = { aws = aws.apse1 }

  key                         = "apse1"
  region                      = module.regions.all.apse1.region
  account_id                  = var.account_id
  is_home                     = false
  vpc_id                      = local.net.regions.apse1.vpc_id
  public_subnet_ids           = local.net.regions.apse1.public_subnet_ids
  home_cidr                   = local.net.home_cidr
  instance_type               = coalesce(local.enabled.apse1.instance_type, var.default_instance_type)
  root_volume_gib             = local.enabled.apse1.root_volume_gib
  ami_ssm_parameter           = var.ami_ssm_parameter
  min_size                    = local.enabled.apse1.min_size
  max_size                    = local.enabled.apse1.max_size
  desired_capacity            = local.enabled.apse1.desired_capacity
  pool_count                  = local.enabled.apse1.pool_count
  origin_ingress_cidrs        = local.origin_ingress.apse1
  origin_open_to_world        = local.enabled.apse1.origin_open_to_world
  rehearsal_records           = local.rehearsal_records.apse1
  live_records                = local.live_records.apse1
  zone_id                     = var.zone_id
  acme_names                  = local.acme_names.apse1
  secret_arns                 = local.secret_arns.apse1
  recordings_buckets          = local.recordings_buckets
  bundle_object_arns          = local.bundle_object_arns
  ecr_repositories            = local.ecr_repositories
  alarm_topic_arn             = try(local.obs.alerts_topic_arns.apse1, null)
  lifecycle_heartbeat_seconds = var.lifecycle_heartbeat_seconds
  config                      = local.config.apse1
  user_data                   = local.user_data.apse1
  srt_enabled                 = var.ingest_srt
  auto_host                   = var.ingest_auto_host
  auto_latency_record         = var.ingest_auto_latency_records
  log_prefix                  = local.config.apse1.cw.log_prefix
  cert_renewal_alarm          = var.cert_renewal_alarms
  max_boxes                   = local.enabled.apse1.max_boxes
  slot_hosts                  = local.slot_hosts.apse1
  weighted_dns                = local.enabled.apse1.weighted_dns
  weighted_records            = local.weighted_records.apse1
  auto_alias_name             = local.stream_host_live.apse1
  probe_port                  = var.media_probe_port
  stream_cost                 = local.enabled.apse1.stream_cost
  box_base                    = local.enabled.apse1.box_base
  scale_in_minutes            = local.enabled.apse1.scale_in_minutes
  scale_in_cooldown           = local.enabled.apse1.scale_in_cooldown
  warm_pool                   = local.enabled.apse1.warm_pool
}

# --- Valkey (data stack) from the home box: a same-VPC SG reference. The spoke boxes come in through the data
# stack's valkey_peer_cidrs (default: network's edge_cidrs — cross-region peering cannot reference an SG). ---------

resource "aws_vpc_security_group_ingress_rule" "valkey_from_home_box" {
  count                        = length(module.box_usw2)
  security_group_id            = local.data.valkey_security_group_id
  description                  = "Valkey from the usw2 media box (the relay queues + the pool registry)"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = module.box_usw2[0].security_group_id
}

# --- SPEC-PROD-NO-CROSSOVER-V1 B7: the same rule on the ENGINE's own Valkey (data stack product_valkey.engine, B2),
# ADDITIVE: created only once the data stack holds that store, so with the defaults this plans nothing. The boxes keep
# reading gkoi/prod2/engine/REDIS_URL (the name does not change); the window points its value at the new store and rolls
# each box (roll.sh re-runs the env phase). The spokes come in through the engine store's peer CIDR rules (B2). The old
# rule above stays until B8, which deletes it and the try() below.
locals {
  product_valkey = try(local.data.product_valkey, {})
}

resource "aws_vpc_security_group_ingress_rule" "valkey_from_home_box_own" {
  count                        = contains(keys(local.product_valkey), "engine") ? length(module.box_usw2) : 0
  security_group_id            = local.product_valkey.engine.security_group_id
  description                  = "Engine own Valkey from the usw2 media box (the relay queues + the pool registry)"
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  referenced_security_group_id = module.box_usw2[0].security_group_id
}

# --- the usw2 box → edge-alb's internal ALB (same VPC: an SG reference; the spokes are admitted by CIDR there) -------

resource "aws_vpc_security_group_ingress_rule" "engine_internal_from_home_box" {
  count                        = length(module.box_usw2) > 0 && local.engine_internal != null ? 1 : 0
  security_group_id            = local.engine_internal.security_group_id
  description                  = "usw2 media box to engine internal ALB (3000)"
  ip_protocol                  = "tcp"
  from_port                    = 3000
  to_port                      = 3000
  referenced_security_group_id = module.box_usw2[0].security_group_id
}
