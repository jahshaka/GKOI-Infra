# Offline checks of the stats stack (mock AWS provider: no AWS call, no state; the random provider runs for real).
# By hand, from the repo root:
#   docker run --rm --cpuset-cpus=2-31 --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/stats hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
# What is pinned: the repositories are the same objects at either stage; stats.gkoi.com's distribution (https-only, nothing
# cached, no /v1/ingest, the origin locked by the header), its certificate and the records; the origin lock's value handed
# to va-stats; the five old MATCHD_KEY_* secrets; and nothing else. The load balancer's rules, statd and the app:
# envs/prod2/va-stats/tests/plan.tftest.hcl.

mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = { zone_id = "Z000000000000000000" }
  }
}

# us-east-1: only the CloudFront certificate.
mock_provider "aws" {
  alias = "use1"
  mock_resource "aws_acm_certificate_validation" {
    defaults = { certificate_arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002" }
  }
  mock_resource "aws_acm_certificate" {
    defaults = {
      arn = "arn:aws:acm:us-east-1:127214190346:certificate/00000000-0000-0000-0000-000000000002"
      domain_validation_options = [
        { domain_name = "stats.gkoi.com", resource_record_name = "_x.stats.gkoi.com.", resource_record_type = "CNAME", resource_record_value = "_y.acm-validations.aws." },
      ]
    }
  }
}

override_data {
  target = data.terraform_remote_state.va_edge
  values = {
    outputs = {
      alb_dns_name = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com"
      alb_zone_id  = "Z35SXDOTRQ7X7K"
    }
  }
}

run "repos_only" {
  command = apply

  variables {
    stage = "repos"
  }

  assert {
    condition     = length(module.stack) == 0
    error_message = "stage = repos must create nothing but the repositories"
  }
  assert {
    condition     = jsonencode(sort([for r in aws_ecr_repository.stats : r.name])) == jsonencode(["gkoi/statd", "gkoi/stats-app"])
    error_message = "the two repositories"
  }
  assert {
    condition     = alltrue([for r in aws_ecr_repository.stats : r.image_tag_mutability == "IMMUTABLE" && r.image_scanning_configuration[0].scan_on_push])
    error_message = "immutable tags + scan on push"
  }
  assert {
    condition     = output.matchd_key_secrets == null && output.endpoints == null
    error_message = "nothing else before stage = full"
  }
}

# The live stack: the committed defaults.
run "the_global_half" {
  command = apply

  assert {
    condition     = jsonencode(output.repositories) == jsonencode(run.repos_only.repositories)
    error_message = "the stage switch must not touch the repositories"
  }

  # --- CloudFront ----------------------------------------------------------------------------------------------
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.viewer_protocol_policies) == jsonencode(["https-only"])
    error_message = "every behaviour https-only (no redirects)"
  }
  # No behaviour for /v1/ingest.
  assert {
    condition     = jsonencode(sort(output.endpoints.cloudfront.ordered_paths)) == jsonencode(["/healthz", "/v1/collect", "/v1/events/*", "/v1/sources/gkoi-live/events"])
    error_message = "the statd behaviours: ${jsonencode(output.endpoints.cloudfront.ordered_paths)}"
  }
  # Every statd behaviour: the MANAGED AllViewerExceptHostHeader origin request policy (Authorization, Content-Encoding,
  # the X-Matchd-* headers, CloudFront-Viewer-Address / -Country; the origin's own Host) and caching disabled.
  assert {
    condition     = alltrue([for p, b in output.endpoints.cloudfront.ordered : b.origin_request_policy == "b689b0a8-53d0-40ab-baf2-68738e2966ac" && b.cache_policy == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad"]) && length(output.endpoints.cloudfront.ordered) == 4
    error_message = "each statd behaviour: AllViewerExceptHostHeader + CachingDisabled: ${jsonencode(output.endpoints.cloudfront.ordered)}"
  }
  assert {
    condition     = output.endpoints.cloudfront.ordered["/healthz"].methods == "GET,HEAD" && output.endpoints.cloudfront.default_cache_policy == "4135ea2d-6df8-44a3-9df3-4b5a84be39ad" && output.endpoints.cloudfront.ordered["/v1/collect"].methods == "DELETE,GET,HEAD,OPTIONS,PATCH,POST,PUT"
    error_message = "/healthz: CloudFront's smallest method set (GET, HEAD); the intakes take POST"
  }
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.default_methods) == jsonencode(["GET", "HEAD"]) && jsonencode(output.endpoints.cloudfront.aliases) == jsonencode(["stats.gkoi.com"])
    error_message = "the default behaviour: GET/HEAD only"
  }
  assert {
    condition     = jsonencode(output.endpoints.cloudfront.origins) == jsonencode([{ domain = "stats-origin.gkoi.com", protocol = "https-only", headers = ["X-Origin-Verify"] }])
    error_message = "one origin, https, locked by the header"
  }

  # --- DNS + the origin lock --------------------------------------------------------------------------------------
  assert {
    condition     = jsonencode(output.endpoints.dns) == jsonencode(["stats-admin.gkoi.com A alias", "stats-origin.gkoi.com A alias", "stats.gkoi.com A alias", "stats.gkoi.com AAAA alias"])
    error_message = "the records: ${jsonencode(output.endpoints.dns)}"
  }
  assert {
    condition = jsonencode(module.stack[0].alb_host_targets) == jsonencode({
      "stats-admin.gkoi.com"  = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com Z35SXDOTRQ7X7K"
      "stats-origin.gkoi.com" = "gkoi-prod2-alb-9.us-east-1.elb.amazonaws.com Z35SXDOTRQ7X7K"
    })
    error_message = "both records are on va-edge-alb's load balancer: ${jsonencode(module.stack[0].alb_host_targets)}"
  }
  assert {
    condition     = nonsensitive(length(output.origin_lock)) == 64
    error_message = "origin_lock hands va-stats the 64-character value"
  }

  # --- what is left of the old side, and nothing more --------------------------------------------------------------
  assert {
    condition     = jsonencode(keys(output.matchd_key_secrets)) == jsonencode([for r in ["apne1", "apse1", "euc1", "use1", "usw2"] : "gkoi/prod2/stats/MATCHD_KEY_${r}"])
    error_message = "the five regions' key secrets, no other: ${jsonencode(keys(output.matchd_key_secrets))}"
  }
  assert {
    condition = jsonencode(sort(flatten([
      for f in setunion(fileset(path.module, "*.tf"), fileset(path.module, "stack/*.tf")) : [for r in regexall("(?m)^resource \"([a-z0-9_]+)\" \"([a-z0-9_]+)\"", file("${path.module}/${f}")) : join(".", r)]
      ]))) == jsonencode(sort([
      "aws_ecr_repository.stats", "aws_ecr_lifecycle_policy.stats", "aws_ecr_repository_policy.stats_push",
      "aws_acm_certificate.cf", "aws_route53_record.cf_validation", "aws_acm_certificate_validation.cf",
      "aws_cloudfront_distribution.stats", "aws_route53_record.public", "aws_route53_record.alb_host",
      "random_password.origin_verify", "aws_secretsmanager_secret.stats",
    ]))
    error_message = "a resource beyond the global half (no ECS, load balancer, EFS, role or security group here), or one missing"
  }
}

run "bad_stage_refused" {
  command = plan
  variables {
    stage = "everything"
  }
  expect_failures = [var.stage]
}
