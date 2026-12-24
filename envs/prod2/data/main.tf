# data — two us-west-2 buckets: the live recordings archive (vod-archive-bucket.tf; va-compute reads its name) and the
# rehearsal's scratch bucket (rehearsal-bucket.tf; va-compute and media read its name).
#
# The site's disk and the product stores live in envs/prod2/va-data (us-east-1). Their old us-west-2 copies were removed by
# SPEC-PROD-OREGON-REMOVAL-V1 A10; what is kept of them, outside Terraform (that spec's step D): the RDS snapshots
# gkoi-prod2-pg-{cms,engine,fm,stats}-final (taken by the delete) and …-oregon-<date> (us-west-2 + us-east-1), the
# ElastiCache snapshots gkoi-prod2-valkey-{cms,engine,fm}-oregon-<date>, and the disk's AWS Backup recovery points.
# Kept from the shared stores retired on 2026-12-18 (docs/runbooks/RETIRE-OLD-SHARED-STORES.md): gkoi-prod2-pg-final,
# gkoi-prod2-pg-final-split-20261218 and ElastiCache gkoi-prod2-valkey-final-split-20261218.

# =================================================================================================================
# The retired shared stores' log groups, kept until their retention has run out (remove on or after 2027-01-17).
# =================================================================================================================

resource "aws_cloudwatch_log_group" "pg" {
  for_each          = toset(["postgresql", "upgrade"])
  name              = "/aws/rds/instance/gkoi-prod2-pg/${each.key}"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "valkey_slow" {
  name              = "/gkoi/prod2/valkey/slow-log"
  retention_in_days = 30
}

# =================================================================================================================
# The product stores' log groups: they stay in AWS, no longer in Terraform. Delete them by hand on or after 2027-01-23
# (SPEC-PROD-OREGON-REMOVAL-V1 B5).
# =================================================================================================================

removed {
  from = module.store.aws_cloudwatch_log_group.pg
  lifecycle {
    destroy = false
  }
}

removed {
  from = module.store.aws_cloudwatch_log_group.valkey_slow
  lifecycle {
    destroy = false
  }
}
