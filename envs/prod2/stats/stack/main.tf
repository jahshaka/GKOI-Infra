# The stats stack's body: the names. edge.tf = CloudFront, its certificate, the origin lock's value and the DNS records.
# statd and the app themselves: envs/prod2/va-stats; every secret, the game boxes' push keys included: envs/prod2/va-secrets.

locals {
  public_fqdn = "${var.public_host}.${var.zone_name}"
  origin_fqdn = "${var.origin_host}.${var.zone_name}"
  admin_fqdn  = "${var.admin_host}.${var.zone_name}"
}

data "aws_route53_zone" "this" {
  name         = var.zone_name
  private_zone = false
}
