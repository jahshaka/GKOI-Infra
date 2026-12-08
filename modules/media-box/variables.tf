variable "key" {
  description = "The region key (usw2 / euc1 / use1 / apne1 / apse1): names, tags, the latency set id. NOT always the live-origin slug — the box derives that from the region (apne1 → apn1, apse1 → aps1)."
  type        = string
}

variable "region" {
  description = "The AWS region of this box (the provider's)."
  type        = string
}

variable "account_id" {
  type = string
}

variable "is_home" {
  description = "true = this box sits in the home VPC (usw2): the ECS tasks reach it by security group, not by CIDR."
  type        = bool
}

variable "vpc_id" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "home_cidr" {
  description = "The home VPC CIDR: the engine api / worker tasks (proxies, readiness reads) reach the pools' private ports from it."
  type        = string
}

variable "ecs_tasks_security_group_id" {
  description = "Home box only: the ECS tasks SG (a same-VPC rule references it instead of the whole home CIDR)."
  type        = string
  default     = null
}

variable "instance_type" {
  type = string
}

variable "root_volume_gib" {
  type = number
}

variable "ami_ssm_parameter" {
  description = "The SSM public parameter naming the AMI (Canonical's Ubuntu 24.04 amd64 gp3)."
  type        = string
}

variable "min_size" {
  type = number
}

variable "max_size" {
  type = number
}

variable "desired_capacity" {
  type = number
}

variable "pool_count" {
  type = number
}

variable "origin_ingress_cidrs" {
  description = "Extra IPv4 CIDRs allowed to the media origin's 443 besides CloudFront's origin-facing prefix list (a rehearsal tester). Empty = CloudFront only."
  type        = list(string)
}

variable "origin_open_to_world" {
  description = "true = 443 from 0.0.0.0/0 (the retired Lightsail box's rule; the X-Origin-Verify lock is then the only gate)."
  type        = bool
}

variable "rehearsal_records" {
  description = "NEW names → this box's EIP (created and owned here)."
  type        = list(string)
}

variable "live_records" {
  description = "EXISTING live names taken over in the window (allow_overwrite, prevent_destroy). Empty until then."
  type        = list(string)
  default     = []
}

variable "zone_id" {
  type = string
}

variable "acme_names" {
  description = "Every hostname this box may issue a Let's Encrypt cert for by DNS-01 (rehearsal + live names): the IAM condition."
  type        = list(string)
}

variable "secret_arns" {
  description = "The Secrets Manager ARNs (us-west-2) this box's bootstrap reads."
  type        = list(string)
}

variable "recordings_buckets" {
  description = "The recordings buckets the media agent writes / reads (S3_BUCKET + VOD_BUCKETS)."
  type        = list(string)
}

variable "bundle_object_arns" {
  description = "S3 object ARNs (patterns) the box downloads at boot / roll: its tool bundle + the engine release's source.zip."
  type        = list(string)
}

variable "ecr_repositories" {
  description = "gkoi/* repository names the box pulls in its own region (replicated from us-west-2)."
  type        = list(string)
}

variable "alarm_topic_arn" {
  description = "The region's gkoi-ops-alerts topic (null = no alarm actions)."
  type        = string
  default     = null
}

variable "lifecycle_heartbeat_seconds" {
  type = number
}

variable "config" {
  description = "The box configuration (non-secret) written to the SSM parameter the bootstrap reads; the module adds the EIP + ASG facts."
  type        = any
}

variable "user_data" {
  description = "The rendered user-data (no secrets: only where the config parameter is)."
  type        = string
}

# --- SPEC-ONE-INGEST-ADDRESS-V1 (1.1.8): every default = today's behaviour (no resource, no rule, no change) ---------

variable "srt_enabled" {
  description = "true = the public SRT ingest ports udp (i+1)8890 (18890 / 28890) open to the world, like the RTMPS ports."
  type        = bool
  default     = false
}

variable "auto_host" {
  description = <<-EOT
    The automatic ingest name (stream.gkoi.com); "" = off. Set: the region's IngestAccepting metric (two metric filters
    on the container log group), its alarm, and the three Route 53 health checks (TCP on pool 0's RTMPS port + the
    alarm, CALCULATED = both). The latency record itself only with auto_latency_record.
  EOT
  type        = string
  default     = ""
}

variable "auto_latency_record" {
  description = <<-EOT
    true = this region's member of the auto_host latency set (A, set identifier = key, latency region = region, TTL 60,
    the calculated health check). Created by the ONE manual Route 53 change batch and IMPORTED here (README "The one
    ingest address + SRT (1.1.8)"); prevent_destroy like the live names.
  EOT
  type        = bool
  default     = false
}

variable "log_prefix" {
  description = "The box's CloudWatch log group prefix (/gkoi/prod2/media/<key>; the observability stack owns the groups)."
  type        = string
  default     = ""
}

variable "cert_renewal_alarm" {
  description = "true = a metric filter on the box's bootstrap log group (certbot's log ships there) + an alarm on any renewal / issue failure."
  type        = bool
  default     = false
}

variable "health_check_regions" {
  description = "The Route 53 checker regions for the TCP check (minimum 3: fewer probes = fewer TLS-less connects in the pool's log)."
  type        = list(string)
  default     = ["us-west-1", "us-east-1", "eu-west-1"]
}

# --- SPEC-MEDIA-MULTI-SERVER-V1 (several boxes per region): every default = today's one-box region (no resource, no
# rule, no config key changes). README "More than one box per region". ------------------------------------------------

variable "max_boxes" {
  description = <<-EOT
    The region's address SLOTS (1-3). 1 = today: one EIP, no slot tag, no slot names. >1 = slot 1 is today's EIP (same
    resource, never replaced) + slots 2..n as new EIPs tagged gkoi-media-slot=<k>; each slot gets its static name
    (slot_hosts), a TCP + IngestAccepting(Slot) health check, its certificate cache entry; the box SG reaches itself on
    the pools' HLS ports (A5); the config carries the slot list and the certificate cache. The ASG max must stay <= it.
  EOT
  type        = number
  default     = 1
  validation {
    condition     = var.max_boxes >= 1 && var.max_boxes <= 3 && floor(var.max_boxes) == var.max_boxes
    error_message = "max_boxes must be 1, 2 or 3."
  }
}

variable "slot_hosts" {
  description = "max_boxes > 1: slot k's static name (stream-<key>-<k>.gkoi.com), index 0 = slot 1. Empty at max_boxes = 1."
  type        = list(string)
  default     = []
}

variable "weighted_dns" {
  description = <<-EOT
    max_boxes > 1 only: true = weighted_records are WEIGHTED A records, one per slot (set id <key>-s<k>, weight 1, the
    slot's calculated health check), and this region's auto_host latency member becomes an ALIAS to auto_alias_name
    (evaluate-target-health). The window step after the manual change batch (README) — false keeps today's records.
  EOT
  type        = bool
  default     = false
}

variable "weighted_records" {
  description = "weighted_dns: the names that become weighted per slot (the region's live stream name + its origin-live name). The stack takes them OUT of live_records."
  type        = list(string)
  default     = []
}

variable "auto_alias_name" {
  description = "weighted_dns: the weighted name the auto_host latency member aliases (the region's live stream name)."
  type        = string
  default     = ""
}

variable "probe_port" {
  description = "true = tcp/8443 open to the world on the box SG (the origin's /probe listener; the box config publishes 8443:8444). RELEASE GATE: SPEC-MEDIA-SCALING-V1 §9 addendum — the probe moves to its own container first."
  type        = bool
  default     = false
}

# --- SPEC-MEDIA-AUTOSCALING-AWS-V1 (EC2 Auto Scaling decides; the engine only places). Everything it adds exists ONLY
# when max_size > 1 (local.autoscale): a one-box region plans exactly as before. README "Autoscaling (warm pool, policies)".

variable "stream_cost" {
  description = <<-EOT
    The measured cost of ONE more stream on a box (spec §2.1; step V1 measures it on m6in): tx Mb/s, CPU %, memory %.
    The box's media agent turns it into its FreeSlots figure; slots_per_box and the reserve come from it too.
    The defaults are PLACEHOLDERS until V1 (tx ~30 Mb/s and CPU 0.55 % are relayed estimates; memory is a guess).
  EOT
  type = object({
    tx_mbps = number
    cpu_pct = number
    mem_pct = number
  })
  default = { tx_mbps = 30, cpu_pct = 0.55, mem_pct = 0.25 }
  validation {
    condition     = var.stream_cost.tx_mbps > 0 && var.stream_cost.cpu_pct > 0 && var.stream_cost.mem_pct > 0
    error_message = "stream_cost: every figure must be > 0 (a free cost would make the slot count infinite)."
  }
}

variable "box_base" {
  description = "An IDLE box's load (spec §2.1, measured by V1): CPU % and memory %. PLACEHOLDERS until V1."
  type = object({
    cpu_pct = number
    mem_pct = number
  })
  default = { cpu_pct = 5, mem_pct = 15 }
  validation {
    condition     = var.box_base.cpu_pct >= 0 && var.box_base.cpu_pct < 85 && var.box_base.mem_pct >= 0 && var.box_base.mem_pct < 90
    error_message = "box_base: an idle box must sit below the hard stops (CPU 85 %, memory 90 %)."
  }
}

variable "scale_in_minutes" {
  description = "Scale in after a whole box's worth of slots (+ the reserve) has been free for this many minutes in a row (spec §2.2; PO 12-08 Q7: 30, tuned after V1/V2)."
  type        = number
  default     = 30
  validation {
    condition     = var.scale_in_minutes >= 5 && var.scale_in_minutes <= 120 && floor(var.scale_in_minutes) == var.scale_in_minutes
    error_message = "scale_in_minutes: a whole number 5-120."
  }
}

variable "scale_in_cooldown" {
  description = "The in-slots SIMPLE policy's cooldown in seconds, counted after its activity (incl. the terminate hook's drain) ends (spec §2.2; PO 12-08 Q7: 1800)."
  type        = number
  default     = 1800
  validation {
    condition     = var.scale_in_cooldown >= 300 && floor(var.scale_in_cooldown) == var.scale_in_cooldown
    error_message = "scale_in_cooldown: whole seconds, at least 300."
  }
}

variable "warm_pool" {
  description = "max_size > 1: keep a STOPPED, initialised box in every free address slot (spec §2.3; PO 12-08 Q8). Default false: the `ready` hook must exist (a first apply with max_size > 1) BEFORE the pool fills — turn it on as an explicit second apply (README)."
  type        = bool
  default     = false
}
