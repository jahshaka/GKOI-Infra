# envs/loadtest — the THROWAWAY capacity load-test env (SPEC-PLATFORM-STREAM-QUICK-WINS-V1 Q14; operator ruling
# 2026-12-05, the orchestrator's phase-1 DECIDE). Same account as prod, its OWN VPC and state key, sharing nothing with
# prod2 (no remote state read, no peering, no route, no DNS name, no secret). Two instances:
#
#   media  m7i.xlarge (prod's media box size) — bare MediaMTX pools: prod's gkoi/mediamtx image BY THE DIGEST pinned in
#          envs/prod2/releases/mikaido.json, prod's pool.yml + pool-entrypoint.sh from that release's engine commit
#          (pushed by run.sh), a stub auth hook that allows everything ("auth off") and deletes each closed recording
#          segment (the agent's job, minus the upload). No agent, no origin, no engine.
#   load   c7i.2xlarge — the synthetic publishers (the removed rehearsal driver's recipe, see git: a pre-encoded 1080p60 clip looped with
#          -c copy, many in parallel) + the HLS readers (box/hls-reader.py).
#
# Reachable from outside ONLY on tcp 22 from var.operator_cidrs. The media ports are open to the load box's SG only.
# Egress: http/https (apt, Docker Hub is not used, ECR). No S3 bucket, no SSM parameter, no Secrets Manager: user-data
# installs packages and pulls the image; run.sh (from the operator's box, over SSH) does the rest. README.md.

locals {
  name = "gkoi-loadtest"

  # The prod release pin: the SAME mediamtx image (by digest) prod's media boxes run, and the engine commit whose
  # infra/mediamtx/pool.yml + pool-entrypoint.sh run.sh pushes. Read from the file, never from prod2's state.
  release        = jsondecode(file("${path.module}/../prod2/releases/mikaido.json"))
  mtx_digest     = local.release.images.mediamtx.digest
  ecr_registry   = "${var.account_id}.dkr.ecr.${var.region}.amazonaws.com"
  mtx_repository = "gkoi/mediamtx"
  mtx_image      = "${local.ecr_registry}/${local.mtx_repository}@${local.mtx_digest}"

  # Per pool i (b = (i+1)*10000), exactly prod's numbering (media-bootstrap.sh compose_render): RTMP b+1935, RTMPS
  # b+1936, LL-HLS b+8888 (tcp), SRT b+8890 (udp). Opened to the load box's SG only.
  media_ports = flatten([
    for i in range(var.pool_count) : [
      { key = "p${i}-rtmp", proto = "tcp", port = (i + 1) * 10000 + 1935 },
      { key = "p${i}-rtmps", proto = "tcp", port = (i + 1) * 10000 + 1936 },
      { key = "p${i}-hls", proto = "tcp", port = (i + 1) * 10000 + 8888 },
      { key = "p${i}-srt", proto = "udp", port = (i + 1) * 10000 + 8890 },
    ]
  ])
  egress_world = { http = 80, https = 443 }

  az = sort(setintersection(
    toset(data.aws_ec2_instance_type_offerings.media.locations),
    toset(data.aws_ec2_instance_type_offerings.load.locations),
  ))[0]
}

# --- reads (no change anywhere) ------------------------------------------------------------------------------------

# The image must exist in this region's ECR (replicated like prod's): the read ERRORS when the digest is not there, so
# the plan fails here, before anything is made.
data "aws_ecr_image" "mediamtx" {
  repository_name = local.mtx_repository
  image_digest    = local.mtx_digest
}

# Canonical's Ubuntu 24.04 gp3 AMI — the family prod's media boxes boot (their SSM parameter …/24.04/stable/current/…
# names the same image line); read by owner + name, so the box needs no SSM at all.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

data "aws_ec2_instance_type_offerings" "media" {
  location_type = "availability-zone"
  filter {
    name   = "instance-type"
    values = [var.media_instance_type]
  }
}

data "aws_ec2_instance_type_offerings" "load" {
  location_type = "availability-zone"
  filter {
    name   = "instance-type"
    values = [var.load_instance_type]
  }
}

# --- the network: one VPC, one public subnet in ONE AZ (both boxes; intra-AZ private traffic is free) ---------------

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = local.name }
}

# The VPC's default SG, emptied (nothing uses it; no rule = no traffic).
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${local.name}-default-unused" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = local.name }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.vpc_cidr
  availability_zone       = local.az
  map_public_ip_on_launch = true # apt + ECR without a NAT gateway; the SGs admit only operator_cidrs from outside
  tags                    = { Name = "${local.name}-public" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${local.name}-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# --- security groups -------------------------------------------------------------------------------------------------

resource "aws_security_group" "media" {
  name        = "${local.name}-media"
  description = "gkoi loadtest media box: pool ports from the load box only, ssh from the operator only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${local.name}-media" }
}

resource "aws_security_group" "load" {
  name        = "${local.name}-load"
  description = "gkoi loadtest load box: ssh from the operator only"
  vpc_id      = aws_vpc.this.id
  tags        = { Name = "${local.name}-load" }
}

resource "aws_vpc_security_group_ingress_rule" "media_from_load" {
  for_each                     = { for p in local.media_ports : p.key => p }
  security_group_id            = aws_security_group.media.id
  description                  = "pool ${each.key} from the load box"
  ip_protocol                  = each.value.proto
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = aws_security_group.load.id
}

resource "aws_vpc_security_group_ingress_rule" "media_ssh" {
  for_each          = toset(var.operator_cidrs)
  security_group_id = aws_security_group.media.id
  description       = "ssh from the operator"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = each.value
}

resource "aws_vpc_security_group_ingress_rule" "load_ssh" {
  for_each          = toset(var.operator_cidrs)
  security_group_id = aws_security_group.load.id
  description       = "ssh from the operator"
  ip_protocol       = "tcp"
  from_port         = 22
  to_port           = 22
  cidr_ipv4         = each.value
}

# Egress: http/https to the world (apt, the ECR API + its layer downloads) from both; the load box also to the media
# box's pool ports. Nothing else leaves (DNS = the VPC resolver and time = 169.254.169.123 are not SG-filtered).
resource "aws_vpc_security_group_egress_rule" "media_world" {
  for_each          = local.egress_world
  security_group_id = aws_security_group.media.id
  description       = "${each.key} (apt, ECR)"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "load_world" {
  for_each          = local.egress_world
  security_group_id = aws_security_group.load.id
  description       = "${each.key} (apt)"
  ip_protocol       = "tcp"
  from_port         = each.value
  to_port           = each.value
  cidr_ipv4         = "0.0.0.0/0"
}

resource "aws_vpc_security_group_egress_rule" "load_to_media" {
  for_each                     = { for p in local.media_ports : p.key => p }
  security_group_id            = aws_security_group.load.id
  description                  = "pool ${each.key} on the media box"
  ip_protocol                  = each.value.proto
  from_port                    = each.value.port
  to_port                      = each.value.port
  referenced_security_group_id = aws_security_group.media.id
}

# --- the media box's role: pull ONE repository from this region's ECR, nothing else ----------------------------------

resource "aws_iam_role" "media" {
  name = "${local.name}-media"
  path = "/gkoi/loadtest/"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "media_ecr" {
  name = "pull-mediamtx"
  role = aws_iam_role.media.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "Token", Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Sid      = "Pull"
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = "arn:aws:ecr:${var.region}:${var.account_id}:repository/${local.mtx_repository}"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "media" {
  name = "${local.name}-media"
  path = "/gkoi/loadtest/"
  role = aws_iam_role.media.name
}

# --- the instances ---------------------------------------------------------------------------------------------------

resource "aws_key_pair" "run" {
  key_name   = local.name
  public_key = trimspace(var.ssh_public_key)
}

resource "aws_instance" "media" {
  ami                                  = data.aws_ami.ubuntu.id
  instance_type                        = var.media_instance_type
  subnet_id                            = aws_subnet.public.id
  vpc_security_group_ids               = [aws_security_group.media.id]
  key_name                             = aws_key_pair.run.key_name
  iam_instance_profile                 = aws_iam_instance_profile.media.name
  instance_initiated_shutdown_behavior = "terminate"
  user_data_replace_on_change          = true
  user_data = templatefile("${path.module}/box/media-user-data.sh.tftpl", {
    mtx_image            = local.mtx_image
    ecr_registry         = local.ecr_registry
    max_lifetime_minutes = var.max_lifetime_hours * 60
  })

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1 # the ECR credential helper runs on the host; no container needs IMDS
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.media_root_gib
    encrypted             = true
    delete_on_termination = true
  }
  tags        = { Name = "${local.name}-media", role = "media" }
  volume_tags = merge(local.tags, { Name = "${local.name}-media" })

  # data.aws_ecr_image.mediamtx is read first (an ERROR, not an empty answer, when the digest is not in this region).
  depends_on = [aws_route_table_association.public, aws_iam_role_policy.media_ecr, data.aws_ecr_image.mediamtx]
}

resource "aws_instance" "load" {
  ami                                  = data.aws_ami.ubuntu.id
  instance_type                        = var.load_instance_type
  subnet_id                            = aws_subnet.public.id
  vpc_security_group_ids               = [aws_security_group.load.id]
  key_name                             = aws_key_pair.run.key_name
  instance_initiated_shutdown_behavior = "terminate"
  user_data_replace_on_change          = true
  user_data = templatefile("${path.module}/box/load-user-data.sh.tftpl", {
    max_lifetime_minutes = var.max_lifetime_hours * 60
  })

  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }
  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.load_root_gib
    encrypted             = true
    delete_on_termination = true
  }
  tags        = { Name = "${local.name}-load", role = "load" }
  volume_tags = merge(local.tags, { Name = "${local.name}-load" })

  depends_on = [aws_route_table_association.public]
}
