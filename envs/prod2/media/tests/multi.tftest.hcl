# Offline checks of SPEC-MEDIA-MULTI-SERVER-V1 at the STACK level (media_regions.*.max_boxes / weighted_dns,
# media_probe_port): mock providers, plans only (the live + weighted records carry prevent_destroy). The module's own
# resources are checked in modules/media-box/tests/slots.tftest.hcl. Run from envs/prod2/media:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/media hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/multi.tftest.hcl'
# (2026-12-07: plan.tftest.hcl and imports-118.tf's import blocks are red under mocks on main — this file runs alone,
# from a copy of the stack without imports-118.tf; README "Validate (offline)".)

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/x/1", dns_name = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/x/1" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/x/1/2" }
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
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf" }
  }
}
mock_provider "aws" {
  alias = "euc1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/x/1", dns_name = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/x/1" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/x/1/2" }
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
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf" }
  }
}
mock_provider "aws" {
  alias = "use1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/x/1", dns_name = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/x/1" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/x/1/2" }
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
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf" }
  }
}
mock_provider "aws" {
  alias = "apne1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_lb" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:loadbalancer/app/x/1", dns_name = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com" }
  }
  mock_resource "aws_lb_target_group" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/x/1" }
  }
  mock_resource "aws_lb_listener" {
    defaults = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:listener/app/x/1/2" }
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
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf" }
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
    defaults = { public_ip = "198.51.100.9", allocation_id = "eipalloc-0456" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:1111111111111111111111111111111111111111111111111111111111111111" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_key                    = "usw2"
      home_cidr                   = "10.10.0.0/16"
      home_vpc_id                 = "vpc-home"
      home_private_subnet_ids     = ["subnet-p1", "subnet-p2"]
      ecs_tasks_security_group_id = "sg-tasks"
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
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      engine_internal = {
        target_group_arn  = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/gkoi-prod2-engine-api-int/1"
        dns_name          = "internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com"
        url               = "http://internal-gkoi-prod2-engine-internal-1.us-west-2.elb.amazonaws.com:3000"
        security_group_id = "sg-internal"
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = { outputs = { valkey_security_group_id = "sg-valkey" } }
}
override_data {
  target = data.terraform_remote_state.observability
  values = { outputs = { alerts_topic_arns = { usw2 = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" } } }
}

# The defaults (every region max_boxes = 1): nothing of the multi-server spec anywhere.
run "multi_defaults_are_today" {
  command = plan
  assert {
    condition     = alltrue([for k, v in local.enabled : v.max_boxes == 1 && !v.weighted_dns && length(local.slot_hosts[k]) == 0 && length(local.weighted_records[k]) == 0])
    error_message = "max_boxes = 1 / weighted_dns false everywhere by default"
  }
  assert {
    condition     = alltrue([for k, v in local.enabled : jsonencode(local.live_records[k]) == jsonencode(v.manage_live_records ? distinct(concat([local.stream_host_live[k], v.live_origin_host], local.old_live_record[k])) : [])])
    error_message = "the live records are today's"
  }
  assert {
    condition     = alltrue([for k, v in local.enabled : jsonencode(local.acme_names[k]) == jsonencode(distinct(concat(local.config[k].cert_hosts, [v.live_stream_host], local.ingest_auto_on ? [var.ingest_auto_host] : [])))])
    error_message = "the DNS-01 scope is today's"
  }
  assert {
    condition     = length(output.multi) == 0 && alltrue([for k, b in local.boxes : length(b.slots) == 0 && b.cert_cache_bucket == null])
    error_message = "no slots anywhere"
  }
  assert {
    condition     = !var.media_probe_port && alltrue([for k, c in local.config : !contains(keys(c), "probe_port")])
    error_message = "the probe port is off"
  }
}

# Frankfurt with two slots, before the DNS window (weighted_dns false): slots + names + IAM scope; the live names as today.
run "euc1_two_slots" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "gkoi/media/euc1/origin-verify", serve_live_names = true, manage_live_records = true, max_boxes = 2, max_size = 2 }
    }
  }
  assert {
    condition     = jsonencode(local.slot_hosts.euc1) == jsonencode(["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"])
    error_message = "the slot names"
  }
  assert {
    condition     = contains(local.acme_names.euc1, "stream-euc1-1.gkoi.com") && contains(local.acme_names.euc1, "stream-euc1-2.gkoi.com") && contains(local.acme_names.euc1, "stream.gkoi.com")
    error_message = "the DNS-01 scope covers the slot names"
  }
  assert {
    condition     = jsonencode(local.live_records.euc1) == jsonencode(["stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com"]) && length(local.weighted_records.euc1) == 0
    error_message = "before the window: the live names stay plain records"
  }
  assert {
    condition     = length(output.multi) == 1 && length(output.multi.euc1.slots) == 2 && output.multi.euc1.slots["2"].host == "stream-euc1-2.gkoi.com" && !output.multi.euc1.weighted_dns
    error_message = "the multi output: euc1's two slots"
  }
  assert {
    condition     = jsonencode(output.multi.euc1.weighted_names) == jsonencode(["stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com"])
    error_message = "the names the window weights"
  }
}

# The window step: weighted_dns — the stream + origin names leave the plain live records (state rm first, README).
run "euc1_weighted" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "gkoi/media/euc1/origin-verify", serve_live_names = true, manage_live_records = true, max_boxes = 3, max_size = 2, weighted_dns = true }
    }
  }
  assert {
    condition     = length(local.live_records.euc1) == 0 && jsonencode(local.weighted_records.euc1) == jsonencode(["stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com"])
    error_message = "weighted: no plain live record left for the two names"
  }
  assert {
    condition     = length(local.slot_hosts.euc1) == 3 && output.multi.euc1.weighted_dns
    error_message = "three slots, weighted"
  }
}

# Oregon (renamed to stream-usw2) weighted: its regional name is weighted, stream.gkoi.com stays the latency set.
run "usw2_weighted_regional_name" {
  command = plan
  variables {
    media_regions = {
      usw2 = { enabled = true, label = "Oregon", rehearsal_stream_host = "stream-usw2-p2.gkoi.com", rehearsal_origin_host = "origin-live-usw2-p2.gkoi.com", live_stream_host = "stream.gkoi.com", live_origin_host = "origin-live-usw2.gkoi.com", origin_verify_secret = "gkoi/media/usw2/origin-verify", serve_live_names = true, manage_live_records = true, max_boxes = 2, max_size = 2, weighted_dns = true }
    }
  }
  assert {
    condition     = jsonencode(local.weighted_records.usw2) == jsonencode(["stream-usw2.gkoi.com", "origin-live-usw2.gkoi.com"]) && length(local.live_records.usw2) == 0
    error_message = "Oregon: stream-usw2 + origin-live-usw2 weighted; stream.gkoi.com is the latency set (not a plain record)"
  }
  assert {
    condition     = jsonencode(local.slot_hosts.usw2) == jsonencode(["stream-usw2-1.gkoi.com", "stream-usw2-2.gkoi.com"])
    error_message = "Oregon's slot names"
  }
}

run "max_size_over_max_boxes_refused" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "x", max_size = 2 }
    }
  }
  expect_failures = [var.media_regions]
}

run "max_boxes_four_refused" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "x", max_boxes = 4 }
    }
  }
  expect_failures = [var.media_regions]
}

run "weighted_without_slots_refused" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "x", serve_live_names = true, manage_live_records = true, weighted_dns = true }
    }
  }
  expect_failures = [var.media_regions]
}

# ---- m6in.xlarge + network-burst smoothing (operator ruling 2026-12-07) ----------------------------------------------

# Every media box (every region, every scale-out slot — one launch template per region) defaults to m6in.xlarge; no
# region pins another type; the per-flow fq maxrate is OFF (no config key: fq + BBR only, always on in the bootstrap).
run "m6in_and_pacing_defaults" {
  command = plan
  assert {
    condition     = var.default_instance_type == "m6in.xlarge" && alltrue([for k, v in var.media_regions : v.instance_type == null])
    error_message = "m6in.xlarge everywhere by default, no per-region override"
  }
  assert {
    condition     = var.fq_flow_maxrate_mbit == 0 && alltrue([for k, c in local.config : !contains(keys(c), "fq_flow_maxrate_mbit")])
    error_message = "no fq maxrate key at the default"
  }
}

run "fq_maxrate_on" {
  command = plan
  variables {
    fq_flow_maxrate_mbit = 300
  }
  assert {
    condition     = length(local.config) > 0 && alltrue([for k, c in local.config : c.fq_flow_maxrate_mbit == 300])
    error_message = "fq_flow_maxrate_mbit = 300 reaches every box's config"
  }
}

run "fq_maxrate_too_low_refused" {
  command = plan
  variables {
    fq_flow_maxrate_mbit = 10
  }
  expect_failures = [var.fq_flow_maxrate_mbit]
}

run "fq_maxrate_fraction_refused" {
  command = plan
  variables {
    fq_flow_maxrate_mbit = 300.5
  }
  expect_failures = [var.fq_flow_maxrate_mbit]
}

# ---- SPEC-MEDIA-AUTOSCALING-AWS-V1 (autoscaling exactly when a region's max_size > 1) ----------------------------------

# The defaults: the operator's two open choices stay at TODAY's values — every region max_size 1 (no autoscaling
# anywhere) and Virginia (use1) kept enabled.
run "autoscale_defaults_are_today" {
  command = plan
  assert {
    condition     = alltrue([for k, v in local.enabled : v.max_size == 1]) && contains(keys(local.enabled), "use1") && var.media_regions.use1.enabled
    error_message = "max_size 1 everywhere, Virginia enabled"
  }
  assert {
    condition     = !module.box_usw2[0].autoscale.on && !module.box_euc1[0].autoscale.on && !module.box_use1[0].autoscale.on && !module.box_apne1[0].autoscale.on
    error_message = "no region autoscales by default"
  }
  assert {
    condition     = alltrue([for k, v in local.enabled : v.stream_cost.tx_mbps == 30 && v.box_base.cpu_pct == 5 && v.scale_in_minutes == 30 && v.scale_in_cooldown == 1800 && !v.warm_pool])
    error_message = "the per-region autoscale defaults (placeholder costs, 30 min, 1800 s, NO warm pool until it is turned on)"
  }
}

# Frankfurt at max 3 with its own costs: the module autoscales it; the other regions stay one box.
run "euc1_autoscale" {
  command = plan
  variables {
    media_regions = {
      euc1 = { enabled = true, label = "Frankfurt", rehearsal_stream_host = "stream-euc1-p2.gkoi.com", rehearsal_origin_host = "origin-live-euc1-p2.gkoi.com", live_stream_host = "stream-euc1.gkoi.com", live_origin_host = "origin-live-euc1.gkoi.com", origin_verify_secret = "gkoi/media/euc1/origin-verify", serve_live_names = true, manage_live_records = true, max_boxes = 3, max_size = 3, stream_cost = { tx_mbps = 1000, cpu_pct = 0.55, mem_pct = 0.25 }, scale_in_minutes = 45 }
      use1 = { enabled = true, label = "Virginia", rehearsal_stream_host = "stream-use1-p2.gkoi.com", rehearsal_origin_host = "origin-live-use1-p2.gkoi.com", live_stream_host = "stream-use1.gkoi.com", live_origin_host = "origin-live-use1.gkoi.com", origin_verify_secret = "gkoi/media/use1/origin-verify", serve_live_names = true, manage_live_records = true }
    }
  }
  assert {
    condition     = module.box_euc1[0].autoscale.on && module.box_euc1[0].autoscale.slots_per_box == 4 && module.box_euc1[0].autoscale.reserve == 3 && !module.box_euc1[0].autoscale.warm_pool
    error_message = "euc1 autoscales with its own stream_cost (4 slots, reserve 3) ; step 1: no warm pool until warm_pool = true"
  }
  assert {
    condition     = !module.box_use1[0].autoscale.on
    error_message = "use1 at max_size 1 stays one box"
  }
}
