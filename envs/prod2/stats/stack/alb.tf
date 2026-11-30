# The public ALB (edge-alb's gkoi-prod2-alb, HTTPS listener): three target groups of this stack, the rules 500–509
# (clear of files 300–321), an extra certificate. The internal ALB: one new listener :8860 for statd → the app.
#
#   500  stats-origin, stats-admin + /v1/ingest, /v1/ingest/*                  => 404 (never public, on every host)
#   501  stats-origin + secret + /v1/collect + POST, OPTIONS                   => statd :8997
#   502  stats-origin + secret + /v1/events/* + POST                           => statd :8997
#   503  stats-origin + secret + /v1/sources/gkoi-live/events + POST           => statd :8998 (GKOI Live's listener)
#   504  stats-origin + secret + /healthz + GET                               => statd :8997 (the proof + monitoring;
#        GET only: statd answers HEAD 404, so a HEAD falls to 505's 404 — the same answer)
#   505  stats-origin (everything else, or no / a wrong secret)                => 404
#   506  stats-admin + /, /assets/*, /v1/auth/*                                => stats-app :8860
#   507  stats-admin + /v1/game/*, /v1/gkoi-live/*                            => stats-app :8860
#   509  stats-admin (everything else)                                         => 404
#
# stats.gkoi.com itself has NO rule: it is CloudFront, which sends Host stats-origin.gkoi.com + the secret header.

locals {
  # The admin pages are OPEN ACCESS for now (operator 2026-11-30: "it has username and password, that's enough; we'll
  # secure it later"): the app's own sign-in is the only door. To restrict them later, put the CIDRs here (or turn this
  # local into a variable): rules 506/507 then gain a source_ip condition and everyone else falls to 509's 404. An
  # ALB rule takes at most 5 condition values: 506 has room for 1 CIDR, 507 for 2 — more needs the rules split (the
  # precondition on each says so). Cloudflare Access / an IdP in front would replace this list instead.
  admin_source_cidrs = []

  admin_paths = {
    "506" = ["/", "/assets/*", "/v1/auth/*"]  # the page (hash routing: one document) + sign-in
    "507" = ["/v1/game/*", "/v1/gkoi-live/*"] # the read API + the two live (server-sent events) channels
  }

  not_found = {
    content_type = "application/json"
    message_body = "{\"error\":\"not_found\"}"
    status_code  = "404"
  }

  origin_header = "X-Origin-Verify"
}

# The origin lock's value: made here (no human step between the ALB rules and CloudFront's header), 64 characters
# of [A-Za-z0-9] (an ALB condition value is at most 128). It lands in this stack's encrypted state, as edge-alb's
# lock values do. Rotation: README "Rotating the origin header".
resource "random_password" "origin_verify" {
  length  = 64
  special = false
}

# --- target groups (the port in the name, as edge-alb) ------------------------------------------------------------

resource "aws_lb_target_group" "statd" {
  name                 = "gkoi-p2-statd-${local.statd_port}"
  port                 = local.statd_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = local.vpc_id
  deregistration_delay = 15

  health_check {
    path                = "/healthz"
    port                = "traffic-port"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "gkoi-p2-statd", service = "statd" }
}

resource "aws_lb_target_group" "statd_live" {
  name                 = "gkoi-p2-statd-live-${local.statd_live_port}"
  port                 = local.statd_live_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = local.vpc_id
  deregistration_delay = 15

  health_check {
    path                = "/healthz" # 8998 answers its own /healthz (DEPLOY.md §2b)
    port                = "traffic-port"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "gkoi-p2-statd-live", service = "statd" }
}

resource "aws_lb_target_group" "app" {
  name                 = "gkoi-p2-stats-app-${local.app_port}"
  port                 = local.app_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = local.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "gkoi-p2-stats-app", service = "stats-app" }
}

resource "aws_lb_target_group" "app_internal" {
  name                 = "gkoi-p2-stats-app-int"
  port                 = local.app_port
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = local.vpc_id
  deregistration_delay = 30

  health_check {
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    timeout             = 5
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "gkoi-p2-stats-app-int", service = "stats-app" }
}

# --- the certificate for stats-origin + stats-admin on the ALB (an EXTRA certificate: the listener's own list is
# not touched) -----------------------------------------------------------------------------------------------------

resource "aws_acm_certificate" "alb" {
  domain_name               = local.origin_fqdn
  subject_alternative_names = [local.admin_fqdn]
  validation_method         = "DNS"
  key_algorithm             = "RSA_2048"
  tags                      = { Name = "gkoi-prod2-stats-alb" }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "alb_validation" {
  for_each        = toset([local.origin_fqdn, local.admin_fqdn])
  zone_id         = data.aws_route53_zone.this.zone_id
  name            = one([for o in aws_acm_certificate.alb.domain_validation_options : o.resource_record_name if o.domain_name == each.key])
  type            = one([for o in aws_acm_certificate.alb.domain_validation_options : o.resource_record_type if o.domain_name == each.key])
  records         = [one([for o in aws_acm_certificate.alb.domain_validation_options : o.resource_record_value if o.domain_name == each.key])]
  ttl             = 300
  allow_overwrite = true # a validation CNAME is the same for every cert of that name in the account (edge-alb's note)
}

resource "aws_acm_certificate_validation" "alb" {
  certificate_arn         = aws_acm_certificate.alb.arn
  validation_record_fqdns = [for r in aws_route53_record.alb_validation : r.fqdn]
}

resource "aws_lb_listener_certificate" "stats" {
  listener_arn    = local.edge.https_listener_arn
  certificate_arn = aws_acm_certificate_validation.alb.certificate_arn
}

# --- the rules (500–509) ------------------------------------------------------------------------------------------

resource "aws_lb_listener_rule" "ingest_never_public" {
  listener_arn = local.edge.https_listener_arn
  priority     = 500

  condition {
    host_header {
      values = [local.origin_fqdn, local.admin_fqdn]
    }
  }
  condition {
    path_pattern {
      values = ["/v1/ingest", "/v1/ingest/*"]
    }
  }

  action {
    type = "fixed-response"
    fixed_response {
      content_type = local.not_found.content_type
      message_body = local.not_found.message_body
      status_code  = local.not_found.status_code
    }
  }
}

locals {
  # statd's public paths on the CloudFront origin host (each with the secret header): the three intakes + /healthz.
  intakes = {
    collect = { priority = 501, path = "/v1/collect", methods = ["POST", "OPTIONS"], tg = aws_lb_target_group.statd.arn }
    events  = { priority = 502, path = "/v1/events/*", methods = ["POST"], tg = aws_lb_target_group.statd.arn }
    live    = { priority = 503, path = "/v1/sources/gkoi-live/events", methods = ["POST"], tg = aws_lb_target_group.statd_live.arn }
    healthz = { priority = 504, path = "/healthz", methods = ["GET"], tg = aws_lb_target_group.statd.arn }
  }
}

resource "aws_lb_listener_rule" "intake" {
  for_each     = local.intakes
  listener_arn = local.edge.https_listener_arn
  priority     = each.value.priority

  condition {
    host_header {
      values = [local.origin_fqdn]
    }
  }
  condition {
    http_header {
      http_header_name = local.origin_header
      values           = [random_password.origin_verify.result]
    }
  }
  condition {
    path_pattern {
      values = [each.value.path]
    }
  }
  condition {
    http_request_method {
      values = each.value.methods
    }
  }

  action {
    type             = "forward"
    target_group_arn = each.value.tg
  }
}

resource "aws_lb_listener_rule" "origin_other" {
  listener_arn = local.edge.https_listener_arn
  priority     = 505

  condition {
    host_header {
      values = [local.origin_fqdn]
    }
  }

  action {
    type = "fixed-response"
    fixed_response {
      content_type = local.not_found.content_type
      message_body = local.not_found.message_body
      status_code  = local.not_found.status_code
    }
  }
}

resource "aws_lb_listener_rule" "admin" {
  for_each     = local.admin_paths
  listener_arn = local.edge.https_listener_arn
  priority     = tonumber(each.key)

  condition {
    host_header {
      values = [local.admin_fqdn]
    }
  }
  condition {
    path_pattern {
      values = each.value
    }
  }
  dynamic "condition" {
    for_each = length(local.admin_source_cidrs) > 0 ? [local.admin_source_cidrs] : []
    content {
      source_ip {
        values = condition.value
      }
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }

  lifecycle {
    precondition {
      condition     = 1 + length(each.value) + length(local.admin_source_cidrs) <= 5
      error_message = "rule ${each.key}: an ALB rule takes at most 5 condition values (1 host + ${length(each.value)} paths + ${length(local.admin_source_cidrs)} CIDRs): split the paths over more rules."
    }
  }
}

resource "aws_lb_listener_rule" "admin_other" {
  listener_arn = local.edge.https_listener_arn
  priority     = 509

  condition {
    host_header {
      values = [local.admin_fqdn]
    }
  }

  action {
    type = "fixed-response"
    fixed_response {
      content_type = local.not_found.content_type
      message_body = local.not_found.message_body
      status_code  = local.not_found.status_code
    }
  }
}

# =================================================================================================================
# The internal ALB (existing): a listener :8860 → the app's internal target group, /v1/ingest + /healthz only.
# statd's forward.url = http://<internal ALB DNS>:8860. Only the statd SG may connect (network.tf).
# =================================================================================================================

resource "aws_lb_listener" "internal_app" {
  load_balancer_arn = data.aws_lb.internal.arn
  port              = local.app_port
  protocol          = "HTTP"

  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = local.not_found.content_type
      message_body = local.not_found.message_body
      status_code  = local.not_found.status_code
    }
  }
}

resource "aws_lb_listener_rule" "internal_app" {
  listener_arn = aws_lb_listener.internal_app.arn
  priority     = 10

  condition {
    path_pattern {
      values = ["/v1/ingest", "/healthz"]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app_internal.arn
  }
}

# --- the rule tables (what tests/ pins; no secret: a header condition shows as `<name>×<number of values>`) -------

locals {
  public_rules = concat(
    [aws_lb_listener_rule.ingest_never_public],
    values(aws_lb_listener_rule.intake),
    [aws_lb_listener_rule.origin_other],
    values(aws_lb_listener_rule.admin),
    [aws_lb_listener_rule.admin_other],
  )
  tg_name = {
    (aws_lb_target_group.statd.arn)        = "statd:${local.statd_port}"
    (aws_lb_target_group.statd_live.arn)   = "statd:${local.statd_live_port}"
    (aws_lb_target_group.app.arn)          = "stats-app:${local.app_port}"
    (aws_lb_target_group.app_internal.arn) = "stats-app-int:${local.app_port}"
  }
  all_rules = concat(local.public_rules, [aws_lb_listener_rule.internal_app])
  rule_lines = [for r in local.all_rules : nonsensitive(join(" ", compact(concat(
    flatten([for c in r.condition : [for h in c.host_header : "host=${join(",", sort(h.values))}"]]),
    flatten([for c in r.condition : [for h in c.path_pattern : "path=${join(",", sort(h.values))}"]]),
    flatten([for c in r.condition : [for h in c.http_request_method : "method=${join(",", sort(h.values))}"]]),
    flatten([for c in r.condition : [for h in c.source_ip : "source=${join(",", sort(h.values))}"]]),
    flatten([for c in r.condition : [for h in c.http_header : "${lower(h.http_header_name)}×${length(h.values)}"]]),
    ["=>"],
    [for a in r.action : a.type == "forward" ? "forward:${lookup(local.tg_name, a.target_group_arn, "?")}" : "fixed:${a.fixed_response[0].status_code}"],
  ))))]
  listener_rule_table = { for i, r in local.public_rules : tostring(r.priority) => local.rule_lines[i] }
  internal_rule_table = { tostring(aws_lb_listener_rule.internal_app.priority) = local.rule_lines[length(local.public_rules)] }
}
