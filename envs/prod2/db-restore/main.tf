# db-restore — EMPTY (SPEC-PROD-OREGON-REMOVAL-V1 A1). It held the transit bucket of the 2026-11 database move. The directory
# goes in step B5; its state object stays in S3.

# /gkoi/prod2/ecs/db-restore stays in AWS, no longer in Terraform. Delete it by hand on or after 2027-01-17 (step B5).
removed {
  from = aws_cloudwatch_log_group.restore
  lifecycle {
    destroy = false
  }
}
