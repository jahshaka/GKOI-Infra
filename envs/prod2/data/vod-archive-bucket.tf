# The engine's PRIVATE archive of deleted recordings (1.1.8 P7; GKOIBuilder_AI SPEC-RECORDINGS-ARCHIVE-DELETE-V1 E2 +
# SPEC-DELETED-RECORDINGS-LINKS-V1 S4; runbook PROD-118-STOPPED-RELEASE-DRAFT §0b "DELETED RECORDINGS"). When an owner
# deletes a recording the engine worker COPIES its files here server-side (CopyObject, the same role, the same region)
# and removes them from gkoi-beta-vods, so the old vod.gkoi.com addresses stop answering; a restore copies them back,
# an admin erase deletes them. compute sets VOD_ARCHIVE_BUCKET (engine api + worker) from this stack's output and gives
# the engine task roles List / Get / Put / Delete on it. Here (beside the rehearsal's scratch bucket) because compute
# already reads this stack: data → compute, no stack reading a later one.
#
# Private by construction: public access blocked, owner-enforced (no ACLs), SSE-S3 (as gkoi-beta-vods: no KMS grant
# needed for the server-side copy), TLS only. NOT the origin of any CloudFront distribution and never named in a URL
# the engine builds for the public (an admin opens an archived recording through the engine). No expiry: an
# archive is kept until an admin erases it. No versioning: an erase must really erase. force_destroy off and
# prevent_destroy on — a plan that would delete this bucket stops.

variable "vod_archive_bucket" {
  type    = string
  default = "gkoi-prod2-vod-archive-127214190346"
}

resource "aws_s3_bucket" "vod_archive" {
  bucket        = var.vod_archive_bucket
  force_destroy = false
  tags          = { Name = var.vod_archive_bucket, purpose = "vod-archive" }

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_public_access_block" "vod_archive" {
  bucket                  = aws_s3_bucket.vod_archive.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "vod_archive" {
  bucket = aws_s3_bucket.vod_archive.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "vod_archive" {
  bucket = aws_s3_bucket.vod_archive.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Only the clean-up of an interrupted multipart upload (the worker copies single-part; this is a safety net). No
# expiration rule: archived recordings are kept.
resource "aws_s3_bucket_lifecycle_configuration" "vod_archive" {
  bucket = aws_s3_bucket.vod_archive.id
  rule {
    id     = "abort-incomplete-multipart"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

data "aws_iam_policy_document" "vod_archive" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.vod_archive.arn, "${aws_s3_bucket.vod_archive.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "vod_archive" {
  bucket     = aws_s3_bucket.vod_archive.id
  policy     = data.aws_iam_policy_document.vod_archive.json
  depends_on = [aws_s3_bucket_public_access_block.vod_archive]
}

output "vod_archive_bucket" {
  description = "The engine's private archive of deleted recordings (compute: VOD_ARCHIVE_BUCKET on the api + worker, and the engine task roles' archive grants)."
  value = {
    name   = aws_s3_bucket.vod_archive.id
    arn    = aws_s3_bucket.vod_archive.arn
    region = "us-west-2"
  }
}
