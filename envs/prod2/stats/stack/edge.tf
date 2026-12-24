# stats.gkoi.com = a CloudFront distribution (the kit's production design, DEPLOY.md §6) whose ONE origin is
# stats-origin.gkoi.com on the public ALB in us-east-1 (its rules 500–509: va-stats), locked by X-Origin-Verify.
# Why CloudFront: statd trusts the client's address only from ONE header set by a trusted peer (CloudFront-Viewer-Address; it refuses X-Forwarded-For, a list a client can
# prepend to) and an ALB cannot strip a forged header — CloudFront overwrites its own CloudFront-Viewer-* headers.
#
# No redirects (the GKOI Live contract): viewer_protocol_policy = "https-only" on every behaviour (plain http is
# refused by CloudFront, never 301'd), no host canonicalisation. Nothing is cached. Every path the ALB does not forward
# is its 404 (rules 505 / 500). The viewer's Host header is NOT forwarded: CloudFront sends the origin's own name, which the
# ALB rules match.
#
# stats-admin.gkoi.com is NOT behind it: it goes straight to the ALB (va-stats alb.tf 506/507/509).

# Every statd behaviour uses the MANAGED origin request policy AllViewerExceptHostHeader (CloudFront developer guide,
# "Use managed origin request policies"): every viewer header EXCEPT Host (so Authorization — GKOI Live's client key —,
# Content-Encoding, Origin, the X-Matchd-* signature headers), plus CloudFront's protocol / version / TLS / device-type
# and VIEWER LOCATION headers — which ("Add CloudFront request headers" → "Viewer location headers") include
# CloudFront-Viewer-Address and CloudFront-Viewer-Country, the two statd.json names (address_header / country_header).
# Without the viewer's Host, CloudFront sends Host = the origin's name (stats-origin.gkoi.com), which the ALB rules
# match. Caching stays disabled (Managed-CachingDisabled), so a forwarded Authorization can never be served from cache.
# The origin-lock header is an ORIGIN custom header: CloudFront adds it, and OVERWRITES a viewer-sent header of the
# same name ("Add custom headers to origin requests").
locals {
  all_viewer_except_host = "b689b0a8-53d0-40ab-baf2-68738e2966ac" # Managed-AllViewerExceptHostHeader
  caching_disabled       = "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" # Managed-CachingDisabled (TTL 0/0/0, empty cache key)
  statd_paths = {
    collect = "/v1/collect"
    events  = "/v1/events/*"
    live    = "/v1/sources/gkoi-live/events"
    healthz = "/healthz" # the prod proof and monitoring: GET (rule 504). CloudFront's smallest method set is GET + HEAD;
    #                       a HEAD reaches the ALB and gets rule 505's 404 (statd itself answers HEAD 404 too)
  }
  cf_origin_id  = "stats-origin"
  origin_header = "X-Origin-Verify"
}

# The origin lock's value: made here, 64 characters of [A-Za-z0-9] (an ALB condition value is at most 128). It lands in this
# stack's encrypted state; va-stats reads it (output origin_lock) for its listener rules. Rotation: README "Rotating the
# origin header".
resource "random_password" "origin_verify" {
  length  = 64
  special = false
}

# --- the certificate (us-east-1, as CloudFront requires) ----------------------------------------------------------

resource "aws_acm_certificate" "cf" {
  provider          = aws.use1
  domain_name       = local.public_fqdn
  validation_method = "DNS"
  key_algorithm     = "RSA_2048"
  tags              = { Name = "gkoi-prod2-stats-cloudfront" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "cf_validation" {
  for_each        = toset([local.public_fqdn])
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = one([for o in aws_acm_certificate.cf.domain_validation_options : o.resource_record_name if o.domain_name == each.key])
  type            = one([for o in aws_acm_certificate.cf.domain_validation_options : o.resource_record_type if o.domain_name == each.key])
  records         = [one([for o in aws_acm_certificate.cf.domain_validation_options : o.resource_record_value if o.domain_name == each.key])]
  ttl             = 300
  allow_overwrite = true
}

resource "aws_acm_certificate_validation" "cf" {
  provider                = aws.use1
  certificate_arn         = aws_acm_certificate.cf.arn
  validation_record_fqdns = [for r in aws_route53_record.cf_validation : r.fqdn]
}

# --- the distribution ---------------------------------------------------------------------------------------------

resource "aws_cloudfront_distribution" "stats" {
  enabled         = true
  comment         = "gkoi-prod2 stats: statd's public intakes (SPEC-STATS-ON-AWS-V1)"
  aliases         = [local.public_fqdn]
  is_ipv6_enabled = true
  http_version    = "http2and3"
  price_class     = var.price_class

  origin {
    origin_id   = local.cf_origin_id
    domain_name = local.origin_fqdn

    custom_origin_config {
      http_port                = 80
      https_port               = 443
      origin_protocol_policy   = "https-only"
      origin_ssl_protocols     = ["TLSv1.2"]
      origin_read_timeout      = 30
      origin_keepalive_timeout = 60 # the www / cdn value; below the public ALB's idle timeout (var.idle_timeout) — audit 2026-12-12 Q9
    }

    custom_header {
      name  = local.origin_header
      value = random_password.origin_verify.result
    }
  }

  dynamic "ordered_cache_behavior" {
    for_each = local.statd_paths
    content {
      path_pattern             = ordered_cache_behavior.value
      target_origin_id         = local.cf_origin_id
      viewer_protocol_policy   = "https-only"
      allowed_methods          = ordered_cache_behavior.key == "healthz" ? ["GET", "HEAD"] : ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
      cached_methods           = ["GET", "HEAD"]
      compress                 = false
      cache_policy_id          = local.caching_disabled
      origin_request_policy_id = local.all_viewer_except_host
    }
  }

  # Everything else: GET / HEAD to the origin, which answers 404 (rule 505). Other methods: CloudFront's own 403.
  default_cache_behavior {
    target_origin_id       = local.cf_origin_id
    viewer_protocol_policy = "https-only"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = false
    cache_policy_id        = local.caching_disabled
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.cf.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }

  tags = { Name = "gkoi-prod2-stats" }

  # The origin name must resolve before CloudFront can reach it.
  depends_on = [aws_route53_record.alb_host]
}

# =================================================================================================================
# DNS (new names only: allow_overwrite = false — an existing record of the same name stops the apply instead of being
# taken over)
# =================================================================================================================

resource "aws_route53_record" "public" {
  for_each        = toset(["A", "AAAA"])
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = local.public_fqdn
  type            = each.value
  allow_overwrite = false

  alias {
    name                   = aws_cloudfront_distribution.stats.domain_name
    zone_id                = aws_cloudfront_distribution.stats.hosted_zone_id
    evaluate_target_health = false
  }
}

resource "aws_route53_record" "alb_host" {
  for_each        = toset([local.origin_fqdn, local.admin_fqdn])
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = each.value
  type            = "A" # the ALB is ipv4 only
  allow_overwrite = false

  alias {
    name                   = var.alb_target.dns_name
    zone_id                = var.alb_target.zone_id
    evaluate_target_health = false
  }
}
