output "asg_name" {
  value = aws_autoscaling_group.box.name
}

output "eip_public_ip" {
  value = aws_eip.this.public_ip
}

output "eip_allocation_id" {
  value = aws_eip.this.allocation_id
}

output "security_group_id" {
  value = aws_security_group.box.id
}

output "origin_security_group_id" {
  value = aws_security_group.origin.id
}

output "role_arn" {
  value = aws_iam_role.box.arn
}

output "config_parameter" {
  value = aws_ssm_parameter.config.name
}

output "launch_template_version" {
  value = aws_launch_template.box.latest_version
}

output "records" {
  value = concat([for r in aws_route53_record.rehearsal : r.fqdn], [for r in aws_route53_record.live : r.fqdn])
}

output "auto_health_check_id" {
  description = "The CALCULATED health check of this region's member of the automatic name (null while auto_host is off)."
  value       = try(aws_route53_health_check.auto[0].id, null)
}

output "slots" {
  description = "max_boxes > 1: slot → its EIP, static name and calculated health check (the window's change batch reads it). {} at max_boxes = 1."
  value = {
    for k, v in local.slots : k => {
      allocation_id   = v.allocation_id
      public_ip       = v.public_ip
      host            = lookup(local.slot_host, k, "")
      health_check_id = try(aws_route53_health_check.slot[k].id, null)
    }
  }
}

output "cert_cache_bucket" {
  description = "max_boxes > 1: the region's certificate cache bucket (null at max_boxes = 1)."
  value       = try(aws_s3_bucket.certs[0].id, null)
}

output "autoscale" {
  description = "SPEC-MEDIA-AUTOSCALING-AWS-V1: on (max_size > 1), the slots one box holds, the region's reserve, the warm pool. The figures are computed either way (V2 / README read them)."
  value = {
    on            = local.autoscale
    slots_per_box = local.slots_per_box
    reserve       = local.reserve
    warm_pool     = local.autoscale && var.warm_pool
  }
}
