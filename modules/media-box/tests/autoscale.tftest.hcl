# Offline checks of SPEC-MEDIA-AUTOSCALING-AWS-V1 §2.2 / §2.3 / §4 I2 in the media box module: mock provider, no AWS
# call. max_size = 1 must be TODAY (no policy, warm pool, launch hook, monitoring, IAM statement or config key; the CPU
# alarms at 75); max_size > 1 adds the five policies, their two slot alarms, the warm pool, the `ready` hook, detailed
# monitoring, the FreeSlots IAM statement and the config's `autoscale` object. Run from modules/media-box:
#   docker run --rm --entrypoint sh -v "$PWD/../..":/w -w /w/modules/media-box hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false >/dev/null && terraform test -filter=tests/autoscale.tftest.hcl'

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
  mock_resource "aws_autoscaling_group" {
    defaults = { name = "gkoi-prod2-media-euc1" }
  }
  mock_resource "aws_autoscaling_policy" {
    defaults = { arn = "arn:aws:autoscaling:eu-central-1:127214190346:scalingPolicy:x:autoScalingGroupName/gkoi-prod2-media-euc1:policyName/x" }
  }
}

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

# ---- max_size = 1 (every region today): nothing of this spec --------------------------------------------------------
run "one_box_no_autoscale" {
  command = apply
  assert {
    condition = (length(aws_autoscaling_policy.out_slots) + length(aws_autoscaling_policy.in_slots) + length(aws_autoscaling_policy.cpu_net)
      + length(aws_autoscaling_policy.net_net) + length(aws_autoscaling_policy.mem_net) + length(aws_cloudwatch_metric_alarm.out_slots)
    + length(aws_cloudwatch_metric_alarm.in_slots) + length(aws_autoscaling_lifecycle_hook.ready)) == 0
    error_message = "max_size = 1: no policy, no slot alarm, no ready hook"
  }
  assert {
    condition     = length(aws_autoscaling_group.box.warm_pool) == 0 && length(aws_launch_template.box.monitoring) == 0
    error_message = "max_size = 1: no warm pool, no detailed monitoring block"
  }
  assert {
    condition     = aws_autoscaling_group.box.desired_capacity == 1 && aws_autoscaling_group.box.default_instance_warmup == null
    error_message = "max_size = 1: the desired count is still the variable's; no instance warmup set"
  }
  assert {
    condition     = length(coalesce(aws_autoscaling_group.box.suspended_processes, [])) == 0
    error_message = "max_size = 1: no suspended process"
  }
  assert {
    condition     = !contains(keys(jsondecode(aws_ssm_parameter.config.value)), "autoscale")
    error_message = "max_size = 1: no autoscale key in the config"
  }
  assert {
    condition     = !contains([for st in data.aws_iam_policy_document.box.statement : st.sid], "FreeSlotsMetric")
    error_message = "max_size = 1: no FreeSlots IAM statement"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.cpu.threshold == 75 && aws_cloudwatch_metric_alarm.cpu.alarm_description == "Media euc1: CPU above 75 % for 15 minutes (the per-box stream capacity is untested — plan §5.5)"
    error_message = "max_size = 1: the region CPU alarm is today's (75, today's text)"
  }
  assert {
    condition     = !output.autoscale.on && !output.autoscale.warm_pool
    error_message = "max_size = 1: the autoscale output says off"
  }
}

# Slots without autoscaling (max_boxes 2, max_size 1): the per-box CPU alarm stays at 75, still nothing autoscaled.
run "slots_without_autoscale" {
  command = plan
  variables {
    max_boxes  = 2
    slot_hosts = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.cpu_box[0].threshold == 75 && aws_cloudwatch_metric_alarm.cpu_box[0].alarm_description == "Media euc1: a box's CPU above 75 % for 15 minutes (per box: GROUP BY InstanceId)"
    error_message = "max_boxes 2 / max_size 1: the per-box CPU alarm is unchanged"
  }
  assert {
    condition     = length(aws_autoscaling_lifecycle_hook.ready) == 0 && length(aws_autoscaling_policy.out_slots) == 0 && length(aws_autoscaling_group.box.warm_pool) == 0
    error_message = "max_size 1: no autoscaling with slots alone"
  }
}

# ---- max_size = 3: the whole mechanism, at the placeholder costs -------------------------------------------------------
run "three_autoscale" {
  command = apply
  variables {
    max_boxes  = 3
    max_size   = 3
    slot_hosts = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com", "stream-euc1-3.gkoi.com"]
    warm_pool  = true # step 2 (the default is false: README "Turning a region on")
  }
  assert {
    condition     = length(aws_autoscaling_policy.out_slots) + length(aws_autoscaling_policy.in_slots) + length(aws_autoscaling_policy.cpu_net) + length(aws_autoscaling_policy.net_net) + length(aws_autoscaling_policy.mem_net) == 5
    error_message = "five policies"
  }
  # placeholders: tx 4250/30 = 141.7, cpu (85-5)/0.55 = 145.5, mem (90-15)/0.25 = 300 → 141 slots; reserve max(3, ceil(14.1)) = 15
  assert {
    condition     = output.autoscale.on && output.autoscale.slots_per_box == 141 && output.autoscale.reserve == 15
    error_message = "the placeholder costs give 141 slots per box and a reserve of 15"
  }
  assert {
    condition = (aws_autoscaling_policy.out_slots[0].policy_type == "StepScaling" && aws_autoscaling_policy.out_slots[0].adjustment_type == "ChangeInCapacity"
      && one([for s in aws_autoscaling_policy.out_slots[0].step_adjustment : s.scaling_adjustment]) == 1
    && one([for s in aws_autoscaling_policy.out_slots[0].step_adjustment : s.metric_interval_upper_bound]) == "0")
    error_message = "out-slots: step scaling, +1 below the threshold"
  }
  assert {
    condition = (aws_cloudwatch_metric_alarm.out_slots[0].namespace == "GKOI/Media" && aws_cloudwatch_metric_alarm.out_slots[0].metric_name == "FreeSlots"
      && aws_cloudwatch_metric_alarm.out_slots[0].dimensions.AutoScalingGroupName == "gkoi-prod2-media-euc1" && aws_cloudwatch_metric_alarm.out_slots[0].statistic == "Sum"
      && aws_cloudwatch_metric_alarm.out_slots[0].period == 10 && aws_cloudwatch_metric_alarm.out_slots[0].evaluation_periods == 3 && aws_cloudwatch_metric_alarm.out_slots[0].datapoints_to_alarm == 2
      && aws_cloudwatch_metric_alarm.out_slots[0].threshold == 15 && aws_cloudwatch_metric_alarm.out_slots[0].comparison_operator == "LessThanThreshold"
    && aws_cloudwatch_metric_alarm.out_slots[0].treat_missing_data == "notBreaching" && length(aws_cloudwatch_metric_alarm.out_slots[0].alarm_actions) == 1 && contains(aws_cloudwatch_metric_alarm.out_slots[0].alarm_actions, aws_autoscaling_policy.out_slots[0].arn))
    error_message = "the out alarm: Sum(FreeSlots) per 10 s, 2 of 3 below the reserve, missing = notBreaching, acts on out-slots"
  }
  assert {
    condition = (aws_autoscaling_policy.in_slots[0].policy_type == "SimpleScaling" && aws_autoscaling_policy.in_slots[0].scaling_adjustment == -1
    && aws_autoscaling_policy.in_slots[0].cooldown == 1800)
    error_message = "in-slots: simple scaling, -1, cooldown 1800"
  }
  assert {
    condition = (aws_cloudwatch_metric_alarm.in_slots[0].evaluation_periods == 30 && aws_cloudwatch_metric_alarm.in_slots[0].datapoints_to_alarm == 30
      && aws_cloudwatch_metric_alarm.in_slots[0].threshold == 156 && aws_cloudwatch_metric_alarm.in_slots[0].comparison_operator == "GreaterThanThreshold"
    && aws_cloudwatch_metric_alarm.in_slots[0].treat_missing_data == "notBreaching" && length(aws_cloudwatch_metric_alarm.in_slots[0].alarm_actions) == 1 && contains(aws_cloudwatch_metric_alarm.in_slots[0].alarm_actions, aws_autoscaling_policy.in_slots[0].arn))
    error_message = "the in alarm: 30 of 30 minutes above a box + the reserve (141 + 15), missing = notBreaching, acts on in-slots"
  }
  assert {
    condition = (one([for q in aws_cloudwatch_metric_alarm.in_slots[0].metric_query : q.expression if q.id == "e1"]) == "m1 / 6"
      && one(flatten([for q in aws_cloudwatch_metric_alarm.in_slots[0].metric_query : [for m in q.metric : "${m.namespace} ${m.metric_name} ${m.stat} ${m.period}"] if q.id == "m1"])) == "GKOI/Media FreeSlots Sum 60"
    && one([for q in aws_cloudwatch_metric_alarm.in_slots[0].metric_query : q.return_data if q.id == "e1"]))
    error_message = "the in alarm's math: Sum(FreeSlots, 60 s) / 6"
  }
  assert {
    condition = alltrue([for p in [aws_autoscaling_policy.cpu_net[0], aws_autoscaling_policy.net_net[0], aws_autoscaling_policy.mem_net[0]] :
    p.policy_type == "TargetTrackingScaling" && one([for t in p.target_tracking_configuration : t.disable_scale_in])])
    error_message = "every target-tracking policy has disable_scale_in"
  }
  assert {
    condition = (one([for t in aws_autoscaling_policy.cpu_net[0].target_tracking_configuration : "${one(t.predefined_metric_specification).predefined_metric_type} ${t.target_value}"]) == "ASGAverageCPUUtilization 80"
      && one([for t in aws_autoscaling_policy.net_net[0].target_tracking_configuration : "${one(t.predefined_metric_specification).predefined_metric_type} ${t.target_value}"]) == "ASGAverageNetworkOut 30000000000"
    && one([for t in aws_autoscaling_policy.mem_net[0].target_tracking_configuration : "${one(t.customized_metric_specification).namespace} ${one(t.customized_metric_specification).metric_name} ${t.target_value}"]) == "GKOI/Media mem_used_percent 85")
    error_message = "the safety nets: CPU 80, NetworkOut 3.0e10 bytes / 60 s, memory 85"
  }
  assert {
    condition = (one([for w in aws_autoscaling_group.box.warm_pool : w.pool_state]) == "Stopped" && one([for w in aws_autoscaling_group.box.warm_pool : w.min_size]) == 0
    && one(flatten([for w in aws_autoscaling_group.box.warm_pool : [for r in w.instance_reuse_policy : r.reuse_on_scale_in]])) == false)
    error_message = "the warm pool: Stopped, min 0, no reuse on scale-in"
  }
  assert {
    condition = (aws_autoscaling_lifecycle_hook.ready[0].name == "ready" && aws_autoscaling_lifecycle_hook.ready[0].lifecycle_transition == "autoscaling:EC2_INSTANCE_LAUNCHING"
    && aws_autoscaling_lifecycle_hook.ready[0].default_result == "ABANDON" && aws_autoscaling_lifecycle_hook.ready[0].heartbeat_timeout == 1800)
    error_message = "the ready hook: launching, ABANDON, 1800 s"
  }
  assert {
    condition     = one([for m in aws_launch_template.box.monitoring : m.enabled]) && aws_autoscaling_group.box.default_instance_warmup == 180 && toset(aws_autoscaling_group.box.suspended_processes) == toset(["AZRebalance"])
    error_message = "detailed monitoring, warmup 180, AZRebalance suspended"
  }
  assert {
    condition     = jsonencode(jsondecode(aws_ssm_parameter.config.value).autoscale) == jsonencode({ asg_name = "gkoi-prod2-media-euc1", clear = { cpu_pct = 80, mem_pct = 85, tx_mbps = 4000 }, hard_stop = { cpu_pct = 85, mem_pct = 90, tx_mbps = 4250 }, launch_hook = "ready", stream_cost = { cpu_pct = 0.55, mem_pct = 0.25, tx_mbps = 30 } })
    error_message = "the config's autoscale object (the keys the box reads)"
  }
  assert {
    condition = (toset([for st in data.aws_iam_policy_document.box.statement : st if st.sid == "FreeSlotsMetric"][0].actions) == toset(["cloudwatch:PutMetricData"])
    && anytrue([for c in [for st in data.aws_iam_policy_document.box.statement : st if st.sid == "FreeSlotsMetric"][0].condition : c.variable == "cloudwatch:namespace" && toset(c.values) == toset(["GKOI/Media"])]))
    error_message = "PutMetricData, only into GKOI/Media"
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.cpu.threshold == 85 && aws_cloudwatch_metric_alarm.cpu_box[0].threshold == 85
    error_message = "the CPU alarms at the hard stop (85)"
  }
}

# Step 1 of turning a region on: max_size > 1 at the DEFAULT warm_pool (false) — the policies + the ready hook, no pool yet.
run "step1_no_warm_pool_by_default" {
  command = plan
  variables {
    max_boxes  = 2
    max_size   = 2
    slot_hosts = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
  }
  assert {
    condition     = !var.warm_pool && output.autoscale.on && !output.autoscale.warm_pool && length(aws_autoscaling_group.box.warm_pool) == 0
    error_message = "warm_pool defaults to false: no warm pool in the first apply"
  }
  assert {
    condition     = length(aws_autoscaling_lifecycle_hook.ready) == 1 && length(aws_autoscaling_policy.out_slots) == 1 && length(aws_autoscaling_policy.in_slots) == 1
    error_message = "step 1 still creates the ready hook and the policies"
  }
}

# The desired count is NOT managed once the ASG scales itself (an apply would otherwise reset a loaded region).
# The runs share ONE state: the group already exists with desired 1 (one_box_no_autoscale applied it; three_autoscale
# left it null). Here the variable says 2 — an unmanaged desired_capacity KEEPS the existing 1, exactly what a loaded
# region needs from an apply. (Passing var.desired_capacity would make it 2: seen failing that way.)
run "autoscale_desired_unmanaged" {
  command = apply
  variables {
    max_boxes        = 2
    max_size         = 2
    desired_capacity = 2
    slot_hosts       = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
  }
  assert {
    condition     = output.autoscale.on && aws_autoscaling_group.box.desired_capacity == 1
    error_message = "max_size 2: an apply keeps the group's desired count (1), never the variable's 2 (the policies own it)"
  }
}

# V2's rehearsal figure (tx 1000 Mb/s a stream): 4 slots per box, the reserve's floor of 3.
run "rehearsal_costs" {
  command = plan
  variables {
    max_boxes   = 2
    max_size    = 2
    slot_hosts  = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
    stream_cost = { tx_mbps = 1000, cpu_pct = 0.55, mem_pct = 0.25 }
  }
  assert {
    condition     = output.autoscale.slots_per_box == 4 && output.autoscale.reserve == 3 && aws_cloudwatch_metric_alarm.out_slots[0].threshold == 3 && aws_cloudwatch_metric_alarm.in_slots[0].threshold == 7
    error_message = "tx 1000 → 4 slots, reserve 3, in threshold 7"
  }
}

run "scale_in_tuned_no_warm_pool" {
  command = plan
  variables {
    max_boxes         = 2
    max_size          = 2
    slot_hosts        = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
    scale_in_minutes  = 45
    scale_in_cooldown = 3600
    warm_pool         = false
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.in_slots[0].evaluation_periods == 45 && aws_autoscaling_policy.in_slots[0].cooldown == 3600
    error_message = "scale_in_minutes / scale_in_cooldown reach the in alarm / policy"
  }
  assert {
    condition     = length(aws_autoscaling_group.box.warm_pool) == 0 && length(aws_autoscaling_lifecycle_hook.ready) == 1 && !output.autoscale.warm_pool
    error_message = "warm_pool false: no warm pool, the ready hook stays (cold launches complete it too)"
  }
}

# ---- refusals ---------------------------------------------------------------------------------------------------------
run "no_slot_per_box_refused" {
  command = plan
  variables {
    max_boxes   = 2
    max_size    = 2
    slot_hosts  = ["stream-euc1-1.gkoi.com", "stream-euc1-2.gkoi.com"]
    stream_cost = { tx_mbps = 5000, cpu_pct = 0.55, mem_pct = 0.25 }
  }
  expect_failures = [aws_autoscaling_group.box]
}

run "zero_cost_refused" {
  command = plan
  variables {
    stream_cost = { tx_mbps = 0, cpu_pct = 0.55, mem_pct = 0.25 }
  }
  expect_failures = [var.stream_cost]
}

run "scale_in_minutes_bounds" {
  command = plan
  variables {
    scale_in_minutes = 2
  }
  expect_failures = [var.scale_in_minutes]
}
