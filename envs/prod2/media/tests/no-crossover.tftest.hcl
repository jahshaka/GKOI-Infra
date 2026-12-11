# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B7: the media box rule on the ENGINE own Valkey (mock providers: no AWS
# call, no state). From envs/prod2/media:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/media hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -filter=tests/no-crossover.tftest.hcl'
#
# The mock providers are copied from tests/plan.tftest.hcl. The data stack state is mocked with the B2 output shape
# (envs/prod2/data/outputs.tf product_valkey: { id, secret_arn, security_group_id, member_clusters }). Every value is fixed.
#
# KNOWN BLOCKER (B7 report): while imports-118.tf exists, every run of this stack fails at plan. A mock provider cannot
# import, and Terraform 1.9.8 builds an overridden import from the box config, whose EIP and health check are unknown
# at plan (overrides are not applied at plan in 1.9.8, measured 12-11). plan.tftest.hcl and multi.tftest.hcl fail on it too. The header of
# imports-118.tf says it is safe to delete after the 1.1.8 apply; this file passes in full once it is gone.
#
# Runs 1-3 are plans on the default four regions (counts only: the box SG id is unknown at plan). Run 4 is an apply on
# usw2 alone with no live record and no automatic ingest name, so nothing it creates carries prevent_destroy and the
# test can tear it down; there the usw2 box SG is the fixed override below.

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

# The usw2 box SG: the rule source, a fixed value (applied at apply; Terraform 1.9 leaves it unknown at plan).
override_resource {
  target = module.box_usw2[0].aws_security_group.box
  values = { id = "sg-0boxusw2" }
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
# File default: the data state as prod has it today, before B2 is applied (no product_valkey output at all).
override_data {
  target = data.terraform_remote_state.data
  values = { outputs = { valkey_security_group_id = "sg-valkey" } }
}
override_data {
  target = data.terraform_remote_state.observability
  values = { outputs = { alerts_topic_arns = { usw2 = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" } } }
}

# 1. Today (no product_valkey in the data state), the default four regions: no new rule; the old rule is unchanged.
run "defaults_no_product_valkey" {
  command = plan
  assert {
    condition     = length(module.box_usw2) == 1 && length(aws_vpc_security_group_ingress_rule.valkey_from_home_box_own) == 0
    error_message = "no product_valkey: no rule on a new store"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.valkey_from_home_box) == 1 && aws_vpc_security_group_ingress_rule.valkey_from_home_box[0].security_group_id == "sg-valkey"
    error_message = "the old rule stays as today (B8 removes it)"
  }
}

# 2. B2 applied with every product off (product_valkey = {}): still nothing.
run "empty_product_valkey" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = { outputs = { valkey_security_group_id = "sg-valkey", product_valkey = {} } }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.valkey_from_home_box_own) == 0 && length(aws_vpc_security_group_ingress_rule.valkey_from_home_box) == 1
    error_message = "product_valkey = {}: no new rule"
  }
}

# 3. Another product Valkey only (fm, as the rehearsal trial store would be): the box never reaches it.
run "fm_only_no_rule" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        valkey_security_group_id = "sg-valkey"
        product_valkey = {
          fm = {
            id                = "gkoi-prod2-valkey-fm"
            secret_arn        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-AbCdEf"
            security_group_id = "sg-0valkeyfm"
            member_clusters   = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"]
          }
        }
      }
    }
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.valkey_from_home_box_own) == 0
    error_message = "fm only: no media rule (the box reaches only the engine store)"
  }
}

# 4. The engine store exists (the spec check): exactly 1 rule is added, on the engine store SG, from the usw2 box SG,
#    6379/tcp, no CIDR; the old rule is unchanged; nothing lands on the fm store SG.
run "engine_store_one_rule" {
  command = apply
  variables {
    ingest_auto_host            = ""
    ingest_auto_latency_records = false
    media_regions = {
      usw2 = { enabled = true, label = "Oregon", rehearsal_stream_host = "stream-usw2-p2.gkoi.com", rehearsal_origin_host = "origin-live-usw2-p2.gkoi.com", live_stream_host = "stream.gkoi.com", live_origin_host = "origin-live-usw2.gkoi.com", origin_verify_secret = "gkoi/media/usw2/origin-verify" }
    }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        valkey_security_group_id = "sg-valkey"
        product_valkey = {
          engine = {
            id                = "gkoi-prod2-valkey-engine"
            secret_arn        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/engine/valkey-AbCdEf"
            security_group_id = "sg-0valkeyengine"
            member_clusters   = ["gkoi-prod2-valkey-engine-001", "gkoi-prod2-valkey-engine-002"]
          }
          fm = {
            id                = "gkoi-prod2-valkey-fm"
            secret_arn        = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/valkey-AbCdEf"
            security_group_id = "sg-0valkeyfm"
            member_clusters   = ["gkoi-prod2-valkey-fm-001", "gkoi-prod2-valkey-fm-002"]
          }
        }
      }
    }
  }
  assert {
    condition     = length(module.box_usw2) == 1 && length(aws_vpc_security_group_ingress_rule.valkey_from_home_box_own) == 1
    error_message = "engine store: exactly 1 new rule"
  }
  assert {
    condition = (
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].security_group_id == "sg-0valkeyengine" &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].referenced_security_group_id == "sg-0boxusw2" &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].ip_protocol == "tcp" &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].from_port == 6379 &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].to_port == 6379 &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box_own[0].cidr_ipv4 == null
    )
    error_message = "the rule: engine store SG, from the usw2 box SG, 6379/tcp, no CIDR"
  }
  assert {
    condition = (
      length(aws_vpc_security_group_ingress_rule.valkey_from_home_box) == 1 &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box[0].security_group_id == "sg-valkey" &&
      aws_vpc_security_group_ingress_rule.valkey_from_home_box[0].referenced_security_group_id == "sg-0boxusw2"
    )
    error_message = "the old rule stays until B8"
  }
}
