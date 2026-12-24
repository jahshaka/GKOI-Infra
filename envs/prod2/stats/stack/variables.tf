# The stats stack's body (envs/prod2/stats/main.tf calls it with count = stage == "full"). Descriptions: ../variables.tf.

variable "alb_target" {
  description = "The public load balancer stats-origin + stats-admin point at (va-edge-alb's)."
  type = object({
    dns_name = string
    zone_id  = string
  })
}

variable "zone_name" {
  type = string
}

variable "public_host" {
  type = string
}

variable "origin_host" {
  type = string
}

variable "admin_host" {
  type = string
}

variable "statd_regions" {
  type = list(string)
}

variable "price_class" {
  type = string
}
