# Offline check of what is left of db-restore after the old shared stores were retired (2026-12-18,
# docs/runbooks/RETIRE-OLD-SHARED-STORES.md): the transit bucket (unchanged) and the split's log group (until its
# retention ends), nothing else — no task, role or run config, and no other stack's state read. Mock provider: no AWS
# call, no state. From the repo root:
#   docker run --rm -v "$PWD":/w -w /w/envs/prod2/db-restore --entrypoint sh hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::gkoi-prod2-db-transit-127214190346", id = "gkoi-prod2-db-transit-127214190346" }
  }
}

run "only_the_bucket_and_the_log_group" {
  command = plan

  assert {
    condition     = aws_s3_bucket.transit.bucket == "gkoi-prod2-db-transit-127214190346" && aws_s3_bucket_lifecycle_configuration.transit.rule[0].expiration[0].days == 7
    error_message = "the transit bucket is unchanged (name, 7-day expiry)"
  }
  assert {
    condition     = aws_cloudwatch_log_group.restore.name == "/gkoi/prod2/ecs/db-restore" && aws_cloudwatch_log_group.restore.retention_in_days == 30
    error_message = "the split's log group stays, with its 30-day retention, until its logs have expired"
  }
  assert {
    condition     = output.log_group == "/gkoi/prod2/ecs/db-restore"
    error_message = "outputs: the bucket and the log group only"
  }
}
