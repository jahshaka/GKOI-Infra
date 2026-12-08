# Offline checks of the media box module's address SLOTS (SPEC-MEDIA-MULTI-SERVER-V1 §2.1 / §2.2 / §2.6): mock provider,
# no AWS call. max_boxes = 1 must be TODAY (no new resource, rule, statement or config key); 2 / 3 add the slots, their
# names, health checks, per-slot alarms, the certificate cache and the SG self-rule; weighted_dns the weighted records
# and the alias. Run from modules/media-box:
#   docker run --rm --entrypoint sh -v "$PWD/../..":/w -w /w/modules/media-box hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-cloudfront" }
  }
  mock_resource "aws_security_group" {
    defaults = { id = "sg-box" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:eu-central-1:127214190346:parameter/gkoi/prod2/media/euc1/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.1", allocation_id = "eipalloc-1" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { id = "gkoi-prod2-media-euc1-certs-127214190346", arn = "arn:aws:s3:::gkoi-prod2-media-euc1-certs-127214190346" }
  }
  mock_resource "aws_route53_health_check" {
    defaults = { id = "hc-0" }
  }
  # max_size > 1 autoscales (SPEC-MEDIA-AUTOSCALING-AWS-V1): the slot alarms need an ARN-shaped policy ARN
  mock_resource "aws_autoscaling_policy" {
    defaults = { arn = "arn:aws:autoscaling:eu-central-1:127214190346:scalingPolicy:x:autoScalingGroupName/gkoi-prod2-media-euc1:policyName/x" }
  }
}

# slot 2 / 3 get their own addresses (the mock default would give every EIP slot 1's)
override_resource {
  target = aws_eip.slot["2"]
  values = { public_ip = "198.51.100.2", allocation_id = "eipalloc-2" }
}
override_resource {
  target = aws_eip.slot["3"]
  values = { public_ip = "198.51.100.3", allocation_id = "eipalloc-3" }
}

variables {
  key                         = "euc1"
  region                      = "eu-central-1"
  account_id                  = "127214190346"
  is_home                     = false
  vpc_id                      = "vpc-euc1"
  public_subnet_ids           = ["subnet-c", "subnet-d"]
  home_cidr                   = "10.10.0.0/16"
  instance_type               = "m6in.xlarge"
  root_volume_gib             = 100
  ami_ssm_parameter           = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
  min_size                    = 1
  max_size                    = 1
  desired_capacity            = 1
  pool_count                  = 2
  origin_ingress_cidrs        = []
  origin_open_to_world        = false
  rehearsal_records           = ["stream-euc1-p2.gkoi.com", "origin-live-euc1-p2.gkoi.com"]
  live_records                = []
  zone_id                     = "Z07245612XI342WI698UZ"
  acme_names                  = ["stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com", "stream.gkoi.com"]
  secret_arns                 = ["arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/x-AbCdEf"]
  recordings_buckets          = ["gkoi-beta-vods"]
  bundle_object_arns          = ["arn:aws:s3:::gkoi-build-sources-127214190346/gkoi-infra/media-box/*"]
  ecr_repositories            = ["gkoi/media-agent"]
  lifecycle_heartbeat_seconds = 900
  config                      = { v = 1, key = "euc1", stream_host = "stream-euc1.gkoi.com", origin_host = "origin-live-euc1.gkoi.com" }
  user_data                   = "#!/bin/bash\n"
  auto_host                   = "stream.gkoi.com"
  log_prefix                  = "/gkoi/prod2/media/euc1"
}

# ---- max_boxes = 1 (the default): exactly today ------------------------------------------------------------------------
run "one_box_is_today" {
  command = apply
  assert {
    condition = (length(aws_eip.slot) + length(aws_vpc_security_group_ingress_rule.pool_hls_self) + length(aws_vpc_security_group_ingress_rule.probe)
      + length(aws_route53_record.slot) + length(aws_route53_record.weighted) + length(aws_cloudwatch_metric_alarm.cpu_box)
      + length(aws_cloudwatch_log_metric_filter.ingest_accepting_slot) + length(aws_cloudwatch_metric_alarm.ingest_accepting_slot)
      + length(aws_route53_health_check.slot_tcp) + length(aws_route53_health_check.slot_accepting) + length(aws_route53_health_check.slot)
    + length(aws_s3_bucket.certs) + length(aws_s3_bucket_policy.certs) + length(data.aws_iam_policy_document.certs_bucket)) == 0
    error_message = "max_boxes = 1: no slot resource of any kind"
  }
  assert {
    condition     = jsonencode(aws_eip.this.tags) == jsonencode({ Name = "gkoi-prod2-media-euc1", "gkoi-media" = "euc1", role = "media" })
    error_message = "max_boxes = 1: slot 1's EIP keeps today's tags (no slot tag)"
  }
  assert {
    condition     = jsonencode(sort(keys(jsondecode(aws_ssm_parameter.config.value)))) == jsonencode(["asg_name", "eip_allocation_id", "eip_public_ip", "key", "lifecycle_hook", "origin_host", "stream_host", "v"])
    error_message = "max_boxes = 1: the config carries today's keys only (no slots / cert_cache / probe_port)"
  }
  assert {
    condition     = toset([for st in data.aws_iam_policy_document.box.statement : st if st.sid == "OwnEip"][0].resources) == toset(["arn:aws:ec2:eu-central-1:127214190346:instance/*", "arn:aws:ec2:eu-central-1:127214190346:elastic-ip/eipalloc-1"])
    error_message = "max_boxes = 1: OwnEip = today's one EIP"
  }
  assert {
    condition     = jsonencode([for st in data.aws_iam_policy_document.box.statement : st.sid]) == jsonencode(["EcrAuth", "EcrPull", "OwnSecrets", "OwnConfig", "Bundle", "RecordingsBuckets", "RecordingsObjects", "OwnEip", "EipRead", "OwnLifecycle", "Dns01Lookup", "Dns01ChallengeRecordsOnly"])
    error_message = "max_boxes = 1: today's twelve statements, in today's order"
  }
  assert {
    condition     = alltrue([for f in aws_cloudwatch_log_metric_filter.ingest_accepting : length(coalesce(f.metric_transformation[0].dimensions, {})) == 0]) && length(aws_cloudwatch_log_metric_filter.ingest_accepting) == 2
    error_message = "max_boxes = 1: the region-wide IngestAccepting filters unchanged (no dimension)"
  }
  assert {
    condition     = length(output.slots) == 0 && output.cert_cache_bucket == null
    error_message = "max_boxes = 1: no slots output"
  }
}

# ---- max_boxes = 2 ----------------------------------------------------------------------------------------------------
run "two_slots" {
  command = apply
  variables {
    max_boxes  = 2
    max_size   = 2
    slot_hosts = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
  }
  assert {
    condition     = length(aws_eip.slot) == 1 && aws_eip.slot["2"].tags["gkoi-media-slot"] == "2" && aws_eip.slot["2"].tags["gkoi-media"] == "euc1" && aws_eip.this.tags["gkoi-media-slot"] == "1"
    error_message = "slot 1 = today's EIP (+ slot tag), slot 2 a new tagged EIP"
  }
  assert {
    condition     = toset([for st in data.aws_iam_policy_document.box.statement : st if st.sid == "OwnEip"][0].resources) == toset(["arn:aws:ec2:eu-central-1:127214190346:instance/*", "arn:aws:ec2:eu-central-1:127214190346:elastic-ip/eipalloc-1", "arn:aws:ec2:eu-central-1:127214190346:elastic-ip/eipalloc-2"])
    error_message = "OwnEip lists both slot allocations"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.config.value).slots) == jsonencode([{ allocation_id = "eipalloc-1", host = "stream-euc1-1.gkoi.com", public_ip = "198.51.100.1", slot = 1 }, { allocation_id = "eipalloc-2", host = "stream-euc1-2.gkoi.com", public_ip = "198.51.100.2", slot = 2 }])
    error_message = "the config carries the slot list"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.config.value).cert_cache) == jsonencode({ bucket = "gkoi-prod2-media-euc1-certs-127214190346", prefix = "slots/", region = "eu-central-1" }) && jsondecode(aws_ssm_parameter.config.value).eip_allocation_id == "eipalloc-1"
    error_message = "the config carries the certificate cache (and still today's slot-1 keys)"
  }
  assert {
    condition     = aws_s3_bucket.certs[0].bucket == "gkoi-prod2-media-euc1-certs-127214190346" && aws_s3_bucket_public_access_block.certs[0].block_public_policy && aws_s3_bucket_ownership_controls.certs[0].rule[0].object_ownership == "BucketOwnerEnforced"
    error_message = "the cache bucket: in the region, private"
  }
  assert {
    condition     = flatten([for r in aws_s3_bucket_server_side_encryption_configuration.certs[0].rule : [for d in r.apply_server_side_encryption_by_default : d.sse_algorithm]]) == ["AES256"] && one([for c in data.aws_iam_policy_document.certs_bucket[0].statement[0].condition : c.variable]) == "aws:SecureTransport" && data.aws_iam_policy_document.certs_bucket[0].statement[0].effect == "Deny"
    error_message = "the cache bucket: SSE + TLS only"
  }
  assert {
    condition     = toset([for st in data.aws_iam_policy_document.box.statement : st if st.sid == "CertCacheObjects"][0].resources) == toset(["arn:aws:s3:::gkoi-prod2-media-euc1-certs-127214190346/slots/*"]) && toset([for st in data.aws_iam_policy_document.box.statement : st if st.sid == "CertCacheObjects"][0].actions) == toset(["s3:GetObject", "s3:PutObject"]) && anytrue([for c in [for st in data.aws_iam_policy_document.box.statement : st if st.sid == "CertCacheList"][0].condition : c.variable == "s3:prefix" && contains(c.values, "slots/*")])
    error_message = "the role reaches the cache prefix only"
  }
  assert {
    condition     = toset(keys(aws_vpc_security_group_ingress_rule.pool_hls_self)) == toset(["18888", "28888"]) && alltrue([for r in aws_vpc_security_group_ingress_rule.pool_hls_self : r.referenced_security_group_id == aws_security_group.box.id && r.security_group_id == aws_security_group.box.id])
    error_message = "the SG self-rule on the pools' HLS ports"
  }
  assert {
    condition     = jsonencode({ for k, r in aws_route53_record.slot : k => [r.name, tolist(r.records)[0]] }) == jsonencode({ "1" = ["stream-euc1-1.gkoi.com", "198.51.100.1"], "2" = ["stream-euc1-2.gkoi.com", "198.51.100.2"] })
    error_message = "the static slot names"
  }
  assert {
    condition     = length(aws_route53_health_check.slot) == 2 && aws_route53_health_check.slot_tcp["2"].ip_address == "198.51.100.2" && aws_route53_health_check.slot_tcp["2"].port == 11936 && aws_route53_health_check.slot_accepting["2"].cloudwatch_alarm_name == "gkoi-prod2-media-euc1-s2-ingest-not-accepting" && aws_route53_health_check.slot["1"].child_health_threshold == 2
    error_message = "per slot: TCP on its address + its accepting alarm, both required"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.ingest_accepting_slot["2"].dimensions.Slot == "2" && aws_cloudwatch_log_metric_filter.ingest_accepting_slot["1"].metric_transformation[0].dimensions.Slot == "$.attrs.GKOI_MEDIA_SLOT" && strcontains(aws_cloudwatch_log_metric_filter.ingest_accepting_slot["1"].pattern, "&& $.attrs.GKOI_MEDIA_SLOT = \"*\" }")
    error_message = "IngestAccepting per Slot (dimension from the agent's json-file attrs)"
  }
  assert {
    condition     = length(aws_cloudwatch_log_metric_filter.ingest_accepting) == 2 && length(aws_cloudwatch_metric_alarm.ingest_accepting) == 1
    error_message = "the region-wide filters + alarm stay (the latency member uses them until weighted_dns)"
  }
  assert {
    condition     = strcontains(one([for q in aws_cloudwatch_metric_alarm.cpu_box[0].metric_query : q.expression]), "GROUP BY InstanceId") && strcontains(one([for q in aws_cloudwatch_metric_alarm.cpu_box[0].metric_query : q.expression]), "AutoScalingGroupName = 'gkoi-prod2-media-euc1'") && aws_cloudwatch_metric_alarm.cpu_box[0].threshold == 85
    error_message = "the per-box CPU alarm (max_size 2 autoscales since SPEC-MEDIA-AUTOSCALING-AWS-V1: at the hard stop, 85)"
  }
  assert {
    condition     = length(aws_route53_record.weighted) == 0 && length(output.slots) == 2 && output.slots["2"].host == "stream-euc1-2.gkoi.com"
    error_message = "no weighted records before weighted_dns; the slots output"
  }
}

# ---- max_boxes = 3 + weighted_dns (plan only: the weighted + latency records carry prevent_destroy) ---------------------
run "three_slots_weighted" {
  command = plan
  variables {
    max_boxes           = 3
    max_size            = 3
    slot_hosts          = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com", "stream-euc1-3.gkoi.com"]
    weighted_dns        = true
    weighted_records    = ["stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com"]
    auto_alias_name     = "stream-euc1.gkoi.com"
    auto_latency_record = true
  }
  assert {
    condition     = toset(keys(aws_eip.slot)) == toset(["2", "3"]) && length(aws_route53_record.slot) == 3 && length(aws_route53_health_check.slot_tcp) == 3
    error_message = "three slots"
  }
  assert {
    condition     = toset([for k, r in aws_route53_record.weighted : "${r.name} ${r.set_identifier} ${r.weighted_routing_policy[0].weight}"]) == toset(["stream-euc1.gkoi.com euc1-s1 1", "stream-euc1.gkoi.com euc1-s2 1", "stream-euc1.gkoi.com euc1-s3 1", "origin-live-euc1.gkoi.com euc1-s1 1", "origin-live-euc1.gkoi.com euc1-s2 1", "origin-live-euc1.gkoi.com euc1-s3 1"])
    error_message = "one weighted record per slot for the stream + origin names"
  }
  assert {
    condition     = one([for a in aws_route53_record.auto[0].alias : a.name]) == "stream-euc1.gkoi.com" && one([for a in aws_route53_record.auto[0].alias : a.evaluate_target_health]) && aws_route53_record.auto[0].records == null && aws_route53_record.auto[0].ttl == null && aws_route53_record.auto[0].set_identifier == "euc1" && aws_route53_record.auto[0].latency_routing_policy[0].region == "eu-central-1"
    error_message = "the stream.gkoi.com member: an alias to the region's weighted set, same set identifier"
  }
}

run "auto_record_unchanged_without_weighted" {
  command = plan
  variables {
    max_boxes           = 2
    max_size            = 1
    slot_hosts          = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
    auto_latency_record = true
  }
  assert {
    condition     = length(aws_route53_record.auto[0].alias) == 0 && aws_route53_record.auto[0].ttl == 60 && length(aws_route53_record.weighted) == 0
    error_message = "slots without weighted_dns: the latency member stays an A record on slot 1"
  }
}

run "probe_port_on" {
  command = plan
  variables {
    probe_port = true
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.probe[0].from_port == 8443 && aws_vpc_security_group_ingress_rule.probe[0].cidr_ipv4 == "0.0.0.0/0"
    error_message = "tcp/8443 world-open"
  }
}

# ---- refusals ---------------------------------------------------------------------------------------------------------
run "max_boxes_four_refused" {
  command = plan
  variables {
    max_boxes = 4
  }
  expect_failures = [var.max_boxes]
}

run "max_size_over_slots_refused" {
  command = plan
  variables {
    max_size = 2
  }
  expect_failures = [aws_autoscaling_group.box]
}

run "slot_hosts_must_match" {
  command = plan
  variables {
    max_boxes  = 2
    slot_hosts = ["stream-euc1-1.gkoi.com"]
  }
  expect_failures = [aws_autoscaling_group.box]
}

run "slots_need_auto_host" {
  command = plan
  variables {
    max_boxes  = 2
    slot_hosts = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
    auto_host  = ""
  }
  expect_failures = [aws_autoscaling_group.box]
}

run "weighted_needs_slots" {
  command = plan
  variables {
    weighted_dns     = true
    weighted_records = ["stream-euc1.gkoi.com"]
  }
  expect_failures = [aws_autoscaling_group.box]
}
