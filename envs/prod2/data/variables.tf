variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

# --- RDS -------------------------------------------------------------------------------------------------------

variable "db_instance_class" {
  description = "Operator 2026-11-08: db.t4g.small, single-AZ."
  type        = string
  default     = "db.t4g.small"
}

variable "db_engine_version" {
  description = "Major 16 (minor chosen by RDS; auto minor upgrades on)."
  type        = string
  default     = "16"
}

variable "db_allocated_storage" {
  type    = number
  default = 20
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling (GiB)."
  type        = number
  default     = 100
}

variable "db_multi_az" {
  description = "Operator 2026-11-08: no Multi-AZ until launch."
  type        = bool
  default     = false
}

variable "db_backup_retention_days" {
  type    = number
  default = 7
}

variable "db_master_username" {
  type    = string
  default = "gkoi_admin"
}

variable "db_backup_window" {
  description = "UTC. 10:00–10:30 UTC = 02:00–02:30 Pacific."
  type        = string
  default     = "10:00-10:30"
}

variable "db_maintenance_window" {
  type    = string
  default = "tue:11:00-tue:12:00"
}

variable "db_log_min_duration_ms" {
  description = "log_min_duration_statement (ms): statements slower than this are logged."
  type        = number
  default     = 1000
}

# --- Valkey ----------------------------------------------------------------------------------------------------

variable "valkey_node_type" {
  type    = string
  default = "cache.t4g.small"
}

variable "valkey_engine_version" {
  type    = string
  default = "8.0"
}

variable "valkey_parameter_family" {
  type    = string
  default = "valkey8"
}

variable "valkey_peer_cidrs" {
  description = <<-EOT
    CIDRs allowed to the OLD shared Valkey besides the ECS tasks SG: the media boxes there need REDIS_URL (the relay
    queues + the pool registry, P5). The usw2 media box gets an SG-referenced rule from the media stack instead.
    PINNED (SPEC-PROD-NO-CROSSOVER-V1 B2, orchestrator 2026-12-11) to the three edge VPCs that peer today: Frankfurt
    10.20/16, Virginia 10.30/16, Tokyo 10.40/16, so Singapore (10.50/16) never joins the shared store when the network
    stack enables it. The per-product engine Valkey does NOT read this: it always admits every edge_cidrs entry.
    null = every peered edge VPC from the network stack's edge_cidrs; [] = none. The token (TLS + auth) still gates
    every connection. Removed with the shared Valkey in B8.
  EOT
  type        = list(string)
  default     = ["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"]
}

# --- EFS -------------------------------------------------------------------------------------------------------

variable "efs_throughput_mode" {
  description = "elastic (pay per GB moved; suits a spiky 18 GB site) | bursting (baseline scales with stored GB)."
  type        = string
  default     = "elastic"
}

variable "efs_backup" {
  description = "AWS Backup's daily EFS backup (~$0.05/GB-month)."
  type        = bool
  default     = true
}

variable "secret_recovery_days" {
  type    = number
  default = 7
}

# --- Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2) ---------------------------------------------------------

variable "products" {
  description = <<-EOT
    One entry per product store: cms, engine, fm, stats, and trial (the rehearsal copy of fm, spec 6.2). Every
    entry is create = false by default, so this stack plans no new store until one is switched on. A created store
    is RESTORED: snapshot_identifier (RDS) is required, and valkey_snapshot_name too for cms, engine, fm and trial.
    Both are ignored after creation. Sizes are fixed in main.tf (D1 = A2: db.t4g.small Multi-AZ, cache.t4g.small
    with one replica); stats gets no Valkey. admit = the product task SG key (cms, engine, fm) or "none"; null = the
    product own (stats: none, trial: fm). allocated_storage must be at least the snapshot source storage.
  EOT
  type = map(object({
    create               = optional(bool, false)
    snapshot_identifier  = optional(string)
    valkey_snapshot_name = optional(string)
    managed_master       = optional(bool, true)
    allocated_storage    = optional(number, 20)
    admit                = optional(string)
  }))
  default = {
    cms    = {}
    engine = {}
    fm     = {}
    stats  = {}
    trial  = {}
  }

  validation {
    condition     = alltrue([for k in keys(var.products) : contains(["cms", "engine", "fm", "stats", "trial"], k)])
    error_message = "products keys are cms, engine, fm, stats and trial only."
  }
  validation {
    condition     = alltrue([for p in values(var.products) : p.admit == null || contains(["cms", "engine", "fm", "none"], coalesce(p.admit, "none"))])
    error_message = "products[*].admit is cms, engine, fm, none or null."
  }
  # A store is never created empty (the module repeats this as a precondition on each resource).
  validation {
    condition     = alltrue([for p in values(var.products) : !p.create || try(length(p.snapshot_identifier) > 0, false)])
    error_message = "products[*]: create = true needs snapshot_identifier (a store is restored, never created empty)."
  }
  validation {
    condition = alltrue([
      for k, p in var.products : !p.create || k == "stats" || try(length(p.valkey_snapshot_name) > 0, false)
    ])
    error_message = "products[cms|engine|fm|trial]: create = true needs valkey_snapshot_name (the Valkey is restored, never created empty)."
  }
}

variable "alerts_topic_name" {
  description = "The EXISTING ops alerts SNS topic (read only): the product Valkey groups send their events (failover) to it."
  type        = string
  default     = "gkoi-ops-alerts"
}

variable "efs_admits_cms_sg" {
  description = "Add an NFS rule from the cms product task SG to the EFS SG (additive; the shared-SG rule goes in B8)."
  type        = bool
  default     = false
}
