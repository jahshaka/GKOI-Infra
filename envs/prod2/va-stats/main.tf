# va-stats — the regional half of the statistics system in us-east-1 (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B9): statd (the
# receiver) + the stats app (the database writer + admin pages), copied from envs/prod2/stats/stack. The copy is flat:
# that stack's `stage` switch existed only for its first push of images.
#
# NOT here, by design:
#   envs/prod2/stats  the global half: CloudFront, its certificate, every DNS record, the origin lock's value, the ECR
#                     repositories (us-east-1 holds their replicas)
#   va-data           the stats Postgres and statd's buffer disk
#   va-secrets        the ten gkoi/prod2/stats/* secrets
#   va-edge-alb       both load balancers and the certificate (*.gkoi.com covers stats-origin + stats-admin)
#   va-move           the copy tool that makes the database and its role
#
# network.tf = the security groups; alb.tf = the target groups, the listener rules 500–509 and the internal :8860
# listener; iam.tf = the roles; services.tf = the two services and WHEN they run (envs/prod2/control-home.json).
#
# DURING THE SWITCH: tools/gkoi-home-services starts the services (S8) while `hold` still names them, so an apply would put
# them back to 0. From that start on (marker started.stats) the plan refuses it, and it never starts a service whose
# database or disk is not final here.

# The markers of the move (JSON; written by the tools/gkoi-move-* tools and gkoi-home-services), as va-compute reads them:
# only at home = use1; missing or unreadable = the plan stops. DELETE this block, the move_* locals and their two
# preconditions (outputs.tf) BEFORE va-move is destroyed: it takes the parameter with it.
data "aws_ssm_parameter" "move_state" {
  count = local.is_home ? 1 : 0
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

# The global half, read ONLY for the origin lock's value (its sensitive output origin_lock).
data "terraform_remote_state" "stats" {
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/stats/terraform.tfstate"
    region = "us-west-2"
  }
}

locals {
  region = "us-east-1"
  net    = data.terraform_remote_state.network.outputs
  edge   = data.terraform_remote_state.edge.outputs
  data   = data.terraform_remote_state.data.outputs

  # THE SWITCH: envs/prod2/control-home.json, unless the variables are set (tests).
  control_file = jsondecode(file("${path.module}/../control-home.json"))
  control_home = var.control_home != null ? var.control_home : local.control_file.home
  idle_boot    = var.control_idle_boot != null ? var.control_idle_boot : local.control_file.idle_boot
  hold         = var.control_hold != null ? var.control_hold : local.control_file.hold
  is_home      = local.control_home == "use1"

  origin_fqdn = "${var.origin_host}.${var.zone_name}"
  admin_fqdn  = "${var.admin_host}.${var.zone_name}"

  statd_port      = 8997 # matchd's push, the browser's /v1/collect, /healthz, /metrics
  statd_live_port = 8998 # GKOI Live's intake only (+ /healthz): its own listener and runtime since statd 0.5.0
  app_port        = 8860 # the app: /v1/ingest (statd only), the admin pages + API, /healthz, /readyz

  cluster_name = local.net.cluster_name
  cluster_arn  = local.net.cluster_arn
  subnets      = local.net.home_private_subnet_ids

  # The stats own Postgres (va-data's product_db.stats, created with no ingress rule).
  own_db    = local.data.product_db["stats"]
  own_db_sg = local.own_db.security_group_id

  # CloudFront sends ONE header value; both load balancers accept the same one.
  origin_lock = sensitive(data.terraform_remote_state.stats.outputs.origin_lock)

  ecr_host = "${var.account_id}.dkr.ecr.${local.region}.amazonaws.com"
  repo_arn = { for n in ["statd", "stats-app"] : n => "arn:aws:ecr:${local.region}:${var.account_id}:repository/gkoi/${n}" }
  image = {
    statd     = "${local.ecr_host}/gkoi/statd@${data.aws_ecr_image.statd.image_digest}"
    stats-app = "${local.ecr_host}/gkoi/stats-app@${data.aws_ecr_image.app.image_digest}"
  }

  log_group = { for n in ["statd", "stats-app"] : n => "/gkoi/prod2/ecs/${n}" }
}

# --- images: each tag resolved to its digest in us-east-1 at plan time (a missing replica stops the plan, by name) ---

data "aws_ecr_image" "statd" {
  repository_name = "gkoi/statd"
  image_tag       = var.statd_image_tag
}

data "aws_ecr_image" "app" {
  repository_name = "gkoi/stats-app"
  image_tag       = var.stats_app_image_tag
}

# --- what this stack reads but never changes -------------------------------------------------------------------

# va-edge-alb's internal ALB: this stack adds ONE listener (:8860) to it and two SG rules to its SG.
data "aws_lb" "internal" {
  name = "gkoi-prod2-engine-internal"
}

# The public ALB's subnets: statd trusts CloudFront-Viewer-Address only from a peer inside them (statd.json
# proxy_peers). The statd SG admits only the ALB's SG, so these are the ALB's nodes.
data "aws_subnet" "public" {
  for_each = toset(local.net.home_public_subnet_ids)
  id       = each.value
}

# =================================================================================================================
# Log groups (va-observability's list does not name these)
# =================================================================================================================

resource "aws_cloudwatch_log_group" "stats" {
  for_each          = local.log_group
  name              = each.value
  retention_in_days = var.log_retention_days
}

# =================================================================================================================
# Secrets: looked up by name (va-secrets makes them, tools/gkoi-move-secrets fills them). Only ARNs are read here.
# =================================================================================================================

locals {
  secret_names = concat(
    [
      "FORWARD_KEY",            # statd ↔ app (statd's forward.key_file = the app's STATS_FORWARD_KEY_FILE)
      "GKOI_LIVE_KEY_CURRENT",  # gksk_gkoilive_… built into the shipped GKOI Live build
      "GKOI_LIVE_KEY_NEXT",     # gksk_gkoilive_… for the next build (rotation)
      "ADMIN_INITIAL_PASSWORD", # STATS_ADMIN_PASSWORD (12+ characters; the first sign-in replaces it)
      "DB_PASSWORD",            # the stats_app role's password (the app reads it as a file)
    ],
    [for r in var.statd_regions : "MATCHD_KEY_${r}"], # 64 hex each: the SAME bytes as that region's matchd key_file
  )
}

data "aws_secretsmanager_secret" "stats" {
  for_each = toset(local.secret_names)
  name     = "gkoi/prod2/stats/${each.value}"
}

locals {
  secret_arn = { for k, s in data.aws_secretsmanager_secret.stats : k => s.arn }
}
