variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

variable "control_home" {
  description = "Where the control plane lives (usw2 | use1). null = envs/prod2/control-home.json; only the offline tests set it."
  type        = string
  default     = null
}

# --- RDS (the product stores' shared settings; their sizes are fixed in main.tf) ---------------------------------

variable "db_engine_version" {
  description = "The minor PROD runs in us-west-2 (16.13, measured 2026-12-23): the move changes no version. Auto minor upgrades stay on, as there: once RDS has upgraded an instance, set this to the new minor (or to \"16\")."
  type        = string
  default     = "16.13"
}

variable "db_max_allocated_storage" {
  description = "Storage autoscaling ceiling (GiB)."
  type        = number
  default     = 100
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

# --- Valkey (the product stores') --------------------------------------------------------------------------------

variable "valkey_engine_version" {
  type    = string
  default = "8.0"
}

variable "valkey_parameter_family" {
  type    = string
  default = "valkey8"
}

# --- EFS -------------------------------------------------------------------------------------------------------

variable "efs_throughput_mode" {
  description = "elastic (pay per GB moved; suits a spiky 18 GB site) | bursting (baseline scales with stored GB)."
  type        = string
  default     = "elastic"
}

variable "efs_backup" {
  description = "AWS Backup's daily EFS backup of the SITE disk (~$0.05/GB-month). The stats buffer has none."
  type        = bool
  default     = true
}

variable "secret_recovery_days" {
  description = "Recovery window of the gkoi/prod2/<product>/valkey secrets once the control plane lives here. Before that it is 0: a rollback by destroy must not block the same names for a week."
  type        = number
  default     = 7
}

# --- Per-product stores (SPEC-PROD-NO-CROSSOVER-V1 B2) ---------------------------------------------------------

variable "products" {
  description = <<-EOT
    One entry per product store: cms, engine, fm and stats. The committed default CREATES all four; create = false removes
    one. A created store is EMPTY: the master is db_master_username with an RDS-managed password; the products' databases
    are copied in by the va-move stack. Sizes are fixed in main.tf (db.t4g.small Multi-AZ, cache.t4g.small with one
    replica); stats gets no Valkey. admit = the product task SG key (cms, engine, fm) or "none"; null = the product own
    (stats: none); admit may name only that own key or "none", never another product.
    deletion_protection (default true) counts once control-home.json says use1; before that every store is unprotected.
    Set false in its own apply before a store is removed, then remove the entry.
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
  description = "The EXISTING ops alerts SNS topic in us-east-1 (read only): the product Valkey groups send their events (failover) to it."
  type        = string
  default     = "gkoi-ops-alerts"
}

variable "efs_admits_cms_sg" {
  description = "The site disk's ONE rule: NFS from the cms product task SG."
  type        = bool
  default     = true
}
