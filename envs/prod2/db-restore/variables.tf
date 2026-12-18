variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "transit_bucket" {
  description = "The private transit bucket of the 2026-11 Lightsail → RDS move (kept; no task reads it): SSE-S3, objects expired after transit_days."
  type        = string
  default     = "gkoi-prod2-db-transit-127214190346"
}

variable "transit_days" {
  type    = number
  default = 7
}
