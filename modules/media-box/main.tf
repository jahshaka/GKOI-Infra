# One region's GKOI media box (PLAN-AWS-MIGRATION-PROD2-V1 P5): an ASG of ONE EC2 instance (min/max from the stack),
# its Elastic IP (stable for DNS; the box associates it to itself at boot), two security groups (the public ingest +
# the private engine ports; the media origin's 443), an instance role under /gkoi/, the box's config in SSM, the
# rehearsal DNS records and a few alarms. What runs ON the box is envs/prod2/media/box/ (README there).
#
# Ports — copied from the Lightsail media box (2026-11-11: `docker ps` + its firewall; that box was retired 2026-11-17), pool i = 0..pool_count-1:
#   public   tcp (i+1)1936  RTMPS ingest (MediaMTX terminates TLS)       11936, 21936
#            udp 8189+100·i WebRTC ICE (WHIP publish, WHEP preview)      8189, 8289
#            tcp 8189+100·i WebRTC ICE-TCP, the same numbers (SPEC-PLATFORM-STREAM-QUICK-WINS-V1 Q13: browsers on
#                           UDP-blocking networks; a list of its OWN, public_ice_tcp — never public_tcp, whose first
#                           element is the Route 53 health check's port)                          8189, 8289
#            udp (i+1)8890  SRT ingest — ONLY with srt_enabled (1.1.8)    18890, 28890
#            tcp 443       media origin (CloudFront → /r/<slug>/…)      SG `-origin`: CloudFront's prefix list
#   private  tcp (i+1)8888  LL-HLS, (i+1)8889 WHIP/WHEP signalling, (i+1)9997 control API — for the engine api/worker
#            (the api proxies watch/WHIP/WHEP and reads readiness at the pool's apiHost; DOCKER-USER on the old box
#            allowed only the control box — here the SG does it: the home ECS tasks only)
#   NOT open: plain RTMP (i+1)1935 (published by compose as on the old box, which closed it in its firewall too),
#             22 (SSM only), 80.

terraform {
  required_version = ">= 1.9.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 6.0"
    }
  }
}

locals {
  name  = "gkoi-prod2-media-${var.key}"
  pools = range(var.pool_count)

  public_tcp  = [for i in local.pools : (i + 1) * 10000 + 1936]
  public_udp  = [for i in local.pools : 8189 + 100 * i]
  public_srt  = var.srt_enabled ? [for i in local.pools : (i + 1) * 10000 + 8890] : []
  private_tcp = flatten([for i in local.pools : [(i + 1) * 10000 + 8888, (i + 1) * 10000 + 8889, (i + 1) * 10000 + 9997]])

  # Q13: ICE-TCP beside the UDP ICE port — the SAME numbers. A list of its own: public_tcp feeds the Route 53 health
  # check's port (public_tcp[0], below) and must keep RTMPS first.
  public_ice_tcp = [for i in local.pools : 8189 + 100 * i]

  tags = {
    Name         = local.name
    "gkoi-media" = var.key
    role         = "media"
  }

  # ---- SPEC-MEDIA-MULTI-SERVER-V1: address slots (every map/list below is EMPTY at max_boxes = 1) ----------------
  multi           = var.max_boxes > 1
  slot_keys       = local.multi ? [for k in range(1, var.max_boxes + 1) : tostring(k)] : []
  extra_slot_keys = local.multi ? [for k in range(2, var.max_boxes + 1) : tostring(k)] : []
  # slot k → its EIP (slot 1 = aws_eip.this, the address the region has today)
  slots = local.multi ? merge(
    { "1" = { allocation_id = aws_eip.this.allocation_id, public_ip = aws_eip.this.public_ip } },
    { for k, e in aws_eip.slot : k => { allocation_id = e.allocation_id, public_ip = e.public_ip } },
  ) : {}
  slot_host = local.multi ? { for i, h in var.slot_hosts : tostring(i + 1) => h } : {}
  # The allocations the box may associate to itself (IAM OwnEip): today's one, or every slot.
  eip_allocation_ids = local.multi ? [for k in local.slot_keys : local.slots[k].allocation_id] : [aws_eip.this.allocation_id]
  weighted_on        = local.multi && var.weighted_dns
  weighted = local.weighted_on ? {
    for p in setproduct(var.weighted_records, local.slot_keys) : "${p[0]}#${p[1]}" => { name = p[0], slot = p[1] }
  } : {}
  pool_hls = [for i in local.pools : (i + 1) * 10000 + 8888]

  # ---- SPEC-MEDIA-AUTOSCALING-AWS-V1: EC2 Auto Scaling (every resource / key below is ABSENT at max_size = 1) -------
  autoscale = var.max_size > 1
  hard_stop = { tx_mbps = 4250, cpu_pct = 85, mem_pct = 90 } # 85 % of the 5 Gb/s internet cap; CPU; memory
  clear     = { tx_mbps = 4000, cpu_pct = 80, mem_pct = 85 } # the FULL flag clears below all three
  # §2.1: one box's stream slots (the resource that binds first) and the region's reserve.
  slots_per_box = floor(min(
    local.hard_stop.tx_mbps / var.stream_cost.tx_mbps,
    (local.hard_stop.cpu_pct - var.box_base.cpu_pct) / var.stream_cost.cpu_pct,
    (local.hard_stop.mem_pct - var.box_base.mem_pct) / var.stream_cost.mem_pct,
  ))
  reserve = max(3, ceil(0.10 * local.slots_per_box))
  # The CPU alarms (region average + hottest box): 75 % today; at the hard stop (85) once the boxes run near 80 by design.
  cpu_alarm_pct = local.autoscale ? 85 : 75
}

data "aws_ssm_parameter" "ami" {
  name = var.ami_ssm_parameter
}

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

# --- security groups ---------------------------------------------------------------------------------------------

resource "aws_security_group" "box" {
  name        = local.name
  description = "GKOI media box ${var.key}: public ingest (RTMPS, WebRTC ICE) + the engine private pool ports"
  vpc_id      = var.vpc_id
  tags        = { Name = local.name }
}

resource "aws_vpc_security_group_ingress_rule" "rtmps" {
  for_each          = toset([for p in local.public_tcp : tostring(p)])
  security_group_id = aws_security_group.box.id
  description       = "RTMPS ingest (pool ${floor(tonumber(each.value) / 10000) - 1})"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "ice" {
  for_each          = toset([for p in local.public_udp : tostring(p)])
  security_group_id = aws_security_group.box.id
  description       = "WebRTC ICE/UDP (pool ${floor((tonumber(each.value) - 8189) / 100)})"
  ip_protocol       = "udp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
}

# WebRTC ICE-TCP (SPEC-PLATFORM-STREAM-QUICK-WINS-V1 Q13): the pool's ICE port over TCP, the same number — the
# fallback a browser on a UDP-blocking network connects through (the box has no host firewall: this SG is the gate).
resource "aws_vpc_security_group_ingress_rule" "ice_tcp" {
  for_each          = toset([for p in local.public_ice_tcp : tostring(p)])
  security_group_id = aws_security_group.box.id
  description       = "WebRTC ICE/TCP (pool ${floor((tonumber(each.value) - 8189) / 100)})"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
}

# SRT ingest (SPEC-ONE-INGEST-ADDRESS-V1 §14.2): the pool's :8890/udp published as (i+1)8890 — only with srt_enabled.
resource "aws_vpc_security_group_ingress_rule" "srt" {
  for_each          = toset([for p in local.public_srt : tostring(p)])
  security_group_id = aws_security_group.box.id
  description       = "SRT ingest (pool ${floor(tonumber(each.value) / 10000) - 1})"
  ip_protocol       = "udp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = "0.0.0.0/0"
}

# The engine api / worker → the pools' HLS, WHIP/WHEP signalling and control API (RELAY registration's apiHost).
resource "aws_vpc_security_group_ingress_rule" "engine_sg" {
  for_each                     = var.is_home ? toset([for p in local.private_tcp : tostring(p)]) : toset([])
  security_group_id            = aws_security_group.box.id
  description                  = "Engine ECS tasks to pool port ${each.value}"
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  referenced_security_group_id = var.ecs_tasks_security_group_id
}

resource "aws_vpc_security_group_ingress_rule" "engine_cidr" {
  for_each          = var.is_home ? toset([]) : toset([for p in local.private_tcp : tostring(p)])
  security_group_id = aws_security_group.box.id
  description       = "Engine (home VPC, peered) to pool port ${each.value}"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.value)
  to_port           = tonumber(each.value)
  cidr_ipv4         = var.home_cidr
}

# A5 between the boxes of one region (max_boxes > 1): a box's origin proxies a sibling's session to its private HLS port.
resource "aws_vpc_security_group_ingress_rule" "pool_hls_self" {
  for_each                     = local.multi ? toset([for p in local.pool_hls : tostring(p)]) : toset([])
  security_group_id            = aws_security_group.box.id
  description                  = "Sibling media box (same region, A5 cross-box origin) to pool HLS ${each.value}"
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value)
  to_port                      = tonumber(each.value)
  referenced_security_group_id = aws_security_group.box.id
}

# The origin's /probe listener (container 8444 → host 8443), world-open. OFF: release gate (SPEC-MEDIA-SCALING-V1 §9
# addendum — the probe moves into its own container before this opens).
resource "aws_vpc_security_group_ingress_rule" "probe" {
  count             = var.probe_port ? 1 : 0
  security_group_id = aws_security_group.box.id
  description       = "Browser region probe (media origin /probe, tcp 8443)"
  ip_protocol       = "tcp"
  from_port         = 8443
  to_port           = 8443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "box_all" {
  security_group_id = aws_security_group.box.id
  description       = "All egress (Valkey + the engine over peering, ECR, S3, Secrets Manager, SSM, LetsEncrypt, the platforms)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}

# The media origin's 443 in its own SG: CloudFront's origin-facing prefix list weighs ~55 rules on its own.
resource "aws_security_group" "origin" {
  name        = "${local.name}-origin"
  description = "GKOI media box ${var.key}: the regional live origin (443) for CloudFront live.gkoi.com"
  vpc_id      = var.vpc_id
  tags        = { Name = "${local.name}-origin" }
}

resource "aws_vpc_security_group_ingress_rule" "origin_cloudfront" {
  count             = var.origin_open_to_world ? 0 : 1
  security_group_id = aws_security_group.origin.id
  description       = "CloudFront origin-facing to media origin"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
}

resource "aws_vpc_security_group_ingress_rule" "origin_world" {
  count             = var.origin_open_to_world ? 1 : 0
  security_group_id = aws_security_group.origin.id
  description       = "Anyone to media origin (the X-Origin-Verify lock is the gate)"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_ingress_rule" "origin_extra" {
  for_each          = var.origin_open_to_world ? toset([]) : toset(var.origin_ingress_cidrs)
  security_group_id = aws_security_group.origin.id
  description       = "Rehearsal tester to media origin"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  cidr_ipv4         = each.value
}

# --- the Elastic IP (the box associates it to itself: phase eip of media-bootstrap.sh) ------------------------

# Slot 1 (max_boxes > 1) is THIS resource: same address, never replaced — only the slot tag is added.
resource "aws_eip" "this" {
  domain = "vpc"
  tags   = merge(local.tags, { Name = local.name }, local.multi ? { "gkoi-media-slot" = "1" } : {})
}

# Slots 2..max_boxes (phase eip claims the first free slot at boot, without --allow-reassociation).
resource "aws_eip" "slot" {
  for_each = toset(local.extra_slot_keys)
  domain   = "vpc"
  tags     = merge(local.tags, { Name = "${local.name}-s${each.key}", "gkoi-media-slot" = each.key })
}

# --- IAM ---------------------------------------------------------------------------------------------------------

data "aws_iam_policy_document" "assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "box" {
  name                 = local.name
  path                 = "/gkoi/"
  assume_role_policy   = data.aws_iam_policy_document.assume.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.box.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "cwagent" {
  role       = aws_iam_role.box.name
  policy_arn = "arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"
}

data "aws_iam_policy_document" "box" {
  statement {
    sid       = "EcrAuth"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid       = "EcrPull"
    actions   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
    resources = [for r in var.ecr_repositories : "arn:aws:ecr:${var.region}:${var.account_id}:repository/${r}"]
  }
  statement {
    sid       = "OwnSecrets"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = var.secret_arns
  }
  statement {
    sid       = "OwnConfig"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.config.arn]
  }
  statement {
    sid       = "Bundle"
    actions   = ["s3:GetObject"]
    resources = var.bundle_object_arns
  }
  statement {
    sid       = "RecordingsBuckets"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:ListBucketMultipartUploads"]
    resources = [for b in var.recordings_buckets : "arn:aws:s3:::${b}"]
  }
  statement {
    sid       = "RecordingsObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]
    resources = [for b in var.recordings_buckets : "arn:aws:s3:::${b}/*"]
  }
  # Its own EIP onto itself — both resources carry the tag gkoi-media=<key> (the launch template tags the instance).
  statement {
    sid       = "OwnEip"
    actions   = ["ec2:AssociateAddress"]
    resources = concat(["arn:aws:ec2:${var.region}:${var.account_id}:instance/*"], [for a in local.eip_allocation_ids : "arn:aws:ec2:${var.region}:${var.account_id}:elastic-ip/${a}"])
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/gkoi-media"
      values   = [var.key]
    }
  }
  statement {
    sid       = "EipRead"
    actions   = ["ec2:DescribeAddresses"]
    resources = ["*"]
  }
  # + SetInstanceHealth: a box whose first boot failed after every re-run marks ITSELF Unhealthy (box/user-data.sh.tftpl)
  statement {
    sid       = "OwnLifecycle"
    actions   = ["autoscaling:CompleteLifecycleAction", "autoscaling:RecordLifecycleActionHeartbeat", "autoscaling:SetInstanceHealth"]
    resources = ["arn:aws:autoscaling:${var.region}:${var.account_id}:autoScalingGroup:*:autoScalingGroupName/${local.name}"]
  }
  # Let's Encrypt DNS-01 (certbot --dns-route53 with the instance role): TXT records _acme-challenge.<its names> only.
  statement {
    sid       = "Dns01Lookup"
    actions   = ["route53:ListHostedZones", "route53:GetChange"]
    resources = ["*"]
  }
  statement {
    sid       = "Dns01ChallengeRecordsOnly"
    actions   = ["route53:ChangeResourceRecordSets"]
    resources = ["arn:aws:route53:::hostedzone/${var.zone_id}"]
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsNormalizedRecordNames"
      values   = [for n in var.acme_names : "_acme-challenge.${n}"]
    }
    condition {
      test     = "ForAllValues:StringEquals"
      variable = "route53:ChangeResourceRecordSetsRecordTypes"
      values   = ["TXT"]
    }
  }
  # max_boxes > 1: the region's certificate cache (one lineage per slot, restored at boot — README).
  dynamic "statement" {
    for_each = local.multi ? [1] : []
    content {
      sid       = "CertCacheList"
      actions   = ["s3:ListBucket"]
      resources = [aws_s3_bucket.certs[0].arn]
      condition {
        test     = "StringLike"
        variable = "s3:prefix"
        values   = ["slots/*"]
      }
    }
  }
  dynamic "statement" {
    for_each = local.multi ? [1] : []
    content {
      sid       = "CertCacheObjects"
      actions   = ["s3:GetObject", "s3:PutObject"]
      resources = ["${aws_s3_bucket.certs[0].arn}/slots/*"]
    }
  }
  # max_size > 1: the media agent publishes FreeSlots (spec §2.1) — explicit, so we do not lean on what the managed
  # CloudWatchAgentServerPolicy happens to contain. PutMetricData has no resource-level permission; the namespace
  # condition is the scope.
  dynamic "statement" {
    for_each = local.autoscale ? [1] : []
    content {
      sid       = "FreeSlotsMetric"
      actions   = ["cloudwatch:PutMetricData"]
      resources = ["*"]
      condition {
        test     = "StringEquals"
        variable = "cloudwatch:namespace"
        values   = ["GKOI/Media"]
      }
    }
  }
}

resource "aws_iam_role_policy" "box" {
  name   = "media-box"
  role   = aws_iam_role.box.id
  policy = data.aws_iam_policy_document.box.json
}

resource "aws_iam_instance_profile" "box" {
  name = local.name
  path = "/gkoi/"
  role = aws_iam_role.box.name
}

# --- the box's configuration (non-secret; secrets are named by ARN and read on the box) ------------------------

resource "aws_ssm_parameter" "config" {
  name        = "/gkoi/prod2/media/${var.key}/config"
  description = "GKOI media box ${var.key}: the bootstrap's configuration (no secrets)"
  type        = "String"
  tier        = "Intelligent-Tiering"
  value = jsonencode(merge(var.config, {
    eip_allocation_id = aws_eip.this.allocation_id
    eip_public_ip     = aws_eip.this.public_ip
    asg_name          = local.name
    lifecycle_hook    = "drain"
    },
    # ABSENT at max_boxes = 1 / probe_port false (the box then behaves exactly as before; the bootstrap reads them with //)
    local.multi ? { slots = [for k in local.slot_keys : { slot = tonumber(k), allocation_id = local.slots[k].allocation_id, public_ip = local.slots[k].public_ip, host = lookup(local.slot_host, k, "") }] } : {},
    local.multi ? { cert_cache = { bucket = one(aws_s3_bucket.certs[*].id), region = var.region, prefix = "slots/" } } : {},
    var.probe_port ? { probe_port = true } : {},
    # max_size > 1 (SPEC-MEDIA-AUTOSCALING-AWS-V1 §4 I2/I3): the launch hook the box completes, the agent's FULL marks
    # and stream costs (its FreeSlots figure). Absent at max_size = 1: the box behaves exactly as before.
    local.autoscale ? { autoscale = {
      launch_hook = "ready"
      asg_name    = local.name
      stream_cost = var.stream_cost
      hard_stop   = local.hard_stop
      clear       = local.clear
    } } : {},
  ))
}

# --- the certificate cache (max_boxes > 1): one lineage per slot, so a scale-up issues nothing ---------------------
# A box restores its slot's lineage at boot (phase certs), renews only near expiry, and writes the lineage back after an
# issue / renewal (cert-hook.sh). Private keys: SSE, no public access, TLS only, no versions kept.

resource "aws_s3_bucket" "certs" {
  count  = local.multi ? 1 : 0
  bucket = "${local.name}-certs-${var.account_id}"
  tags   = { Name = "${local.name}-certs" }
}

resource "aws_s3_bucket_public_access_block" "certs" {
  count                   = local.multi ? 1 : 0
  bucket                  = aws_s3_bucket.certs[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "certs" {
  count  = local.multi ? 1 : 0
  bucket = aws_s3_bucket.certs[0].id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "certs" {
  count  = local.multi ? 1 : 0
  bucket = aws_s3_bucket.certs[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

data "aws_iam_policy_document" "certs_bucket" {
  count = local.multi ? 1 : 0
  statement {
    sid       = "TlsOnly"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.certs[0].arn, "${aws_s3_bucket.certs[0].arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "certs" {
  count      = local.multi ? 1 : 0
  bucket     = aws_s3_bucket.certs[0].id
  policy     = data.aws_iam_policy_document.certs_bucket[0].json
  depends_on = [aws_s3_bucket_public_access_block.certs]
}

# --- launch template + ASG ---------------------------------------------------------------------------------------

resource "aws_launch_template" "box" {
  name                   = local.name
  description            = "GKOI media box ${var.key} (Ubuntu 24.04, Docker, media-bootstrap.sh)"
  image_id               = data.aws_ssm_parameter.ami.insecure_value
  instance_type          = var.instance_type
  update_default_version = true
  user_data              = base64encode(var.user_data)

  iam_instance_profile {
    arn = aws_iam_instance_profile.box.arn
  }

  # IMDSv2 only; hop limit 2 so the containers (the media agent's S3 client: the default credential chain) reach it.
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
    instance_metadata_tags      = "disabled"
  }

  network_interfaces {
    device_index                = 0
    associate_public_ip_address = true # until the bootstrap moves the EIP onto it (then the EIP is the public address)
    delete_on_termination       = true
    security_groups             = [aws_security_group.box.id, aws_security_group.origin.id]
  }

  # max_size > 1: 1-minute EC2 metrics (the NetworkOut / CPU target-tracking safety nets). Absent = today (5-minute).
  dynamic "monitoring" {
    for_each = local.autoscale ? [1] : []
    content {
      enabled = true
    }
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size           = var.root_volume_gib
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = local.tags
  }

  tag_specifications {
    resource_type = "volume"
    tags          = local.tags
  }

  tags = { Name = local.name }
}

resource "aws_autoscaling_group" "box" {
  name     = local.name
  min_size = var.min_size
  max_size = var.max_size
  # max_size > 1: the policies own the desired count — an apply must never reset it (it would scale a loaded region
  # down to the variable; the removed engine FORCE N is replaced by min_size: spec §9 Q3). null = not managed here.
  desired_capacity          = local.autoscale ? null : var.desired_capacity
  vpc_zone_identifier       = var.public_subnet_ids
  health_check_type         = "EC2"
  health_check_grace_period = 900
  default_cooldown          = 300
  wait_for_capacity_timeout = "0" # an apply never waits on the bootstrap (it takes minutes; README "Bring one region up")
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity", "GroupTerminatingInstances", "GroupPendingInstances"]
  # max_size > 1 (spec §2.3): a new box counts toward the group's metrics after 3 minutes; no AZ rebalance (it would
  # launch + drain boxes for no load reason). null = unset, as today.
  default_instance_warmup = local.autoscale ? 180 : null
  suspended_processes     = local.autoscale ? ["AZRebalance"] : null

  # max_size > 1 (spec §2.3, PO 12-08 Q8): every free address slot keeps a STOPPED, initialised box (pool size =
  # max_size - desired: max_group_prepared_capacity left at its default). A box going back on scale-in is terminated,
  # never re-warmed (its streams' state). The `ready` launch hook (below) holds each one until the box completes it.
  dynamic "warm_pool" {
    for_each = local.autoscale && var.warm_pool ? [1] : []
    content {
      pool_state = "Stopped"
      min_size   = 0
      instance_reuse_policy {
        reuse_on_scale_in = false
      }
    }
  }

  launch_template {
    id      = aws_launch_template.box.id
    version = aws_launch_template.box.latest_version
  }

  # The drain on scale-in / replacement: box/lifecycle-watch.sh sees Terminating:Wait in IMDS, drains the box through the
  # agent, waits for idle (heartbeats) and completes with CONTINUE. Timeout default CONTINUE: a dead box never blocks.
  initial_lifecycle_hook {
    name                 = "drain"
    lifecycle_transition = "autoscaling:EC2_INSTANCE_TERMINATING"
    default_result       = "CONTINUE"
    heartbeat_timeout    = var.lifecycle_heartbeat_seconds
  }

  dynamic "tag" {
    for_each = local.tags
    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = false # the launch template tags the instance
    }
  }

  depends_on = [aws_ssm_parameter.config] # the box reads it at boot (and, through it, the uploaded bundle)

  lifecycle {
    precondition {
      condition     = var.max_size <= var.max_boxes
      error_message = "${var.key}: max_size ${var.max_size} > max_boxes ${var.max_boxes} — a box beyond the address slots would fail its boot (phase eip: no free slot)."
    }
    precondition {
      condition     = !local.multi || length(var.slot_hosts) == var.max_boxes
      error_message = "${var.key}: max_boxes ${var.max_boxes} needs one slot host per slot (slot_hosts has ${length(var.slot_hosts)})."
    }
    precondition {
      condition     = !local.multi || local.auto_on
      error_message = "${var.key}: max_boxes > 1 needs auto_host (each slot's health check reads its IngestAccepting alarm)."
    }
    precondition {
      condition     = !var.weighted_dns || (local.multi && length(var.weighted_records) > 0)
      error_message = "${var.key}: weighted_dns needs max_boxes > 1 and the names to weight (weighted_records)."
    }
    precondition {
      condition     = !local.autoscale || local.slots_per_box >= 1
      error_message = "${var.key}: stream_cost / box_base leave ${local.slots_per_box} stream slots per box — autoscaling (max_size > 1) needs at least 1."
    }
  }

  # No instance_refresh block: with ONE EIP a new box would take the address from a live one. With slots (max_boxes > 1)
  # it becomes possible (the terminate hook drains) — left for a later step (SPEC-MEDIA-MULTI-SERVER-V1 §2.6). An image
  # release never replaces a box (box/roll.sh, in place, one box at a time: SSM --max-concurrency 1).
}

# =================================================================================================================
# SPEC-MEDIA-AUTOSCALING-AWS-V1 §2.2 / §2.3 — the ASG scales itself. Everything below exists only at max_size > 1.
# The box PUSHES FreeSlots (GKOI/Media, AutoScalingGroupName, 10 s); AWS's alarms judge it. When several policies fire,
# the largest capacity wins, and the three safety nets cannot scale in: they never fight the slot policies.
# =================================================================================================================

# The launch hook: a box (cold, entering the warm pool, or leaving it) is held until it completes `ready` itself
# (media-bootstrap.sh: after the warm init, or after resume + `check`). A box that cannot get ready times out to
# ABANDON and is replaced. A separate resource: initial_lifecycle_hook applies only when a group is CREATED.
# (Its ASG reference orders it after the group; the group itself waits for the config parameter, which waits for the
# box bundle's uploads — the stack's config.bundle.uploaded.)
resource "aws_autoscaling_lifecycle_hook" "ready" {
  count                  = local.autoscale ? 1 : 0
  name                   = "ready"
  autoscaling_group_name = aws_autoscaling_group.box.name
  lifecycle_transition   = "autoscaling:EC2_INSTANCE_LAUNCHING"
  default_result         = "ABANDON"
  heartbeat_timeout      = 1800
}

# out-slots (primary): +1 box when the region's free stream slots drop below the reserve in 2 of 3 ten-second periods.
# Missing data = notBreaching (the safety nets cover a missing figure); a late datapoint can only add a box early.
resource "aws_autoscaling_policy" "out_slots" {
  count                     = local.autoscale ? 1 : 0
  name                      = "${local.name}-out-slots"
  autoscaling_group_name    = aws_autoscaling_group.box.name
  policy_type               = "StepScaling"
  adjustment_type           = "ChangeInCapacity"
  estimated_instance_warmup = 180
  step_adjustment {
    scaling_adjustment          = 1
    metric_interval_upper_bound = 0 # below the threshold (a LessThan alarm's breach is negative)
  }
}

resource "aws_cloudwatch_metric_alarm" "out_slots" {
  count               = local.autoscale ? 1 : 0
  alarm_name          = "${local.name}-free-slots-low"
  alarm_description   = "Media ${var.key}: fewer than ${local.reserve} free stream slots in the region (2 of 3 x 10 s) — add a box (out-slots)"
  namespace           = "GKOI/Media"
  metric_name         = "FreeSlots"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.box.name }
  statistic           = "Sum"
  period              = 10
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = local.reserve
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_autoscaling_policy.out_slots[0].arn]
}

# in-slots: -1 box after a whole box's worth of slots (+ the reserve) has been free for scale_in_minutes in a row.
# SIMPLE scaling: it takes no new alarm until its activity — including the terminate hook's drain — and its cooldown
# are over, so boxes leave one at a time, slowly. Missing data never scales in.
resource "aws_autoscaling_policy" "in_slots" {
  count                  = local.autoscale ? 1 : 0
  name                   = "${local.name}-in-slots"
  autoscaling_group_name = aws_autoscaling_group.box.name
  policy_type            = "SimpleScaling"
  adjustment_type        = "ChangeInCapacity"
  scaling_adjustment     = -1
  cooldown               = var.scale_in_cooldown
}

resource "aws_cloudwatch_metric_alarm" "in_slots" {
  count               = local.autoscale ? 1 : 0
  alarm_name          = "${local.name}-free-slots-high"
  alarm_description   = "Media ${var.key}: more than ${local.slots_per_box + local.reserve} free stream slots (a box + the reserve) for ${var.scale_in_minutes} minutes — remove one box (in-slots; the terminate hook drains it)"
  evaluation_periods  = var.scale_in_minutes
  datapoints_to_alarm = var.scale_in_minutes
  threshold           = local.slots_per_box + local.reserve
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_autoscaling_policy.in_slots[0].arn]
  metric_query {
    id = "m1"
    metric {
      namespace   = "GKOI/Media"
      metric_name = "FreeSlots"
      dimensions  = { AutoScalingGroupName = aws_autoscaling_group.box.name }
      stat        = "Sum"
      period      = 60
    }
  }
  metric_query {
    id          = "e1"
    expression  = "m1 / 6" # six 10-second reports per minute → the region's free slots
    label       = "FreeSlots (per 10 s, minute average)"
    return_data = true
  }
}

# The safety nets (scale-in OFF): they act only when FreeSlots is missing (agent down, PutMetricData failing) — FreeSlots
# is computed from the same CPU / network / memory and trips first below each hard stop.
resource "aws_autoscaling_policy" "cpu_net" {
  count                     = local.autoscale ? 1 : 0
  name                      = "${local.name}-cpu-net"
  autoscaling_group_name    = aws_autoscaling_group.box.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 180
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value     = 80
    disable_scale_in = true
  }
}

# 0.8 x 5 Gb/s = 4 Gb/s = 3.0e10 bytes per 60 s (detailed monitoring: the launch template's `monitoring`). UNVERIFIED:
# the unit of ASGAverageNetworkOut as AWS defines it (bytes per instance per period) — the spec's V2 checks it.
resource "aws_autoscaling_policy" "net_net" {
  count                     = local.autoscale ? 1 : 0
  name                      = "${local.name}-net-net"
  autoscaling_group_name    = aws_autoscaling_group.box.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 180
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageNetworkOut"
    }
    target_value     = 30000000000
    disable_scale_in = true
  }
}

# The CloudWatch agent's mem_used_percent, aggregated by AutoScalingGroupName (box/cloudwatch-agent.json.tmpl).
resource "aws_autoscaling_policy" "mem_net" {
  count                     = local.autoscale ? 1 : 0
  name                      = "${local.name}-mem-net"
  autoscaling_group_name    = aws_autoscaling_group.box.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 180
  target_tracking_configuration {
    customized_metric_specification {
      namespace   = "GKOI/Media"
      metric_name = "mem_used_percent"
      statistic   = "Average"
      metric_dimension {
        name  = "AutoScalingGroupName"
        value = aws_autoscaling_group.box.name
      }
    }
    target_value     = 85
    disable_scale_in = true
  }
}

# --- DNS: the rehearsal names always; the live names only when the stack is told to take them over ------------

resource "aws_route53_record" "rehearsal" {
  for_each = toset(var.rehearsal_records)
  zone_id  = var.zone_id
  name     = each.value
  type     = "A"
  ttl      = 60
  records  = [aws_eip.this.public_ip]
}

# A LIVE name (stream.gkoi.com, origin-live-<slug>.gkoi.com …) taken over in the window: allow_overwrite adopts the
# existing record. prevent_destroy: turning manage_live_records off (or a destroy) must never DELETE a live name —
# the plan stops; roll the record back by hand, then `terraform state rm` it (README "Rollback").
resource "aws_route53_record" "live" {
  for_each        = toset(var.live_records)
  zone_id         = var.zone_id
  name            = each.value
  type            = "A"
  ttl             = 60
  records         = [aws_eip.this.public_ip]
  allow_overwrite = true
  lifecycle {
    prevent_destroy = true
  }
}

# max_boxes > 1: each slot's static name (stream-<key>-<k>) — the one exact box (the engine's boxHost, the ICE host).
resource "aws_route53_record" "slot" {
  for_each = local.slot_host
  zone_id  = var.zone_id
  name     = each.value
  type     = "A"
  ttl      = 60
  records  = [local.slots[each.key].public_ip]
}

# weighted_dns (the window step after the manual change batch, README): the region's live stream + origin names as one
# weighted record per slot, each on its slot's calculated health check — a draining / full / dead box leaves the name by
# itself; the region stays while one box accepts. prevent_destroy like the live names.
resource "aws_route53_record" "weighted" {
  for_each        = local.weighted
  zone_id         = var.zone_id
  name            = each.value.name
  type            = "A"
  ttl             = 60
  records         = [local.slots[each.value.slot].public_ip]
  set_identifier  = "${var.key}-s${each.value.slot}"
  health_check_id = aws_route53_health_check.slot[each.value.slot].id
  weighted_routing_policy {
    weight = 1
  }
  lifecycle {
    prevent_destroy = true
  }
}

# --- alarms (the region's gkoi-ops-alerts) -------------------------------------------------------------------------

resource "aws_cloudwatch_metric_alarm" "in_service" {
  alarm_name          = "${local.name}-not-in-service"
  alarm_description   = "Media ${var.key}: fewer in-service boxes than the ASG minimum for 10 minutes"
  namespace           = "AWS/AutoScaling"
  metric_name         = "GroupInServiceInstances"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.box.name }
  statistic           = "Minimum"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.min_size
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
}

# A box whose first boot still failed after the user-data's re-runs (box/user-data.sh.tftpl) sends BootstrapFailed = 1
# once, then is replaced (Unhealthy) or — holding a certificate it issued — stays for a human. Either way: tell someone.
resource "aws_cloudwatch_metric_alarm" "bootstrap_failed" {
  alarm_name          = "${local.name}-bootstrap-failed"
  alarm_description   = "Media ${var.key}: a box's first-boot bootstrap failed after every re-run (/var/log/gkoi-media-bootstrap.log on the box)"
  namespace           = "GKOI/Media"
  metric_name         = "BootstrapFailed"
  dimensions          = { AutoScalingGroupName = local.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu" {
  alarm_name          = "${local.name}-cpu-high"
  alarm_description   = local.autoscale ? "Media ${var.key}: CPU above 85 % (the hard stop) for 15 minutes — the boxes run near 80 by design (autoscaling)" : "Media ${var.key}: CPU above 75 % for 15 minutes (the per-box stream capacity is untested — plan §5.5)"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.box.name }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 3
  threshold           = local.cpu_alarm_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
}

# max_boxes > 1: the HOTTEST box, not the ASG average (one hot box no longer hides behind a cool one). A Metrics
# Insights alarm, one contributor per instance, on the CloudWatch agent's per-instance cpu series (GKOI/Media,
# dimensions AutoScalingGroupName + InstanceId + cpu — box/cloudwatch-agent.json.tmpl).
resource "aws_cloudwatch_metric_alarm" "cpu_box" {
  count               = local.multi ? 1 : 0
  alarm_name          = "${local.name}-box-cpu-high"
  alarm_description   = "Media ${var.key}: a box's CPU above ${local.cpu_alarm_pct} % for 15 minutes (per box: GROUP BY InstanceId)"
  evaluation_periods  = 3
  threshold           = local.cpu_alarm_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  metric_query {
    id          = "q1"
    expression  = "SELECT MAX(cpu_usage_active) FROM SCHEMA(\"GKOI/Media\", AutoScalingGroupName, InstanceId, cpu) WHERE AutoScalingGroupName = '${local.name}' GROUP BY InstanceId ORDER BY MAX() DESC"
    period      = 300
    return_data = true
  }
}

resource "aws_cloudwatch_metric_alarm" "status" {
  alarm_name          = "${local.name}-status-check"
  alarm_description   = "Media ${var.key}: EC2 status check failing for 5 minutes"
  namespace           = "AWS/EC2"
  metric_name         = "StatusCheckFailed"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.box.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
}

resource "aws_cloudwatch_metric_alarm" "disk" {
  alarm_name          = "${local.name}-disk-high"
  alarm_description   = "Media ${var.key}: root disk above 80 % (recordings not uploaded yet, images, logs)"
  namespace           = "GKOI/Media"
  metric_name         = "disk_used_percent"
  dimensions          = { AutoScalingGroupName = aws_autoscaling_group.box.name } # box/cloudwatch-agent.json.tmpl aggregates on it
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 2
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
}

# =================================================================================================================
# SPEC-ONE-INGEST-ADDRESS-V1 §14.6 / §14.7 (1.1.8) — everything below exists only when its switch is on.
# =================================================================================================================

locals {
  auto_on    = var.auto_host != ""
  auto_alias = local.weighted_on && var.auto_alias_name != ""
  # The media agent LOGS (it has no CloudWatch client) one line a minute while INGEST_ACCEPTING_METRIC=1:
  #   {"svc":"media-agent","msg":"ingest accepting","metric":"IngestAccepting","value":1,"box":…,"region":…,"reasons":[],"at":…}
  # The CloudWatch agent ships Docker's json-file lines as they are, so each event is Docker's wrapper
  # {"log":"<that line>\n","stream":"stdout","time":…}: the filter reads $.log with a regex (CloudWatch's regex allows no
  # quote character — \W stands for the `","` and `":` between the fields). Two filters, one per value, into ONE metric.
  accepting_filters = {
    "1" = "{ $.log = %IngestAccepting\\W{3}value\\W{2}1\\D% }"
    "0" = "{ $.log = %IngestAccepting\\W{3}value\\W{2}0\\D% }"
  }
}

# --- the IngestAccepting metric: a metric filter on the box's container log group (no code on the box) ------------

resource "aws_cloudwatch_log_metric_filter" "ingest_accepting" {
  for_each       = local.auto_on ? local.accepting_filters : {}
  name           = "${local.name}-ingest-accepting-${each.key}"
  log_group_name = "${var.log_prefix}/container"
  pattern        = each.value
  metric_transformation {
    namespace = "GKOI/Media"
    name      = "IngestAccepting"
    value     = each.key
    unit      = "None"
    # no default_value: a minute with no line must be MISSING (= breaching), never a 0 or a 1 made up here
  }
}

# 1 = this region is a good answer for the automatic name. Missing data = breaching: an agent that stopped logging
# (dead box, dead agent, metric switched off) takes the region out of the latency set.
resource "aws_cloudwatch_metric_alarm" "ingest_accepting" {
  count               = local.auto_on ? 1 : 0
  alarm_name          = "${local.name}-ingest-not-accepting"
  alarm_description   = "Media ${var.key}: IngestAccepting < 1 in 2 of 3 minutes (pool 0 down, draining, restoring, not registered, or its certificate lacks ${var.auto_host} / expires within 7 days) — Route 53 takes the region out of ${var.auto_host}"
  namespace           = "GKOI/Media"
  metric_name         = "IngestAccepting"
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  depends_on          = [aws_cloudwatch_log_metric_filter.ingest_accepting]
}

# max_boxes > 1: the same metric PER SLOT. The box's compose gives the media agent GKOI_MEDIA_SLOT=<k> and Docker's
# json-file driver writes it into every line ("attrs":{"GKOI_MEDIA_SLOT":"<k>"}); these filters publish IngestAccepting
# with a Slot dimension from it. The region-wide filters above stay as they are (the latency member uses them until
# weighted_dns).
resource "aws_cloudwatch_log_metric_filter" "ingest_accepting_slot" {
  for_each       = local.multi && local.auto_on ? local.accepting_filters : {}
  name           = "${local.name}-ingest-accepting-slot-${each.key}"
  log_group_name = "${var.log_prefix}/container"
  pattern        = "${trimsuffix(each.value, " }")} && $.attrs.GKOI_MEDIA_SLOT = \"*\" }"
  metric_transformation {
    namespace  = "GKOI/Media"
    name       = "IngestAccepting"
    value      = each.key
    unit       = "None"
    dimensions = { Slot = "$.attrs.GKOI_MEDIA_SLOT" }
  }
}

resource "aws_cloudwatch_metric_alarm" "ingest_accepting_slot" {
  for_each            = local.multi && local.auto_on ? toset(local.slot_keys) : toset([])
  alarm_name          = "${local.name}-s${each.key}-ingest-not-accepting"
  alarm_description   = "Media ${var.key} slot ${each.key}: IngestAccepting < 1 in 2 of 3 minutes (the box draining / full / down, or no box in the slot) — Route 53 takes the slot out of the region's names"
  namespace           = "GKOI/Media"
  metric_name         = "IngestAccepting"
  dimensions          = { Slot = each.key }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  depends_on          = [aws_cloudwatch_log_metric_filter.ingest_accepting_slot]
}

# --- the Route 53 health checks (global; created through this region's provider) ---------------------------------

resource "aws_route53_health_check" "auto_tcp" {
  count             = local.auto_on ? 1 : 0
  type              = "TCP"
  ip_address        = aws_eip.this.public_ip
  port              = local.public_tcp[0] # pool 0's RTMPS (11936): the automatic entry's port (§14.4)
  request_interval  = 10
  failure_threshold = 3
  regions           = var.health_check_regions
  tags              = { Name = "${local.name}-ingest-tcp" }
}

resource "aws_route53_health_check" "auto_accepting" {
  count                           = local.auto_on ? 1 : 0
  type                            = "CLOUDWATCH_METRIC"
  cloudwatch_alarm_name           = aws_cloudwatch_metric_alarm.ingest_accepting[0].alarm_name
  cloudwatch_alarm_region         = var.region
  insufficient_data_health_status = "Unhealthy"
  tags                            = { Name = "${local.name}-ingest-accepting" }
}

resource "aws_route53_health_check" "auto" {
  count                  = local.auto_on ? 1 : 0
  type                   = "CALCULATED"
  child_health_threshold = 2 # BOTH: the TCP check AND the accepting alarm
  child_healthchecks     = [aws_route53_health_check.auto_tcp[0].id, aws_route53_health_check.auto_accepting[0].id]
  tags                   = { Name = "${local.name}-ingest" }
}

# max_boxes > 1: per slot — TCP on the slot's address AND its IngestAccepting(Slot) alarm.
resource "aws_route53_health_check" "slot_tcp" {
  for_each          = local.multi && local.auto_on ? local.slots : {}
  type              = "TCP"
  ip_address        = each.value.public_ip
  port              = local.public_tcp[0]
  request_interval  = 10
  failure_threshold = 3
  regions           = var.health_check_regions
  tags              = { Name = "${local.name}-s${each.key}-ingest-tcp" }
}

resource "aws_route53_health_check" "slot_accepting" {
  for_each                        = local.multi && local.auto_on ? local.slots : {}
  type                            = "CLOUDWATCH_METRIC"
  cloudwatch_alarm_name           = aws_cloudwatch_metric_alarm.ingest_accepting_slot[each.key].alarm_name
  cloudwatch_alarm_region         = var.region
  insufficient_data_health_status = "Unhealthy"
  tags                            = { Name = "${local.name}-s${each.key}-ingest-accepting" }
}

resource "aws_route53_health_check" "slot" {
  for_each               = local.multi && local.auto_on ? local.slots : {}
  type                   = "CALCULATED"
  child_health_threshold = 2
  child_healthchecks     = [aws_route53_health_check.slot_tcp[each.key].id, aws_route53_health_check.slot_accepting[each.key].id]
  tags                   = { Name = "${local.name}-s${each.key}-ingest" }
}

# --- this region's member of the latency set (IMPORTED after the manual change batch — README) ------------------
# weighted_dns: the member becomes an ALIAS to the region's weighted name with evaluate-target-health (Route 53 answers
# from the region while one weighted record is healthy) — an in-place update of the same record (same set identifier).

resource "aws_route53_record" "auto" {
  count           = local.auto_on && var.auto_latency_record ? 1 : 0
  zone_id         = var.zone_id
  name            = var.auto_host
  type            = "A"
  ttl             = local.auto_alias ? null : 60
  records         = local.auto_alias ? null : [aws_eip.this.public_ip]
  set_identifier  = var.key
  health_check_id = local.auto_alias ? null : aws_route53_health_check.auto[0].id
  latency_routing_policy {
    region = var.region
  }
  dynamic "alias" {
    for_each = local.auto_alias ? [1] : []
    content {
      name                   = var.auto_alias_name
      zone_id                = var.zone_id
      evaluate_target_health = true
    }
  }
  lifecycle {
    prevent_destroy = true
  }
}

# --- certificate renewal / issue failures (certbot's log ships to the bootstrap group: cloudwatch-agent.json.tmpl) --

resource "aws_cloudwatch_log_metric_filter" "cert_failure" {
  count          = var.cert_renewal_alarm ? 1 : 0
  name           = "${local.name}-cert-failure"
  log_group_name = "${var.log_prefix}/bootstrap"
  # certbot: "Failed to renew certificate <name> with error: …" per lineage, "All renewals failed." when none did;
  # media-bootstrap.sh phase certs: "certbot could not issue <host> …" / "certbot could not re-issue <host> …".
  pattern = "?\"Failed to renew certificate\" ?\"All renewals failed\" ?\"certbot could not issue\" ?\"certbot could not re-issue\""
  metric_transformation {
    namespace = "GKOI/Media"
    name      = "CertFailures-${var.key}"
    value     = "1"
    unit      = "Count"
  }
}

resource "aws_cloudwatch_metric_alarm" "cert_failure" {
  count               = var.cert_renewal_alarm ? 1 : 0
  alarm_name          = "${local.name}-cert-failure"
  alarm_description   = "Media ${var.key}: a Let's Encrypt renewal or issue failed (certbot's log in ${var.log_prefix}/bootstrap). Certificates renew 30 days ahead: a failure is days of warning, not an outage."
  namespace           = "GKOI/Media"
  metric_name         = "CertFailures-${var.key}"
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  ok_actions          = var.alarm_topic_arn == null ? [] : [var.alarm_topic_arn]
  depends_on          = [aws_cloudwatch_log_metric_filter.cert_failure]
}
