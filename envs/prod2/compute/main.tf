# compute — EMPTY (SPEC-PROD-OREGON-REMOVAL-V1 A6). It held the old us-west-2 control plane: the ECS cluster gkoi-prod2, its
# services, task definitions, roles and app secrets; the live ones are stack va-compute (us-east-1). The directory goes in
# step B5; its state object stays in S3.

# /gkoi/prod2/ecs/engine-edge (us-west-2) stays in AWS, no longer in Terraform. Delete it by hand on or after 2027-01-23
# (step B5).
removed {
  from = aws_cloudwatch_log_group.engine_edge
  lifecycle {
    destroy = false
  }
}
