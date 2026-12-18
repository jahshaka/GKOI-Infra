# db-restore — what is left of the database moves' one-off stack after the retirement of the old shared stores
# (2026-12-18, docs/runbooks/RETIRE-OLD-SHARED-STORES.md).
#
# REMOVED on 2026-12-18 (the no-crossover split was a one-time job; operator 2026-12-17): the split's one-off tasks
# gkoi-prod2-db-copy-{cms,engine,fm} and gkoi-prod2-valkey-keys-engine with their execution roles
# gkoi-prod2-exec-db-split-{cms,engine,fm,engine-keys}, the run config /gkoi/prod2/db-restore/run-config, the scripts
# (restore.sh, copy.sh, valkey-keys.sh) and tools/gkoi-db-split. Earlier (revision 5): the snapshot-era prune / flush
# tasks and the 2026-11 Lightsail → RDS restore tasks.
#
# KEPT, on purpose:
#   - the transit bucket of the 2026-11 Lightsail → RDS move (empty, objects expire after transit_days): its removal is
#     a separate decision, not part of the agreed retirement scope;
#   - the log group /gkoi/prod2/ecs/db-restore (30-day retention): it holds the split's task logs of 2026-12-17. Remove
#     it on or after 2027-01-17, when the last of them has expired (the runbook's step 7).
# Nothing here reads another stack's state any more.

# =================================================================================================================
# The transit bucket: private, SSE-S3, TLS only, objects expire after transit_days.
# =================================================================================================================

resource "aws_s3_bucket" "transit" {
  bucket = var.transit_bucket
}

resource "aws_s3_bucket_public_access_block" "transit" {
  bucket                  = aws_s3_bucket.transit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "transit" {
  bucket = aws_s3_bucket.transit.id
  rule {
    id     = "expire-dumps"
    status = "Enabled"
    filter {}
    expiration {
      days = var.transit_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "transit" {
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.transit.arn, "${aws_s3_bucket.transit.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "transit" {
  bucket     = aws_s3_bucket.transit.id
  policy     = data.aws_iam_policy_document.transit.json
  depends_on = [aws_s3_bucket_public_access_block.transit]
}

# The split's task logs (2026-12-17), kept until they expire: remove this resource on or after 2027-01-17.
resource "aws_cloudwatch_log_group" "restore" {
  name              = "/gkoi/prod2/ecs/db-restore"
  retention_in_days = 30
}
