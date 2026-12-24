# Offline checks of the boxes' ties to the control plane in us-east-1 (mock providers: no AWS call, no state). These
# boxes carry live streams: the config of every box equals the golden copy below. Run with the rest: see plan.tftest.hcl.
#
# golden/config-usw2.json = the five boxes' configs with the control plane in us-east-1 (the file's name is older than the
# move), without three keys that change with every release or script edit: images, engine_source, bundle (checked by
# themselves below). A deliberate config change updates the file in the same commit.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7", allocation_id = "eipalloc-0123" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}
mock_provider "aws" {
  alias = "euc1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7", allocation_id = "eipalloc-0123" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}
mock_provider "aws" {
  alias = "use1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7", allocation_id = "eipalloc-0123" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}
mock_provider "aws" {
  alias = "apne1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7", allocation_id = "eipalloc-0123" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}
mock_provider "aws" {
  alias = "apse1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.7", allocation_id = "eipalloc-0123" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      regions = {
        usw2  = { cidr = "10.10.0.0/16", vpc_id = "vpc-home", public_subnet_ids = ["subnet-a", "subnet-b"] }
        euc1  = { cidr = "10.20.0.0/16", vpc_id = "vpc-euc1", public_subnet_ids = ["subnet-c", "subnet-d"] }
        use1  = { cidr = "10.30.0.0/16", vpc_id = "vpc-use1", public_subnet_ids = ["subnet-e", "subnet-f"] }
        apne1 = { cidr = "10.40.0.0/16", vpc_id = "vpc-apne1", public_subnet_ids = ["subnet-g", "subnet-h"] }
        apse1 = { cidr = "10.50.0.0/16", vpc_id = "vpc-apse1", public_subnet_ids = ["subnet-i", "subnet-j"] }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = { outputs = {} }
}
override_data {
  target = data.terraform_remote_state.observability
  values = { outputs = { alerts_topic_arns = { usw2 = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" } } }
}

override_data {
  target = data.terraform_remote_state.va_edge
  values = {
    outputs = {
      engine_internal = {
        target_group_arn  = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/gkoi-prod2-engine-api-int/1"
        dns_name          = "internal-gkoi-prod2-engine-internal-2.us-east-1.elb.amazonaws.com"
        url               = "http://internal-gkoi-prod2-engine-internal-2.us-east-1.elb.amazonaws.com:3000"
        security_group_id = "sg-internal-use1"
      }
    }
  }
}

# Every secret has its own ARN, so a mix-up of two names shows.
override_data {
  target = data.aws_secretsmanager_secret.engine_use1["REDIS_URL"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/REDIS_URL-New001" }
}
override_data {
  target = data.aws_secretsmanager_secret.engine_use1["RELAY_SHARED_SECRET"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/RELAY_SHARED_SECRET-New002" }
}
override_data {
  target = data.aws_secretsmanager_secret.engine_use1["MK_POOL_API_PASS"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/MK_POOL_API_PASS-New003" }
}
override_data {
  target = data.aws_secretsmanager_secret.engine_use1["MK_POOL_READ_SECRET"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/MK_POOL_READ_SECRET-New004" }
}
override_data {
  target = data.aws_secretsmanager_secret.engine_use1["PREVIEW_TOKEN_KEY"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/PREVIEW_TOKEN_KEY-New005" }
}
override_data {
  target = data.aws_secretsmanager_secret.origin_verify_use1["usw2"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/media/usw2/origin-verify-New011" }
}
override_data {
  target = data.aws_secretsmanager_secret.origin_verify_use1["euc1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/media/euc1/origin-verify-New012" }
}
override_data {
  target = data.aws_secretsmanager_secret.origin_verify_use1["use1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/media/use1/origin-verify-New013" }
}
override_data {
  target = data.aws_secretsmanager_secret.origin_verify_use1["apne1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/media/apne1/origin-verify-New014" }
}
override_data {
  target = data.aws_secretsmanager_secret.origin_verify_use1["apse1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/media/apse1/origin-verify-New015" }
}

# The golden run is applied, so the live records (prevent_destroy) are not managed here; no box config depends on that
# switch.
variables {
  ingest_auto_latency_records = false
  media_regions = {
    usw2  = { enabled = true, label = "Oregon", rehearsal_stream_host = "stream-usw2-p2.gkoi.com", rehearsal_origin_host = "origin-live-usw2-p2.gkoi.com", live_stream_host = "stream.gkoi.com", live_origin_host = "origin-live-usw2.gkoi.com", origin_verify_secret = "gkoi/media/usw2/origin-verify", serve_live_names = true }
    euc1  = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "gkoi/media/euc1/origin-verify", serve_live_names = true }
    use1  = { enabled = true, label = "Virginia", rehearsal_stream_host = "stream-use1-p2.gkoi.com", rehearsal_origin_host = "origin-live-use1-p2.gkoi.com", live_stream_host = "stream-use1.gkoi.com", live_origin_host = "origin-live-use1.gkoi.com", origin_verify_secret = "gkoi/media/use1/origin-verify", serve_live_names = true }
    apne1 = { enabled = true, label = "Tokyo", rehearsal_stream_host = "stream-apne1-p2.gkoi.com", rehearsal_origin_host = "origin-live-apne1-p2.gkoi.com", live_stream_host = "stream-apne1.gkoi.com", live_origin_host = "origin-live-apne1.gkoi.com", origin_verify_secret = "gkoi/media/apne1/origin-verify", serve_live_names = true }
    apse1 = { enabled = true, label = "Singapore", rehearsal_stream_host = "stream-apse1-p2.gkoi.com", rehearsal_origin_host = "origin-live-apse1-p2.gkoi.com", live_stream_host = "stream-apse1.gkoi.com", live_origin_host = "origin-live-apse1.gkoi.com", origin_verify_secret = "gkoi/media/apse1/origin-verify", serve_live_names = true }
  }
}

run "config_is_the_golden" {
  command = apply
  assert {
    condition     = jsonencode({ for k, c in local.config : k => { for n, v in c : n => v if !contains(["images", "engine_source", "bundle"], n) } }) == jsonencode(jsondecode(file("tests/golden/config-usw2.json")))
    error_message = "a box's config differs from today's (tests/golden/config-usw2.json) — a roll would change it"
  }
  assert {
    condition     = alltrue([for k, c in local.config : jsonencode(c.engine_source) == jsonencode(local.engine_source) && c.bundle.region == "us-west-2" && c.bundle.bucket == "gkoi-build-sources-127214190346" && startswith(c.images["media-agent"], "${c.ecr_registry}/gkoi/media-agent@${local.release.images["media-agent"].digest}")])
    error_message = "the three keys the golden leaves out"
  }
  assert {
    condition     = local.config.usw2.home_region == "us-west-2" && local.config.usw2.agent_env.ENGINE_HOME_REGION == "us-west-2" && local.config.usw2.agent_env.S3_REGION == "us-west-2"
    error_message = "the engine's home region (queue names, recordings) stays us-west-2"
  }
  assert {
    condition     = length(local.secret_arns) == 5 && alltrue([for k, arns in local.secret_arns : length(arns) == 6 && toset(arns) == toset(values(local.config[k].secrets))])
    error_message = "the role reads exactly the six secrets its own box's config names (all in us-east-1: the golden)"
  }
  assert {
    condition     = jsonencode(var.extra_home_cidrs) == jsonencode(["10.60.0.0/16"])
    error_message = "the home VPC reaches the boxes' private ports"
  }
}

run "no_internal_load_balancer_refused" {
  command = plan
  override_data {
    target = data.terraform_remote_state.va_edge
    values = { outputs = { engine_internal = null } }
  }
  expect_failures = [terraform_data.preflight]
}

# An address typed over the load balancer's would keep every box on it.
run "url_override_refused" {
  command = plan
  variables {
    engine_internal_url_override = "http://internal-old.us-west-2.elb.amazonaws.com:3000"
  }
  expect_failures = [terraform_data.preflight]
}

# The old home is refused like any other value: this stack no longer knows its load balancer or secrets.
run "old_home_refused" {
  command = plan
  variables {
    control_home = "usw2"
  }
  expect_failures = [terraform_data.preflight]
}

run "open_home_cidr_refused" {
  command = plan
  variables {
    extra_home_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.extra_home_cidrs]
}

# Every run above without control_home reads the committed file.
run "the_file_is_read" {
  command = plan
  assert {
    condition     = local.control_home == jsondecode(file("../control-home.json")).home
    error_message = "control-home.json names the home"
  }
}
