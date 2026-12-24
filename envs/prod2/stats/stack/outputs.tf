output "origin_lock" {
  value     = random_password.origin_verify.result
  sensitive = true
}

output "matchd_key_secrets" {
  value = { for k, s in aws_secretsmanager_secret.stats : s.name => s.arn }
}

output "endpoints" {
  value = {
    public            = "https://${local.public_fqdn}"
    origin            = local.origin_fqdn
    admin             = "https://${local.admin_fqdn}"
    cloudfront_id     = aws_cloudfront_distribution.stats.id
    cloudfront_domain = aws_cloudfront_distribution.stats.domain_name
    cloudfront = {
      aliases = sort(tolist(aws_cloudfront_distribution.stats.aliases))
      # header NAMES only (the value is the origin secret)
      origins       = nonsensitive([for o in aws_cloudfront_distribution.stats.origin : { domain = o.domain_name, protocol = o.custom_origin_config[0].origin_protocol_policy, headers = sort([for h in o.custom_header : h.name]) }])
      ordered_paths = [for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.path_pattern]
      ordered = { for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.path_pattern => {
        methods               = join(",", sort(b.allowed_methods))
        origin_request_policy = b.origin_request_policy_id
        cache_policy          = b.cache_policy_id
      } }
      default_methods          = sort(aws_cloudfront_distribution.stats.default_cache_behavior[0].allowed_methods)
      default_cache_policy     = aws_cloudfront_distribution.stats.default_cache_behavior[0].cache_policy_id
      viewer_protocol_policies = distinct(concat([aws_cloudfront_distribution.stats.default_cache_behavior[0].viewer_protocol_policy], [for b in aws_cloudfront_distribution.stats.ordered_cache_behavior : b.viewer_protocol_policy]))
    }
    dns = sort(concat([for r in aws_route53_record.public : "${r.name} ${r.type} alias"], [for r in aws_route53_record.alb_host : "${r.name} ${r.type} alias"]))
  }
}

# Where stats-origin + stats-admin point (tests/plan.tftest.hcl pins it).
output "alb_host_targets" {
  value = { for k, r in aws_route53_record.alb_host : k => "${r.alias[0].name} ${r.alias[0].zone_id}" }
}
