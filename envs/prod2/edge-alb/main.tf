# edge-alb — EMPTY (SPEC-PROD-OREGON-REMOVAL-V1 A8). It held the old us-west-2 load balancers, their rules, certificate and
# two secrets; the live ones are stack va-edge-alb (us-east-1). The directory goes in step B5; its state object stays in S3.

# NEVER DELETE THESE RECORDS. ACM's validation CNAME for a name is the same for every certificate of that name in the
# account, so these also renew the certificate the live us-east-1 load balancer uses. Without them nothing breaks at once:
# the renewal fails months later and the whole site loses https. They stay in Route 53, no longer in Terraform.
removed {
  from = aws_route53_record.validation
  lifecycle {
    destroy = false
  }
}
