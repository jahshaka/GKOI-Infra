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
    CIDRs allowed to the OLD shared Valkey besides the ECS tasks SG. null (default) = every peered edge VPC from the
    network stack's edge_cidrs (Frankfurt 10.20/16, Virginia 10.30/16, Tokyo 10.40/16, Singapore 10.50/16): the media
    boxes there need REDIS_URL (the relay queues + the pool registry, P5). The usw2 media box gets an SG-referenced rule
    from the media stack instead. [] = none. The token (TLS + auth) still gates every connection.
    Singapore (apse1, 10.50.0.0/16), 2026-12-11: left at null, so the OLD shared Valkey admits 10.50/16 like the other
    edge regions — a TEMPORARY exception (orchestrator as engineering owner, operator told): prod has no engine Valkey
    yet, and the apse1 media box needs REDIS_URL. Removed at the data split's B8 (SPEC-PROD-NO-CROSSOVER-V1).
    The per-product engine Valkey does NOT read this: it always admits every edge_cidrs entry. The default stays null
    (SPEC-PROD-NO-CROSSOVER-V1 R5.1; pinned by data/tests/product-store.tftest.hcl).
  EOT
  type        = list(string)
  default     = null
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
    One entry per product store: cms, engine, fm and stats. The committed default CREATES all four (R5.2 Stage A, audit N2:
    the audited tree is the applied tree); create = false removes one. A created store is EMPTY (revision 5): the master is
    db_master_username with an RDS-managed password; the product's own database is copied in later by the copy task
    (db-restore; stats: the stats stack). Sizes are fixed in main.tf (D1 = A2: db.t4g.small Multi-AZ, cache.t4g.small
    with one replica); stats gets no Valkey. admit = the product task SG key (cms, engine, fm) or "none"; null = the
    product own (stats: none); admit may name only that own key or "none", never another product.
    deletion_protection (default true): set false in its own apply before a store is removed, then remove the entry.
  EOT
  type = map(object({
    create              = optional(bool, false)
    allocated_storage   = optional(number, 20)
    admit               = optional(string)
    deletion_protection = optional(bool, true)
  }))
  default = {
    cms    = { create = true }
    engine = { create = true }
    fm     = { create = true }
    stats  = { create = true }
  }

  validation {
    condition     = alltrue([for k in keys(var.products) : contains(["cms", "engine", "fm", "stats"], k)])
    error_message = "products keys are cms, engine, fm and stats only."
  }
  # admit can only narrow a store (none), never wire it to ANOTHER product's tasks: the key's own default or none.
  # The defaults repeat local.product_admit_default in main.tf (a validation cannot read a local).
  validation {
    condition = alltrue([
      for k, p in var.products : p.admit == null || p.admit == "none" || p.admit == lookup({ cms = "cms", engine = "engine", fm = "fm", stats = "none" }, k, "none")
    ])
    error_message = "products[*].admit is null, \"none\" or the key's own product SG (cms: cms, engine: engine, fm: fm; stats: none only). A store never admits another product's tasks."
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
