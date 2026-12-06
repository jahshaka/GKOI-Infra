variable "account_id" {
  description = "The account (the SAME account as prod — operator ruling 2026-12-05); the provider refuses any other."
  type        = string
  default     = "127214190346"
}

variable "region" {
  description = "Where the two boxes run. One of the media regions: the mediamtx image is in that region's ECR (the plan reads it)."
  type        = string
  default     = "us-west-2"
  validation {
    condition     = contains(["us-west-2", "eu-central-1", "us-east-1", "ap-northeast-1"], var.region)
    error_message = "region must be a media region with the gkoi/mediamtx ECR repository: us-west-2, eu-central-1, us-east-1, ap-northeast-1."
  }
}

variable "operator_cidrs" {
  description = <<-EOT
    The ONLY addresses that may reach the boxes (SSH, tcp 22) — the operator's / the orchestrator's egress, /28 or
    narrower. Nothing else is open from outside the VPC. Put it in local.auto.tfvars (git-ignored) or let tf.sh ask.
  EOT
  type        = list(string)
  validation {
    condition = length(var.operator_cidrs) > 0 && alltrue([
      for c in var.operator_cidrs : can(cidrnetmask(c)) && tonumber(split("/", c)[1]) >= 28
    ])
    error_message = "operator_cidrs: at least one IPv4 CIDR, each /28 or narrower (a /32 is expected) — never 0.0.0.0/0."
  }
}

variable "ssh_public_key" {
  description = "The run's own SSH public key (tf.sh makes ~/.ssh/gkoi-loadtest once and passes its .pub)."
  type        = string
  validation {
    condition     = can(regex("^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256) [A-Za-z0-9+/=]+( .*)?$", trimspace(var.ssh_public_key)))
    error_message = "ssh_public_key must be one OpenSSH public key line (ssh-ed25519 …)."
  }
}

variable "media_instance_type" {
  description = "The box under test: prod's media box size (envs/prod2/media default_instance_type, ruled m7i.xlarge)."
  type        = string
  default     = "m7i.xlarge"
}

variable "load_instance_type" {
  description = <<-EOT
    The synthetic publisher / HLS reader box. Bigger than the box under test on purpose (c7i.2xlarge: 8 vCPU, baseline
    3.125 Gb/s vs m7i.xlarge's 1.5625 Gb/s) so the generator is not the first limit; run.sh still samples its CPU and
    ENA counters and marks a step GENERATOR-limited when they move.
  EOT
  type        = string
  default     = "c7i.2xlarge"
}

variable "media_root_gib" {
  description = "The media box's gp3 root (prod's root_volume_gib default). The pools record; the stub hook deletes each closed segment."
  type        = number
  default     = 100
}

variable "load_root_gib" {
  type    = number
  default = 30
}

variable "pool_count" {
  description = "Pools the SG opens ports for (prod's default per box: 2). run.sh refuses more pools than this."
  type        = number
  default     = 2
  validation {
    condition     = var.pool_count >= 1 && var.pool_count <= 5
    error_message = "pool_count must be 1-5 (pool i uses (i+1)1935 / (i+1)1936 / (i+1)8888 / (i+1)8890, like prod)."
  }
}

variable "max_lifetime_hours" {
  description = <<-EOT
    Each box powers itself off this many hours after its first boot, and shutdown TERMINATES it (its root volume goes
    with it) — a forgotten env stops costing compute. The VPC, SGs, key pair and role are free and stay until destroy.sh.
  EOT
  type        = number
  default     = 6
  validation {
    condition     = var.max_lifetime_hours >= 1 && var.max_lifetime_hours <= 24
    error_message = "max_lifetime_hours must be 1-24."
  }
}

variable "vpc_cidr" {
  description = "The env's own VPC (no peering, no route to any other VPC)."
  type        = string
  default     = "10.250.0.0/24"
}
