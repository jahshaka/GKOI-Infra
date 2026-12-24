variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "state_bucket" {
  type    = string
  default = "gkoi-tfstate-127214190346"
}

variable "stage" {
  description = <<-EOT
    repos = ONLY the two ECR repositories (a first apply: the images can then be pushed).
    full  = everything. The live value: "repos" would delete stats.gkoi.com's distribution and records.
  EOT
  type        = string
  default     = "full"
  validation {
    condition     = contains(["repos", "full"], var.stage)
    error_message = "stage is repos or full."
  }
}

# -----------------------------------------------------------------------------------------------------------------
# Names
# -----------------------------------------------------------------------------------------------------------------

variable "zone_name" {
  type    = string
  default = "gkoi.com"
}

variable "public_host" {
  description = "The CloudFront name every sender uses (the 2.0 game zip has https://stats.gkoi.com written in)."
  type        = string
  default     = "stats"
}

variable "origin_host" {
  description = "CloudFront's origin on the public ALB (locked by the origin header)."
  type        = string
  default     = "stats-origin"
}

variable "admin_host" {
  description = "The admin pages, straight to the public ALB (not through CloudFront)."
  type        = string
  default     = "stats-admin"
}

variable "statd_regions" {
  description = "The game regions whose OLD us-west-2 key secret gkoi/prod2/stats/MATCHD_KEY_<region> is still here (the boxes read it until SPEC-PROD-OREGON-REMOVAL-V1 B2). Which regions statd accepts: va-stats' own variable."
  type        = list(string)
  default     = ["apne1", "apse1", "euc1", "use1", "usw2"]
  validation {
    condition     = alltrue([for r in var.statd_regions : can(regex("^[a-z0-9]{2,16}$", r))]) && length(distinct(var.statd_regions)) == length(var.statd_regions)
    error_message = "statd_regions: distinct region codes of [a-z0-9]{2,16}."
  }
}

variable "cloudfront_price_class" {
  description = "Players are world-wide (euc1 / use1 / apne1 / usw2): every edge."
  type        = string
  default     = "PriceClass_All"
}
