# Offline checks of va-move's disk copies and probes (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B11): mock providers, no AWS call, no
# state. The tool and the scripts themselves are proven in tools/tests/move-efs/run.sh.

mock_provider "aws" {
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_data "aws_ec2_managed_prefix_list" {
    defaults = { id = "pl-s3use1" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/another" }
  }
}

mock_provider "aws" {
  alias = "usw2"
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id             = "vpc-new"
      home_cidr               = "10.60.0.0/16"
      home_private_subnet_ids = ["subnet-new1", "subnet-new2"]
      home_private_cidrs      = ["10.60.128.0/20", "10.60.144.0/20"]
      edge_cidrs              = { usw2 = "10.10.0.0/16" }
      cluster_arn             = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}

override_data {
  target = data.terraform_remote_state.old_network[0]
  values = {
    outputs = {
      home_vpc_id             = "vpc-old"
      home_private_subnet_ids = ["subnet-old1", "subnet-old2"]
    }
  }
}

override_data {
  target = data.terraform_remote_state.va_data
  values = {
    outputs = {
      efs_id                           = "fs-new-cms"
      efs_arn                          = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-cms"
      efs_cms_content_access_point_id  = "fsap-new-cms"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-new-cms"
      efs_security_group_id            = "sg-new-efs"
      stats_efs_id                     = "fs-new-stats"
      stats_efs_arn                    = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-stats"
      stats_efs_access_point_id        = "fsap-new-stats"
      stats_efs_access_point_arn       = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-new-stats"
      stats_efs_security_group_id      = "sg-new-stats-efs"
      product_db = { for p in ["cms", "engine", "fm", "stats"] : p => {
        endpoint = "gkoi-prod2-pg-${p}.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-new-pg-${p}", master_secret_arn = "arn:new-master-${p}"
      } }
      product_valkey = { for p in ["cms", "engine", "fm"] : p => { secret_arn = "arn:new-valkey-${p}", security_group_id = "sg-new-vk-${p}" } }
    }
  }
}

override_data {
  target = data.terraform_remote_state.old_data
  values = {
    outputs = {
      product_db = { for p in ["cms", "engine", "fm", "stats"] : p => {
        endpoint = "gkoi-prod2-pg-${p}.o.us-west-2.rds.amazonaws.com", port = 5432, security_group_id = "sg-old-pg-${p}"
      } }
      product_valkey = { engine = { security_group_id = "sg-old-vk-engine" } }
    }
  }
}

override_data {
  target = data.aws_secretsmanager_secret.app_pw["fm"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-fm" }
}

# --- the old disks, as the lookups find them ---

override_data {
  target = data.aws_efs_file_system.old["cms"]
  values = { file_system_id = "fs-old-cms", arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old-cms" }
}
override_data {
  target = data.aws_efs_file_system.old["stats"]
  values = { file_system_id = "fs-old-stats", arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old-stats" }
}
override_data {
  target = data.aws_efs_access_points.old["cms"]
  values = { ids = ["fsap-old-cms"] }
}
override_data {
  target = data.aws_efs_access_points.old["stats"]
  values = { ids = ["fsap-old-stats"] }
}
override_data {
  target = data.aws_efs_access_point.old["cms"]
  values = {
    arn            = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-old-cms"
    root_directory = [{ path = "/cms-content", creation_info = [] }]
    posix_user     = [{ uid = 33, gid = 33, secondary_gids = [] }]
  }
}
override_data {
  target = data.aws_efs_access_point.old["stats"]
  values = {
    arn            = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-old-stats"
    root_directory = [{ path = "/statd", creation_info = [] }]
    posix_user     = [{ uid = 1000, gid = 1000, secondary_gids = [] }]
  }
}
override_data {
  target = data.aws_security_group.old_efs["cms"]
  values = { id = "sg-old-efs" }
}
override_data {
  target = data.aws_security_group.old_efs["stats"]
  values = { id = "sg-old-stats-efs" }
}

# --- what the asserts tell apart ---

override_resource {
  target = aws_security_group.efs_source["cms"]
  values = { id = "sg-src-cms", arn = "arn:aws:ec2:us-west-2:127214190346:security-group/sg-src-cms" }
}
override_resource {
  target = aws_security_group.efs_source["stats"]
  values = { id = "sg-src-stats", arn = "arn:aws:ec2:us-west-2:127214190346:security-group/sg-src-stats" }
}
override_resource {
  target = aws_security_group.efs_target["cms"]
  values = { id = "sg-dst-cms", arn = "arn:aws:ec2:us-east-1:127214190346:security-group/sg-dst-cms" }
}
override_resource {
  target = aws_security_group.efs_target["stats"]
  values = { id = "sg-dst-stats", arn = "arn:aws:ec2:us-east-1:127214190346:security-group/sg-dst-stats" }
}
override_resource {
  target = aws_security_group.probes
  values = { id = "sg-probes" }
}
override_resource {
  target = aws_iam_role.efs_source["cms"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/src-cms" }
}
override_resource {
  target = aws_iam_role.efs_source["stats"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/src-stats" }
}
override_resource {
  target = aws_iam_role.efs_target["cms"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/dst-cms" }
}
override_resource {
  target = aws_iam_role.efs_target["stats"]
  values = { arn = "arn:aws:iam::127214190346:role/gkoi/dst-stats" }
}
override_resource {
  target = aws_datasync_location_efs.source["cms"]
  values = { arn = "arn:aws:datasync:us-west-2:127214190346:location/loc-src-cms" }
}
override_resource {
  target = aws_datasync_location_efs.source["stats"]
  values = { arn = "arn:aws:datasync:us-west-2:127214190346:location/loc-src-stats" }
}
override_resource {
  target = aws_datasync_location_efs.target["cms"]
  values = { arn = "arn:aws:datasync:us-east-1:127214190346:location/loc-dst-cms" }
}
override_resource {
  target = aws_datasync_location_efs.target["stats"]
  values = { arn = "arn:aws:datasync:us-east-1:127214190346:location/loc-dst-stats" }
}
override_resource {
  target = aws_datasync_task.efs["cms"]
  values = { arn = "arn:aws:datasync:us-east-1:127214190346:task/task-cms" }
}
override_resource {
  target = aws_datasync_task.efs["stats"]
  values = { arn = "arn:aws:datasync:us-east-1:127214190346:task/task-stats" }
}
override_resource {
  target = aws_cloudwatch_log_group.efs
  values = { arn = "arn:aws:logs:us-east-1:127214190346:log-group:/gkoi/prod2/ecs/move-efs" }
}

run "two_tasks_from_the_old_disks_to_the_new_ones" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode({ for d, t in aws_datasync_task.efs : d => "${t.source_location_arn} ${t.destination_location_arn}" }) == jsonencode({
      for d in ["cms", "stats"] : d => "arn:aws:datasync:us-west-2:127214190346:location/loc-src-${d} arn:aws:datasync:us-east-1:127214190346:location/loc-dst-${d}"
    })
    error_message = "Two tasks, each from its own us-west-2 location to its own us-east-1 location."
  }
  assert {
    condition = alltrue([for t in aws_datasync_task.efs :
      t.options[0].preserve_deleted_files == "REMOVE" && t.options[0].transfer_mode == "CHANGED" && t.options[0].overwrite_mode == "ALWAYS"
      && t.options[0].verify_mode == "ONLY_FILES_TRANSFERRED" && t.options[0].uid == "INT_VALUE" && t.options[0].gid == "INT_VALUE"
      && t.options[0].posix_permissions == "PRESERVE" && t.options[0].mtime == "PRESERVE" && t.options[0].log_level == "BASIC"
    ])
    error_message = "Changed files only, delete what is gone, overwrite, verify what was sent, keep owner / rights / times."
  }
  assert {
    condition     = alltrue([for t in aws_datasync_task.efs : t.task_mode == "BASIC" && t.cloudwatch_log_group_arn == "arn:aws:logs:us-east-1:127214190346:log-group:/gkoi/prod2/ecs/move-efs"])
    error_message = "Basic mode, logging to the move's own group."
  }
  # Both tags the operators' rights look at.
  assert {
    condition     = local.tags.stack == "va-move" && aws_cloudwatch_log_group.efs.name == "/gkoi/prod2/ecs/move-efs"
    error_message = "The tasks carry stack = va-move; the log group is /gkoi/prod2/ecs/move-efs."
  }
  assert {
    condition = alltrue([for d in ["cms", "stats"] :
      aws_datasync_location_efs.source[d].efs_file_system_arn == "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old-${d}"
      && aws_datasync_location_efs.source[d].access_point_arn == "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-old-${d}"
      && aws_datasync_location_efs.source[d].file_system_access_role_arn == "arn:aws:iam::127214190346:role/gkoi/src-${d}"
      && one(aws_datasync_location_efs.source[d].ec2_config[0].security_group_arns) == "arn:aws:ec2:us-west-2:127214190346:security-group/sg-src-${d}"
      && aws_datasync_location_efs.source[d].ec2_config[0].subnet_arn == "arn:aws:ec2:us-west-2:127214190346:subnet/subnet-old1"
      && aws_datasync_location_efs.target[d].efs_file_system_arn == "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-${d}"
      && aws_datasync_location_efs.target[d].access_point_arn == "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-new-${d}"
      && aws_datasync_location_efs.target[d].file_system_access_role_arn == "arn:aws:iam::127214190346:role/gkoi/dst-${d}"
      && one(aws_datasync_location_efs.target[d].ec2_config[0].security_group_arns) == "arn:aws:ec2:us-east-1:127214190346:security-group/sg-dst-${d}"
      && aws_datasync_location_efs.target[d].ec2_config[0].subnet_arn == "arn:aws:ec2:us-east-1:127214190346:subnet/subnet-new1"
    ])
    error_message = "Each location: its own disk through its access point, its own role and group, a subnet of that side."
  }
  assert {
    condition     = alltrue([for l in concat(values(aws_datasync_location_efs.source), values(aws_datasync_location_efs.target)) : l.in_transit_encryption == "TLS1_2"])
    error_message = "TLS on all four mounts."
  }
  assert {
    condition = jsonencode(jsondecode(aws_ssm_parameter.efs_run_config.value)) == jsonencode({
      home      = "usw2"
      log_group = "/gkoi/prod2/ecs/move-efs"
      disks = { for d in ["cms", "stats"] : d => {
        task_arn             = "arn:aws:datasync:us-east-1:127214190346:task/task-${d}"
        source_location      = "arn:aws:datasync:us-west-2:127214190346:location/loc-src-${d}"
        source_disk          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old-${d}"
        destination_location = "arn:aws:datasync:us-east-1:127214190346:location/loc-dst-${d}"
        destination_disk     = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-${d}"
      } }
    })
    error_message = "The run config is what tools/gkoi-move-efs reads."
  }
}

run "the_source_is_never_written" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = alltrue([for d, p in aws_iam_role_policy.efs_source : jsonencode([for s in jsondecode(p.policy).Statement : [s.Effect, s.Action, s.Resource]]) == jsonencode([
      ["Allow", "elasticfilesystem:ClientMount", "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old-${d}"],
      ["Deny", ["elasticfilesystem:ClientWrite", "elasticfilesystem:ClientRootAccess"], "*"],
    ])])
    error_message = "A source role mounts its one disk and is DENIED every write (the disk's own policy would allow it)."
  }
  assert {
    condition = alltrue([for d, p in aws_iam_role_policy.efs_target :
      jsondecode(p.policy).Statement[0].Resource == "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-${d}"
      && jsonencode(jsondecode(p.policy).Statement[0].Action) == jsonencode(["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite"])
      && jsondecode(p.policy).Statement[1].Effect == "Deny" && jsondecode(p.policy).Statement[1].NotResource == "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new-${d}"
      && !strcontains(p.policy, "us-west-2")
    ])
    error_message = "A target role writes its one new disk and is denied every other."
  }
  assert {
    condition     = alltrue([for r in concat(values(aws_iam_role.efs_source), values(aws_iam_role.efs_target)) : jsondecode(r.assume_role_policy).Statement[0].Principal.Service == "datasync.amazonaws.com" && startswith(r.name, "gkoi-prod2-task-move-efs-") && endswith(r.name, "-use1")])
    error_message = "Four DataSync roles, gkoi-prod2-task-move-efs-*-use1."
  }
}

run "nfs_only_from_the_datasync_groups" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode({ for d, r in aws_vpc_security_group_ingress_rule.efs_source : d => "${r.security_group_id} ${r.from_port}-${r.to_port} ${r.referenced_security_group_id}" }) == jsonencode({
      cms = "sg-old-efs 2049-2049 sg-src-cms", stats = "sg-old-stats-efs 2049-2049 sg-src-stats"
    })
    error_message = "Each OLD disk admits its own DataSync group on 2049."
  }
  assert {
    condition = jsonencode({ for d, r in aws_vpc_security_group_ingress_rule.efs_target : d => "${r.security_group_id} ${r.from_port}-${r.to_port} ${r.referenced_security_group_id}" }) == jsonencode({
      cms = "sg-new-efs 2049-2049 sg-dst-cms", stats = "sg-new-stats-efs 2049-2049 sg-dst-stats"
    })
    error_message = "Each NEW disk admits its own DataSync group on 2049."
  }
  assert {
    condition = jsonencode([for r in concat(values(aws_vpc_security_group_egress_rule.efs_source), values(aws_vpc_security_group_egress_rule.efs_target)) : "${r.security_group_id} ${r.from_port}-${r.to_port} ${r.referenced_security_group_id}"]) == jsonencode([
      "sg-src-cms 2049-2049 sg-old-efs", "sg-src-stats 2049-2049 sg-old-stats-efs", "sg-dst-cms 2049-2049 sg-new-efs", "sg-dst-stats 2049-2049 sg-new-stats-efs",
    ])
    error_message = "A DataSync group reaches its own disk on 2049 and nothing else."
  }
  assert {
    condition     = alltrue([for g in aws_security_group.efs_source : g.vpc_id == "vpc-old"]) && alltrue([for g in aws_security_group.efs_target : g.vpc_id == "vpc-new"])
    error_message = "One pair of groups in each VPC."
  }
  # Every resource of efs.tf and probes.tf that goes through the us-west-2 provider, by its type and name.
  assert {
    condition = jsonencode(sort(flatten([for f in ["efs.tf", "probes.tf"] : regexall("\nresource \"([a-z0-9_]+)\" \"[a-z0-9_]+\" {\n  provider\\s+= aws\\.usw2", file("${path.module}/${f}"))]))) == jsonencode([
      "aws_datasync_location_efs", "aws_security_group", "aws_vpc_security_group_egress_rule", "aws_vpc_security_group_ingress_rule",
    ]) && length(regexall("aws\\.usw2", file("${path.module}/probes.tf"))) == 0 && length(regexall("aws\\.usw2", file("${path.module}/efs.tf"))) == 8
    error_message = "In us-west-2: a group, its rule out, the disk's rule in, the source location (and four lookups). Nothing else."
  }
}

run "after_the_switch_there_is_no_copy_task" {
  command = apply
  variables { control_home = "use1" }

  assert {
    condition     = length(aws_datasync_task.efs) == 0 && jsondecode(aws_ssm_parameter.efs_run_config.value).home == "use1" && length(jsondecode(aws_ssm_parameter.efs_run_config.value).disks) == 0
    error_message = "The apply at S15 removes the tasks: a run would delete new uploads."
  }
}

run "the_probes_only_read" {
  command = apply
  variables { control_home = "usw2" }

  assert {
    condition = jsonencode({ for k, p in aws_iam_role_policy.probe_task : k => { for s in jsondecode(p.policy).Statement : s.Action => s.Resource } }) == jsonencode({
      fm-orphans = { "s3:ListBucket" = ["arn:aws:s3:::gkoi-beta-files"], "s3:ListMultipartUploadParts" = ["arn:aws:s3:::gkoi-beta-files/*"] }
      s3-probe   = { "s3:GetObject" = ["arn:aws:s3:::gkoi-beta-files/*", "arn:aws:s3:::gkoi-beta-vods/*"], "s3:ListBucket" = ["arn:aws:s3:::gkoi-beta-files", "arn:aws:s3:::gkoi-beta-vods"] }
    })
    error_message = "The task roles list and read, nothing else."
  }
  assert {
    condition     = jsonencode({ for k, p in aws_iam_role_policy.probe_exec : k => flatten([for s in jsondecode(p.policy).Statement : s.Resource if s.Sid == "OwnSecret"]) }) == jsonencode({ fm-orphans = ["arn:aws:secretsmanager:us-east-1:127214190346:secret:app-pw-fm"], s3-probe = [] })
    error_message = "Only the orphan count reads a secret: the file server's app password."
  }
  assert {
    condition = alltrue([for k, t in aws_ecs_task_definition.probe :
      t.family == "gkoi-prod2-move-${k}" && startswith(jsondecode(t.container_definitions)[0].image, "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/fm-worker@sha256:")
      && jsondecode(t.container_definitions)[0].command[0] == file("${path.module}/scripts/${k}.mjs") && length(t.container_definitions) < 56000
      && t.execution_role_arn == "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-exec-move-${k}-use1" && t.task_role_arn == "arn:aws:iam::127214190346:role/gkoi/gkoi-prod2-task-move-${k}-use1"
    ]) && length(aws_ecs_task_definition.probe) == 2
    error_message = "Two tasks, each the whole of its script in the pinned file server image."
  }
  assert {
    condition     = data.aws_ecr_image.fm_worker.repository_name == "gkoi/fm-worker" && strcontains(file("${path.module}/probes.tf"), "../releases/filemanager.json\")).images[\"fm-worker\"].digest")
    error_message = "The image is the PROD pin of releases/filemanager.json."
  }
  assert {
    condition = jsonencode({ for e in jsondecode(aws_ecs_task_definition.probe["fm-orphans"].container_definitions)[0].environment : e.name => e.value }) == jsonencode({
      DB_NAME   = "filemanager"
      DB_ROLE   = "filemanager_app"
      HOST_NEW  = "gkoi-prod2-pg-fm.n.us-east-1.rds.amazonaws.com:5432"
      HOST_OLD  = "gkoi-prod2-pg-fm.o.us-west-2.rds.amazonaws.com:5432"
      PGSSLMODE = "require"
      S3_BUCKET = "gkoi-beta-files"
      S3_REGION = "us-west-2"
    })
    error_message = "The orphan count knows both databases and has no DB_SIDE of its own: a bare run stops."
  }
  assert {
    condition     = jsonencode({ for k, r in aws_vpc_security_group_egress_rule.probes : k => "${r.from_port} ${r.cidr_ipv4}" }) == jsonencode({ https = "443 0.0.0.0/0", new-postgres = "5432 10.60.0.0/16", old-postgres = "5432 10.10.0.0/16" })
    error_message = "The probes' way out: HTTPS and Postgres."
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.probes_new_fm_pg.security_group_id == "sg-new-pg-fm" && aws_vpc_security_group_ingress_rule.probes_new_fm_pg.referenced_security_group_id == "sg-probes" && aws_vpc_security_group_ingress_rule.probes_new_fm_pg.from_port == 5432
    error_message = "Only the file server's NEW database admits the probes."
  }
  assert {
    condition = (
      jsondecode(output.probe_run_task["fm-orphans-new"]).overrides.containerOverrides[0].environment[0].value == "new"
      && jsondecode(output.probe_run_task["fm-orphans-old"]).overrides.containerOverrides[0].environment[0].value == "old"
      && !can(jsondecode(output.probe_run_task["s3-probe"]).overrides)
      && jsondecode(output.probe_run_task["s3-probe"]).taskDefinition == "gkoi-prod2-move-s3-probe"
    )
    error_message = "The three ready requests: s3-probe, fm-orphans on old, fm-orphans on new."
  }
}

run "a_destination_outside_us_east_1_is_refused" {
  command = plan
  variables { control_home = "usw2" }
  override_data {
    target = data.terraform_remote_state.va_data
    values = {
      outputs = {
        efs_id                           = "fs-x"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-x"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-x"
        efs_security_group_id            = "sg-x"
        product_db = { for p in ["cms", "engine", "fm", "stats"] : p => {
          endpoint = "gkoi-prod2-pg-${p}.n.us-east-1.rds.amazonaws.com", port = 5432, security_group_id = "sg-x", master_secret_arn = "arn:x"
        } }
        product_valkey = { for p in ["cms", "engine", "fm"] : p => { secret_arn = "arn:y", security_group_id = "sg-y" } }
      }
    }
  }
  expect_failures = [aws_datasync_location_efs.target]
}

run "another_access_point_is_refused" {
  command = plan
  variables { control_home = "usw2" }
  override_data {
    target = data.aws_efs_access_point.old["cms"]
    values = {
      arn            = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-other"
      root_directory = [{ path = "/", creation_info = [] }]
      posix_user     = [{ uid = 0, gid = 0, secondary_gids = [] }]
    }
  }
  expect_failures = [aws_datasync_location_efs.source]
}
