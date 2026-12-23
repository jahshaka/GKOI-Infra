# The disk copies (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B11), run by tools/gkoi-move-efs: DataSync, the site disk and statd's
# buffer, us-west-2 → us-east-1.
#
# WHERE THINGS LIVE. A location lives in the region of its disk, because its network interfaces go into that disk's VPC:
# the source locations are in us-west-2, the destination locations in us-east-1. DataSync wants one of the two locations in
# the region the task runs in: the tasks are in us-east-1, with their log group and the operators' rights. No agent (both
# ends are EFS), no use of the VPC peering.
#
# THE SOURCE IS THE LIVE DISK. Its file system policy lets ANY client with a mount target write, so a role without a write
# right is not enough: the source role carries an explicit Deny, which wins over that policy.
#
# THE TARGET LOSES WHAT THE SOURCE DOES NOT HAVE. Once the site runs in us-east-1 a run would erase new uploads, so the
# tasks exist only while this stack is applied with home = usw2 (the apply at S15 removes them); between S0 and S15 the
# tool guards.
#
# Ownership: both access points force the SAME uid, so what is copied keeps its owner. A file on the source with another
# owner makes the verification, and so the run, fail; it is never passed over.

locals {
  efs_log_group = "/gkoi/prod2/ecs/move-efs"

  efs_disks = merge(
    # A va-data state without the disks (it is applied first) gives no copy at all, and the tool says so.
    contains(keys(local.new), "efs_id") ? {
      cms = {
        token      = "gkoi-prod2-cms"
        old_sg     = "gkoi-prod2-efs"
        path       = "/cms-content"
        uid        = 33
        new_fs_arn = local.new.efs_arn
        new_ap_arn = local.new.efs_cms_content_access_point_arn
        new_sg_id  = local.new.efs_security_group_id
      }
    } : {},
    contains(keys(local.new), "stats_efs_id") ? {
      stats = {
        token      = "gkoi-prod2-stats"
        old_sg     = "gkoi-prod2-stats-efs"
        path       = "/statd"
        uid        = 1000
        new_fs_arn = local.new.stats_efs_arn
        new_ap_arn = local.new.stats_efs_access_point_arn
        new_sg_id  = local.new.stats_efs_security_group_id
      }
    } : {},
  )
  efs_tasks = local.control_home == "usw2" ? local.efs_disks : {}

  assume_datasync = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "datasync.amazonaws.com" }
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        # Two regions: a location's region, and the task's.
        ArnLike = { "aws:SourceArn" = [for r in [local.region, local.old_region] : "arn:aws:datasync:${r}:${var.account_id}:*"] }
      }
    }]
  })
}

# =================================================================================================================
# The old side, looked up: no output of the old stacks names its access points or security groups
# =================================================================================================================

data "terraform_remote_state" "old_network" {
  count   = length(local.efs_disks) > 0 ? 1 : 0
  backend = "s3"
  config = {
    bucket = var.state_bucket
    key    = "prod2/network/terraform.tfstate"
    region = "us-west-2"
  }
}

data "aws_efs_file_system" "old" {
  provider       = aws.usw2
  for_each       = local.efs_disks
  creation_token = each.value.token
}

data "aws_efs_access_points" "old" {
  provider       = aws.usw2
  for_each       = local.efs_disks
  file_system_id = data.aws_efs_file_system.old[each.key].file_system_id
}

data "aws_efs_access_point" "old" {
  provider        = aws.usw2
  for_each        = local.efs_disks
  access_point_id = one(data.aws_efs_access_points.old[each.key].ids)
}

data "aws_security_group" "old_efs" {
  provider = aws.usw2
  for_each = local.efs_disks
  name     = each.value.old_sg
  vpc_id   = data.terraform_remote_state.old_network[0].outputs.home_vpc_id
}

# =================================================================================================================
# The network path: per disk one group at each end, out to that disk's group on 2049, nothing in
# =================================================================================================================

resource "aws_security_group" "efs_source" {
  provider    = aws.usw2
  for_each    = local.efs_disks
  name        = "gkoi-prod2-move-efs-${each.key}"
  description = "TEMPORARY (va-move): DataSync reads the old ${each.key} disk. NFS out to it; nothing in."
  vpc_id      = data.terraform_remote_state.old_network[0].outputs.home_vpc_id
  tags        = { Name = "gkoi-prod2-move-efs-${each.key}" }
}

resource "aws_vpc_security_group_egress_rule" "efs_source" {
  provider                     = aws.usw2
  for_each                     = local.efs_disks
  security_group_id            = aws_security_group.efs_source[each.key].id
  description                  = "TEMPORARY (va-move): NFS to the old ${each.key} disk"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = data.aws_security_group.old_efs[each.key].id
}

resource "aws_vpc_security_group_ingress_rule" "efs_source" {
  provider                     = aws.usw2
  for_each                     = local.efs_disks
  security_group_id            = data.aws_security_group.old_efs[each.key].id
  description                  = "TEMPORARY (va-move): NFS from DataSync"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = aws_security_group.efs_source[each.key].id
}

resource "aws_security_group" "efs_target" {
  for_each    = local.efs_disks
  name        = "gkoi-prod2-move-efs-${each.key}"
  description = "TEMPORARY (va-move): DataSync writes the new ${each.key} disk. NFS out to it; nothing in."
  vpc_id      = local.net.home_vpc_id
  tags        = { Name = "gkoi-prod2-move-efs-${each.key}" }
}

resource "aws_vpc_security_group_egress_rule" "efs_target" {
  for_each                     = local.efs_disks
  security_group_id            = aws_security_group.efs_target[each.key].id
  description                  = "TEMPORARY (va-move): NFS to the new ${each.key} disk"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = each.value.new_sg_id
}

resource "aws_vpc_security_group_ingress_rule" "efs_target" {
  for_each                     = local.efs_disks
  security_group_id            = each.value.new_sg_id
  description                  = "TEMPORARY (va-move): NFS from DataSync"
  ip_protocol                  = "tcp"
  from_port                    = 2049
  to_port                      = 2049
  referenced_security_group_id = aws_security_group.efs_target[each.key].id
}

# =================================================================================================================
# Roles: per disk one that reads the old side and one that writes the new side
# =================================================================================================================

resource "aws_iam_role" "efs_source" {
  for_each           = local.efs_disks
  name               = "gkoi-prod2-task-move-efs-${each.key}-source-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_datasync
  tags               = { product = each.key }
}

resource "aws_iam_role_policy" "efs_source" {
  for_each = local.efs_disks
  name     = "read-the-old-disk"
  role     = aws_iam_role.efs_source[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "MountThroughTheAccessPoint"
        Effect    = "Allow"
        Action    = "elasticfilesystem:ClientMount"
        Resource  = data.aws_efs_file_system.old[each.key].arn
        Condition = { StringEquals = { "elasticfilesystem:AccessPointArn" = data.aws_efs_access_point.old[each.key].arn } }
      },
      {
        Sid      = "NeverWriteAnyDisk"
        Effect   = "Deny"
        Action   = ["elasticfilesystem:ClientWrite", "elasticfilesystem:ClientRootAccess"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_iam_role" "efs_target" {
  for_each           = local.efs_disks
  name               = "gkoi-prod2-task-move-efs-${each.key}-target-use1"
  path               = "/gkoi/"
  assume_role_policy = local.assume_datasync
  tags               = { product = each.key }
}

resource "aws_iam_role_policy" "efs_target" {
  for_each = local.efs_disks
  name     = "write-the-new-disk"
  role     = aws_iam_role.efs_target[each.key].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "MountAndWriteThroughTheAccessPoint"
        Effect    = "Allow"
        Action    = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"]
        Resource  = each.value.new_fs_arn
        Condition = { StringEquals = { "elasticfilesystem:AccessPointArn" = each.value.new_ap_arn } }
      },
      {
        Sid         = "NoOtherDisk"
        Effect      = "Deny"
        Action      = "elasticfilesystem:Client*"
        NotResource = each.value.new_fs_arn
      },
    ]
  })
}

# =================================================================================================================
# The log. A Basic mode task writes to a group of our choice, which needs a resource policy of the logs service.
# =================================================================================================================

resource "aws_cloudwatch_log_group" "efs" {
  name              = local.efs_log_group
  retention_in_days = 30
}

resource "aws_cloudwatch_log_resource_policy" "efs" {
  policy_name = "gkoi-prod2-move-efs"
  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DataSyncWritesTheMovesLog"
      Effect    = "Allow"
      Principal = { Service = "datasync.amazonaws.com" }
      Action    = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource  = "arn:aws:logs:${local.region}:${var.account_id}:log-group:${local.efs_log_group}:*"
      Condition = {
        StringEquals = { "aws:SourceAccount" = var.account_id }
        ArnLike      = { "aws:SourceArn" = "arn:aws:datasync:${local.region}:${var.account_id}:task/*" }
      }
    }]
  })
}

# =================================================================================================================
# Locations and tasks
# =================================================================================================================

resource "aws_datasync_location_efs" "source" {
  provider                    = aws.usw2
  for_each                    = local.efs_disks
  efs_file_system_arn         = data.aws_efs_file_system.old[each.key].arn
  access_point_arn            = data.aws_efs_access_point.old[each.key].arn
  file_system_access_role_arn = aws_iam_role.efs_source[each.key].arn
  in_transit_encryption       = "TLS1_2"

  ec2_config {
    # Every private subnet of the old home has a mount target of both disks.
    subnet_arn          = "arn:aws:ec2:${local.old_region}:${var.account_id}:subnet/${data.terraform_remote_state.old_network[0].outputs.home_private_subnet_ids[0]}"
    security_group_arns = [aws_security_group.efs_source[each.key].arn]
  }

  tags = { Name = "gkoi-prod2-move-efs-${each.key}-source" }

  lifecycle {
    precondition {
      condition = (
        try(data.aws_efs_access_point.old[each.key].root_directory[0].path, "") == each.value.path
        && try(data.aws_efs_access_point.old[each.key].posix_user[0].uid, -1) == each.value.uid
      )
      error_message = "${each.key}: the old disk's access point is not ${each.value.path} as uid ${each.value.uid}."
    }
    precondition {
      condition     = strcontains(data.aws_efs_file_system.old[each.key].arn, ":${local.old_region}:")
      error_message = "${each.key}: the source disk is not in ${local.old_region}."
    }
  }

  depends_on = [aws_iam_role_policy.efs_source, aws_vpc_security_group_egress_rule.efs_source, aws_vpc_security_group_ingress_rule.efs_source]
}

resource "aws_datasync_location_efs" "target" {
  for_each                    = local.efs_disks
  efs_file_system_arn         = each.value.new_fs_arn
  access_point_arn            = each.value.new_ap_arn
  file_system_access_role_arn = aws_iam_role.efs_target[each.key].arn
  in_transit_encryption       = "TLS1_2"

  ec2_config {
    subnet_arn          = "arn:aws:ec2:${local.region}:${var.account_id}:subnet/${local.net.home_private_subnet_ids[0]}"
    security_group_arns = [aws_security_group.efs_target[each.key].arn]
  }

  tags = { Name = "gkoi-prod2-move-efs-${each.key}-target" }

  lifecycle {
    precondition {
      condition     = startswith(each.value.new_fs_arn, "arn:aws:elasticfilesystem:${local.region}:")
      error_message = "${each.key}: the DESTINATION disk is not in ${local.region}."
    }
  }

  depends_on = [aws_iam_role_policy.efs_target, aws_vpc_security_group_egress_rule.efs_target, aws_vpc_security_group_ingress_rule.efs_target]
}

resource "aws_datasync_task" "efs" {
  for_each                 = local.efs_tasks
  name                     = "gkoi-prod2-move-efs-${each.key}"
  source_location_arn      = aws_datasync_location_efs.source[each.key].arn
  destination_location_arn = aws_datasync_location_efs.target[each.key].arn
  cloudwatch_log_group_arn = aws_cloudwatch_log_group.efs.arn
  # Enhanced mode logs only to /aws/datasync and wants a service-linked role; these disks are small.
  task_mode = "BASIC"

  options {
    transfer_mode          = "CHANGED"
    preserve_deleted_files = "REMOVE" # delete on the target what is gone from the source
    overwrite_mode         = "ALWAYS"
    verify_mode            = "ONLY_FILES_TRANSFERRED"
    uid                    = "INT_VALUE"
    gid                    = "INT_VALUE"
    posix_permissions      = "PRESERVE"
    mtime                  = "PRESERVE"
    atime                  = "BEST_EFFORT" # Basic mode allows no other value beside a preserved mtime
    preserve_devices       = "NONE"
    log_level              = "BASIC" # errors only: the names of users' files stay out of the log
  }

  tags = { product = each.key }

  depends_on = [aws_cloudwatch_log_resource_policy.efs]
}

# What tools/gkoi-move-efs needs (no secret in it).
resource "aws_ssm_parameter" "efs_run_config" {
  name = "/gkoi/prod2/move/efs-run-config"
  type = "String"
  value = jsonencode({
    home      = local.control_home
    log_group = aws_cloudwatch_log_group.efs.name
    disks = { for d, t in aws_datasync_task.efs : d => {
      task_arn             = t.arn
      source_location      = aws_datasync_location_efs.source[d].arn
      source_disk          = data.aws_efs_file_system.old[d].arn
      destination_location = aws_datasync_location_efs.target[d].arn
      destination_disk     = local.efs_disks[d].new_fs_arn
    } }
  })
}
