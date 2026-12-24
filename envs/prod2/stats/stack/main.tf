# The stats stack's body: the names, and the five old us-west-2 copies of the game boxes' push keys. edge.tf = CloudFront,
# its certificate, the origin lock's value and the DNS records. statd and the app themselves: envs/prod2/va-stats.

locals {
  public_fqdn = "${var.public_host}.${var.zone_name}"
  origin_fqdn = "${var.origin_host}.${var.zone_name}"
  admin_fqdn  = "${var.admin_host}.${var.zone_name}"
}

data "aws_route53_zone" "this" {
  name         = var.zone_name
  private_zone = false
}

# The game boxes read these us-west-2 copies until their config names us-east-1 (SPEC-PROD-OREGON-REMOVAL-V1 B1-B3): then this
# resource goes. statd reads the us-east-1 copies (va-secrets). No value is ever in Terraform state.
resource "aws_secretsmanager_secret" "stats" {
  for_each                = toset([for r in var.statd_regions : "MATCHD_KEY_${r}"]) # the SAME bytes as that region's matchd key_file
  name                    = "gkoi/prod2/stats/${each.value}"
  description             = "GKOI prod2 stats ${each.value} (an ECS secret). The value is put by the orchestrator, never by Terraform."
  recovery_window_in_days = 7
}
