# statd's buffer: its OWN EFS file system (not the CMS one), encrypted, private subnets, backups OFF (the buffer is
# transient — the database is the record and is backed up), an access point at uid/gid 1000, mode 0700 (the image's user
# `statd`). Copied from envs/prod2/stats/stack (main.tf, network.tf); it lives HERE, not in va-stats, so that the disk
# copy (va-move) has a target before va-stats exists. The file system policy names the access point, so both are here.
#
# Its security group is created with NO rule: va-stats adds NFS from statd's group (it owns that group), va-move its own
# temporary one for the copy.

resource "aws_efs_file_system" "stats" {
  creation_token   = "gkoi-prod2-stats"
  encrypted        = true
  performance_mode = "generalPurpose"
  throughput_mode  = "elastic" # pay per GB moved: a ≤ 1.5 GB buffer that is near-empty in normal running
  tags             = { Name = "gkoi-prod2-stats" }
}

resource "aws_efs_backup_policy" "stats" {
  file_system_id = aws_efs_file_system.stats.id
  backup_policy {
    status = "DISABLED"
  }
}

resource "aws_security_group" "stats_efs" {
  name        = "gkoi-prod2-stats-efs"
  description = "statd buffer EFS: NFS from the statd tasks only"
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-stats-efs" }
}

resource "aws_efs_mount_target" "stats" {
  count           = length(local.net.home_private_subnet_ids)
  file_system_id  = aws_efs_file_system.stats.id
  subnet_id       = local.net.home_private_subnet_ids[count.index]
  security_groups = [aws_security_group.stats_efs.id]
}

resource "aws_efs_access_point" "statd" {
  file_system_id = aws_efs_file_system.stats.id

  posix_user {
    uid = 1000
    gid = 1000
  }

  root_directory {
    path = "/statd"
    creation_info {
      owner_uid   = 1000
      owner_gid   = 1000
      permissions = "0700"
    }
  }

  tags = { Name = "gkoi-prod2-statd-buffer" }
}

# TLS only; mounts only through a mount target AND only through statd's access point (a mount without it — which would
# act as root at the file system's root — is refused). No ClientRootAccess.
locals {
  efs_allow_conditions = [
    { test = "Bool", variable = "elasticfilesystem:AccessedViaMountTarget", values = ["true"] },
    { test = "StringEquals", variable = "elasticfilesystem:AccessPointArn", values = [aws_efs_access_point.statd.arn] },
  ]
}

data "aws_iam_policy_document" "stats_efs" {
  statement {
    sid     = "MountViaTargetsThroughStatdAccessPoint"
    effect  = "Allow"
    actions = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_efs_file_system.stats.arn]
    dynamic "condition" {
      for_each = local.efs_allow_conditions
      content {
        test     = condition.value.test
        variable = condition.value.variable
        values   = condition.value.values
      }
    }
  }
  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    resources = [aws_efs_file_system.stats.arn]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_efs_file_system_policy" "stats" {
  file_system_id = aws_efs_file_system.stats.id
  policy         = data.aws_iam_policy_document.stats_efs.json
}
