# upgrade-page — the "down for maintenance" page of www.gkoi.com and labs.gkoi.com, served by CloudFront itself so it
# shows while the site is parked (GKOIBuilder_AI docs/specs/SPEC-UPGRADE-SPLASH-V1.md + the operator's answers).
#
# A STAND-ALONE stack that only ADDS; it reads no other stack's state and changes no shared object:
#   - the KeyValueStore `gkoi-upgrade` (mode / started_at / message) — the switch; tools/gkoi-upgrade-page writes it;
#   - the CloudFront Function `gkoi-upgrade` (viewer-request, cloudfront-js-2.0, function.js + page.html built in);
#   - the SAFETY NET's origin: a private bucket holding ONE object, `_upgrade/index.html` (the page without a clock),
#     readable only by the two distributions through an origin access control. CloudFront's custom error responses
#     fetch their page from an ORIGIN (a function never answers that fetch), hence the bucket — README "Why a bucket".
#
# The www and labs distributions are HAND-MANAGED (not in Terraform): attaching the function and the error responses
# to them is the README's morning step (AWS CLI), with its roll-back. Applying this stack changes nothing a visitor sees.

locals {
  page = file("${path.module}/page.html")
  # The Function's own copy: the store's id and the page put into function.js (tests/function.test.mjs does the same).
  kvs_id = element(split("/", aws_cloudfront_key_value_store.upgrade.arn), 1)
  function_code = replace(
    replace(file("${path.module}/function.js"), "__KVS_ID__", local.kvs_id),
    "\"__PAGE_HTML__\"", jsonencode(local.page)
  )
  distribution_arns = [for id in values(var.distributions) : "arn:aws:cloudfront::${var.account_id}:distribution/${id}"]
}

# =================================================================================================================
# The switch
# =================================================================================================================

resource "aws_cloudfront_key_value_store" "upgrade" {
  name    = var.name
  comment = "The maintenance-page switch of www + labs: mode (on|off), started_at (ISO UTC), message. tools/gkoi-upgrade-page."
}

# The store starts with mode = off written down (the function treats a missing key as off too). The VALUE belongs to
# the tool from then on: Terraform never puts it back.
resource "aws_cloudfrontkeyvaluestore_key" "mode" {
  key_value_store_arn = aws_cloudfront_key_value_store.upgrade.arn
  key                 = "mode"
  value               = "off"

  lifecycle {
    ignore_changes = [value]
  }
}

resource "aws_cloudfront_function" "upgrade" {
  name                         = var.name
  runtime                      = "cloudfront-js-2.0"
  comment                      = "viewer-request: mode=on -> the maintenance page / the API's 503 JSON; else pass through"
  publish                      = true
  code                         = local.function_code
  key_value_store_associations = [aws_cloudfront_key_value_store.upgrade.arn]

  lifecycle {
    precondition {
      condition     = length(local.function_code) <= 10240
      error_message = "The function (function.js + page.html) is over CloudFront's 10 KB limit."
    }
  }
}

# =================================================================================================================
# The safety net's origin (custom error responses 502 / 503 / 504 → /_upgrade/index.html)
# =================================================================================================================

resource "aws_s3_bucket" "page" {
  bucket = var.bucket_name
}

resource "aws_s3_bucket_public_access_block" "page" {
  bucket                  = aws_s3_bucket.page.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "page" {
  bucket = aws_s3_bucket.page.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "page" {
  bucket = aws_s3_bucket.page.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # SSE-S3: CloudFront's OAC reads it with no key policy to manage
    }
  }
}

resource "aws_cloudfront_origin_access_control" "page" {
  name                              = "${var.name}-page"
  description                       = "www + labs read the maintenance page's bucket"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_iam_policy_document" "page" {
  statement {
    sid       = "TheTwoSiteDistributionsReadThePage"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.page.arn}/_upgrade/*"]
    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = local.distribution_arns
    }
  }

  statement {
    sid       = "TLSOnly"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.page.arn, "${aws_s3_bucket.page.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "page" {
  bucket     = aws_s3_bucket.page.id
  policy     = data.aws_iam_policy_document.page.json
  depends_on = [aws_s3_bucket_public_access_block.page]
}

# The page as it is in the repo: no data-started (the clock stays hidden — a down origin has no start time), no message.
resource "aws_s3_object" "page" {
  bucket        = aws_s3_bucket.page.id
  key           = "_upgrade/index.html"
  content       = local.page
  content_type  = "text/html; charset=utf-8"
  cache_control = "max-age=300"
  depends_on    = [aws_s3_bucket_ownership_controls.page]
}
