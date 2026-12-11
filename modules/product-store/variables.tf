# Inputs of one product's stores (SPEC-PROD-NO-CROSSOVER-V1 B2). The data stack fixes the per-product values (sizes,
# Multi-AZ, which products get a Valkey); this module only builds what it is given.

variable "name" {
  description = "The product key: cms, engine, fm, stats or trial. Names gkoi-prod2-pg-<name>, gkoi-prod2-valkey-<name>, gkoi/prod2/<name>/valkey."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9]{1,15}$", var.name))
    error_message = "name is a short lowercase product key (cms, engine, fm, stats, trial)."
  }
}

variable "vpc_id" {
  description = "The home VPC (network stack home_vpc_id)."
  type        = string
}

variable "subnet_ids" {
  description = "The home private subnets (network stack home_private_subnet_ids); two AZs, so Multi-AZ fits."
  type        = list(string)
}

variable "admit_sg_ids" {
  description = "Security groups admitted to the stores (5432, and 6379 when valkey). May be empty: stats adds its own rules in the stats stack."
  type        = list(string)
  default     = []
}

# --- RDS -------------------------------------------------------------------------------------------------------

variable "snapshot_identifier" {
  description = "The RDS snapshot the instance is restored from. Required: a store is never created empty. Ignored after creation."
  type        = string
  default     = null
}

variable "managed_master" {
  description = "true = RDS manages the master password in its own secret (manage_master_user_password). false = the master keeps the snapshot password until a later apply sets true."
  type        = bool
  default     = true
}

variable "deletion_protection" {
  description = "RDS deletion protection. true for every store; false only to remove one (the trial, spec 6.2 step 7), in its own apply first."
  type        = bool
  default     = true
}

variable "skip_final_snapshot" {
  description = "true = no final snapshot on removal (the trial only: it is not an archive, and a fixed name would collide on a second rehearsal). Products keep gkoi-prod2-pg-<name>-final."
  type        = bool
  default     = false
}

variable "instance_class" {
  type = string
}

variable "allocated_storage" {
  description = "GiB; must be at least the snapshot source allocated storage."
  type        = number
}

variable "max_allocated_storage" {
  description = "Storage autoscaling ceiling (GiB)."
  type        = number
}

variable "multi_az" {
  type = bool
}

variable "engine_version" {
  type = string
}

variable "log_min_duration_ms" {
  description = "log_min_duration_statement (ms)."
  type        = number
}

variable "backup_retention_days" {
  type = number
}

variable "backup_window" {
  type = string
}

variable "maintenance_window" {
  type = string
}

# --- Valkey ----------------------------------------------------------------------------------------------------

variable "valkey" {
  description = "Create this product Valkey (a replication group restored from valkey_snapshot_name)."
  type        = bool
  default     = false
}

variable "valkey_snapshot_name" {
  description = "The ElastiCache snapshot the group is restored from. Required when valkey. Ignored after creation."
  type        = string
  default     = null
}

variable "valkey_node_type" {
  type    = string
  default = "cache.t4g.small"
}

variable "valkey_replicas" {
  description = "Replicas beside the primary. > 0 turns on automatic failover and Multi-AZ."
  type        = number
  default     = 1
}

variable "valkey_engine_version" {
  type = string
}

variable "valkey_parameter_family" {
  type = string
}

variable "valkey_peer_cidrs" {
  description = "CIDRs admitted to 6379 besides admit_sg_ids (the engine: the peered edge VPCs)."
  type        = list(string)
  default     = []
}

variable "valkey_peer_sg_ids" {
  description = "Further security groups admitted to 6379."
  type        = list(string)
  default     = []
}

variable "notification_topic_arn" {
  description = "SNS topic for the replication group events (failover). null = none."
  type        = string
  default     = null
}

variable "secret_recovery_days" {
  description = "Recovery window of the gkoi/prod2/<name>/valkey secret on removal. 0 = deleted at once (the trial only, so a second rehearsal can re-create the name)."
  type        = number
}
