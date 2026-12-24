# Offline checks of what the data stack keeps (mock provider: no AWS call, no state). From envs/prod2/data:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/data hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
# A PLAN: the archive bucket has prevent_destroy, so an applied run could never be torn down.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

run "the_two_buckets_and_nothing_else" {
  command = plan

  assert {
    condition     = aws_s3_bucket.vod_archive.bucket == "gkoi-prod2-vod-archive-127214190346" && !aws_s3_bucket.vod_archive.force_destroy
    error_message = "the live recordings archive, never emptied by a delete"
  }
  assert {
    condition     = length(regexall("prevent_destroy = true", file("${path.module}/vod-archive-bucket.tf"))) == 1
    error_message = "the archive bucket keeps prevent_destroy"
  }
  assert {
    condition     = aws_s3_bucket.rehearsal_vods.bucket == "gkoi-prod2-rehearsal-vods-127214190346"
    error_message = "the rehearsal's scratch bucket"
  }
  # What va-compute and media read (the name itself is known only after an apply: it is the bucket's id).
  assert {
    condition     = jsonencode(keys(output.vod_archive_bucket)) == jsonencode(["arn", "name", "region"]) && output.vod_archive_bucket.region == "us-west-2"
    error_message = "the output vod_archive_bucket: name, arn, region"
  }
  assert {
    condition     = jsonencode(keys(output.rehearsal_vods_bucket)) == jsonencode(["arn", "days", "name", "region"]) && output.rehearsal_vods_bucket.region == "us-west-2" && output.rehearsal_vods_bucket.days == 3
    error_message = "the output rehearsal_vods_bucket: name, arn, region, days"
  }
  assert {
    condition = (
      jsonencode(sort([for k, g in aws_cloudwatch_log_group.pg : g.name])) == jsonencode(["/aws/rds/instance/gkoi-prod2-pg/postgresql", "/aws/rds/instance/gkoi-prod2-pg/upgrade"]) &&
      aws_cloudwatch_log_group.valkey_slow.name == "/gkoi/prod2/valkey/slow-log" &&
      alltrue([for g in concat(values(aws_cloudwatch_log_group.pg), [aws_cloudwatch_log_group.valkey_slow]) : g.retention_in_days == 30])
    )
    error_message = "the retired shared stores keep exactly their three log groups (30-day retention) until 2027-01-17"
  }
  # No database, Valkey, disk, security group or secret; no module; no other stack's state.
  assert {
    condition = jsonencode(sort(distinct(flatten([for f in fileset(path.module, "*.tf") : regexall("(?m)^(resource \"[a-z0-9_]+|data \"[a-z0-9_]+|module)", file("${path.module}/${f}"))])))) == jsonencode(sort([
      "data \"aws_iam_policy_document", "resource \"aws_cloudwatch_log_group", "resource \"aws_s3_bucket", "resource \"aws_s3_bucket_lifecycle_configuration",
      "resource \"aws_s3_bucket_ownership_controls", "resource \"aws_s3_bucket_policy", "resource \"aws_s3_bucket_public_access_block",
      "resource \"aws_s3_bucket_server_side_encryption_configuration",
    ]))
    error_message = "a resource type, a module or another state read beyond the buckets and the old log groups"
  }
}
