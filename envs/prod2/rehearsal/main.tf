# rehearsal — EMPTY (SPEC-PROD-OREGON-REMOVAL-V1 A2). It held the go-live rehearsal's one-off task on the old control plane;
# driver/ and README.md describe it. The directory goes in step B5; its state object stays in S3.

# /gkoi/prod2/ecs/rehearsal-driver stays in AWS, no longer in Terraform. It is deleted by hand in step B5.
removed {
  from = aws_cloudwatch_log_group.driver
  lifecycle {
    destroy = false
  }
}
