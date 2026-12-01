variable "account_id" {
  type    = string
  default = "127214190346"
}

variable "name" {
  description = "The KeyValueStore's and the Function's name (tools/gkoi-upgrade-page finds the store by it)."
  type        = string
  default     = "gkoi-upgrade"
}

variable "bucket_name" {
  description = "The safety net's private bucket: ONE object, _upgrade/index.html (the page without a clock), read by CloudFront only (OAC)."
  type        = string
  default     = "gkoi-prod2-upgrade-page"
}

variable "distributions" {
  description = <<-EOT
    The HAND-MANAGED distributions (not in Terraform; edge-alb/variables.tf names them) that the README's morning
    step attaches the function to and gives the safety net. Only used here to let them (and nothing else) read the
    bucket. name → distribution id.
  EOT
  type        = map(string)
  default = {
    www  = "E32GUUVFJFZWS7"
    labs = "E28154TBILFIGK"
  }
}
