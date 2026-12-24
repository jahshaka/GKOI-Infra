# Offline checks of SPEC-PROD-MOVE-TO-VIRGINIA-V3 B4: the us-east-1 stores and both disks (mock provider: no AWS call, no
# state). The stack holds no prevent_destroy, so the wiring runs are APPLIED with the mock (its ids exist only then).
# By hand, from the repo root:
#   docker run --rm --entrypoint sh -v "$PWD":/w -w /w/envs/prod2/va-data hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  # snapshot_identifier is Optional+Computed: the mock fills it only when the config leaves it unset (an empty create).
  mock_resource "aws_db_instance" {
    defaults = {
      snapshot_identifier = "MOCK-NOT-SET-BY-CONFIG"
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:us-east-1:127214190346:secret:rds!db-mock-AbCdEf"
        kms_key_id    = "arn:aws:kms:us-east-1:127214190346:key/mock"
        secret_status = "active"
      }]
    }
  }
  mock_resource "aws_elasticache_replication_group" {
    defaults = {
      member_clusters          = ["gkoi-prod2-valkey-mock-001", "gkoi-prod2-valkey-mock-002"]
      primary_endpoint_address = "master.gkoi-prod2-valkey-mock.cache.amazonaws.com"
    }
  }
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts" }
  }
}

override_resource {
  target = aws_efs_file_system.cms
  values = { id = "fs-0cms", arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-0cms" }
}
override_resource {
  target = aws_efs_file_system.stats
  values = { id = "fs-0stats", arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-0stats" }
}
override_resource {
  target = aws_efs_access_point.cms_content
  values = { id = "fsap-0cms", arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-0cms" }
}
override_resource {
  target = aws_efs_access_point.statd
  values = { id = "fsap-0statd", arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-0statd" }
}
override_resource {
  target = aws_security_group.efs
  values = { id = "sg-0efs" }
}
override_resource {
  target = aws_security_group.stats_efs
  values = { id = "sg-0statsefs" }
}

# va-network's outputs: the home_* names of envs/prod2/network, and edge_cidrs with all five media VPCs.
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                     = "vpc-0va"
      home_private_subnet_ids         = ["subnet-0a", "subnet-0b"]
      ecs_tasks_security_group_id     = "sg-0shared"
      edge_cidrs                      = { usw2 = "10.10.0.0/16", euc1 = "10.20.0.0/16", use1 = "10.30.0.0/16", apne1 = "10.40.0.0/16", apse1 = "10.50.0.0/16" }
      product_task_security_group_ids = { cms = "sg-0cms", engine = "sg-0engine", fm = "sg-0fm" }
    }
  }
}

# The runs never depend on the committed control-home.json (one run below reads the file itself).
variables {
  control_home = "usw2"
}

run "four_postgres_three_valkey" {
  command = apply

  assert {
    condition = { for k, d in output.product_db : k => d.instance_id } == {
      cms = "gkoi-prod2-pg-cms", engine = "gkoi-prod2-pg-engine", fm = "gkoi-prod2-pg-fm", stats = "gkoi-prod2-pg-stats"
    }
    error_message = "four Postgres with the us-west-2 names"
  }
  assert {
    condition     = sort(keys(output.product_valkey)) == tolist(["cms", "engine", "fm"]) && module.store["stats"].shape.valkey == null
    error_message = "three Valkey; stats has none"
  }
  assert {
    condition = alltrue([for k, m in module.store : (
      m.shape.db_instance_class == "db.t4g.small" && m.shape.db_multi_az && m.shape.db_username == "gkoi_admin" && m.shape.db_managed_master &&
      !m.shape.db_skip_final_snapshot && m.shape.db_final_snapshot_id == "gkoi-prod2-pg-${k}-final"
    )])
    error_message = "each Postgres has the us-west-2 shape: db.t4g.small Multi-AZ, gkoi_admin with an RDS-managed password, a final snapshot"
  }
  assert {
    condition     = var.db_engine_version == "16.13" && alltrue([for p in values(var.products) : p.allocated_storage == 20]) && var.db_max_allocated_storage == 100 && var.db_backup_retention_days == 7
    error_message = "PROD's minor (16.13), 20 -> 100 GiB, 7-day backups"
  }
  assert {
    condition = alltrue([for k in ["cms", "engine", "fm"] : (
      module.store[k].shape.valkey.num_cache_clusters == 2 && module.store[k].shape.valkey.automatic_failover_enabled && module.store[k].shape.valkey.multi_az_enabled &&
      module.store[k].shape.valkey.notification_topic_arn == "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts"
    )])
    error_message = "each Valkey has one replica, failover, Multi-AZ, and sends its events to the us-east-1 alerts topic"
  }
  # Each store in its own group, admitting only its own product.
  assert {
    condition     = length(distinct(concat([for d in values(output.product_db) : d.security_group_id], [for v in values(output.product_valkey) : v.security_group_id]))) == 7
    error_message = "seven stores, seven security groups"
  }
  assert {
    condition = alltrue([for k in ["cms", "engine", "fm"] : (
      module.store[k].shape.pg_ingress_sg_ids == tolist(["sg-0${k}"]) && module.store[k].shape.valkey.ingress_sg_ids == tolist(["sg-0${k}"])
    )])
    error_message = "each product's stores admit that product's task SG and no other group (no media box SG on the engine's)"
  }
  assert {
    condition     = length(module.store["stats"].shape.pg_ingress_sg_ids) == 0
    error_message = "the stats Postgres is created with no rule (va-stats adds its own)"
  }
}

run "five_media_cidrs_on_the_engine_valkey_only" {
  command = plan

  assert {
    condition     = module.store["engine"].shape.valkey.ingress_cidrs == tolist(["10.10.0.0/16", "10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16", "10.50.0.0/16"])
    error_message = "the engine Valkey admits the five media VPCs, us-west-2's included"
  }
  assert {
    condition     = length(module.store["cms"].shape.valkey.ingress_cidrs) == 0 && length(module.store["fm"].shape.valkey.ingress_cidrs) == 0
    error_message = "no other Valkey admits a CIDR"
  }
}

run "site_disk_admits_only_the_site" {
  command = apply

  assert {
    condition = length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 1 && (
      aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].security_group_id == "sg-0efs" &&
      aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].referenced_security_group_id == "sg-0cms" &&
      aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].from_port == 2049 && aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].to_port == 2049
    )
    error_message = "the site disk's rule is NFS from the cms product SG (not the shared task SG)"
  }
  assert {
    condition     = length(aws_efs_mount_target.cms) == 2 && alltrue([for t in aws_efs_mount_target.cms : t.file_system_id == "fs-0cms" && t.security_groups == toset(["sg-0efs"])])
    error_message = "the site disk is mounted in both private subnets, behind its own group"
  }
  assert {
    condition     = aws_efs_access_point.cms_content.file_system_id == "fs-0cms" && aws_efs_access_point.cms_content.root_directory[0].path == "/cms-content" && aws_efs_access_point.cms_content.posix_user[0].uid == 33 && aws_efs_access_point.cms_content.posix_user[0].gid == 33
    error_message = "the access point is /cms-content as uid 33"
  }
  assert {
    condition     = aws_efs_file_system.cms.encrypted && aws_efs_backup_policy.cms.backup_policy[0].status == "ENABLED"
    error_message = "the site disk is encrypted and backed up"
  }
  assert {
    condition     = output.efs_id == "fs-0cms" && output.efs_cms_content_access_point_id == "fsap-0cms" && output.efs_security_group_id == "sg-0efs"
    error_message = "the site disk's outputs name the site disk"
  }
}

run "stats_disk_with_its_access_point" {
  command = apply

  assert {
    condition     = aws_efs_access_point.statd.file_system_id == "fs-0stats" && aws_efs_access_point.statd.root_directory[0].path == "/statd" && aws_efs_access_point.statd.root_directory[0].creation_info[0].permissions == "0700" && aws_efs_access_point.statd.posix_user[0].uid == 1000 && aws_efs_access_point.statd.posix_user[0].gid == 1000
    error_message = "the access point is /statd as uid 1000, mode 0700"
  }
  assert {
    condition     = length(aws_efs_mount_target.stats) == 2 && alltrue([for t in aws_efs_mount_target.stats : t.file_system_id == "fs-0stats" && t.security_groups == toset(["sg-0statsefs"])])
    error_message = "the stats disk is mounted in both private subnets, behind its own group"
  }
  assert {
    condition     = aws_efs_file_system.stats.encrypted && aws_efs_backup_policy.stats.backup_policy[0].status == "DISABLED"
    error_message = "the stats buffer is encrypted and not backed up"
  }
  assert {
    condition = jsonencode(output.efs_allow_conditions) == jsonencode([
      { test = "Bool", values = ["true"], variable = "elasticfilesystem:AccessedViaMountTarget" },
      { test = "StringEquals", values = ["arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-0statd"], variable = "elasticfilesystem:AccessPointArn" },
    ])
    error_message = "the stats disk's policy allows a mount only through a mount target and only through statd's access point"
  }
  # The policy document itself (its JSON is mocked): the Allow carries both conditions, on the stats disk only.
  assert {
    condition = (
      sort([for c in data.aws_iam_policy_document.stats_efs.statement[0].condition : c.variable]) == tolist(["elasticfilesystem:AccessPointArn", "elasticfilesystem:AccessedViaMountTarget"]) &&
      alltrue([for s in data.aws_iam_policy_document.stats_efs.statement : s.resources == toset([aws_efs_file_system.stats.arn])]) &&
      aws_efs_file_system_policy.stats.file_system_id == "fs-0stats"
    )
    error_message = "the stats policy document binds the Allow to the access point, on the stats disk"
  }
  assert {
    condition     = output.stats_efs_id == "fs-0stats" && output.stats_efs_access_point_id == "fsap-0statd" && output.stats_efs_access_point_arn == aws_efs_access_point.statd.arn && output.stats_efs_security_group_id == "sg-0statsefs"
    error_message = "the stats disk's outputs name the stats disk"
  }
}

# Before the switch the stack can be rolled back by destroy; after it the stores are the live ones.
run "unprotected_at_usw2" {
  command = plan

  assert {
    condition     = alltrue([for m in module.store : m.shape.db_deletion_protection == false]) && alltrue([for k in ["cms", "engine", "fm"] : module.store[k].shape.valkey.secret_recovery_days == 0])
    error_message = "home = usw2: no deletion protection, the Valkey secrets' names are free at once after a destroy"
  }
}

run "protected_at_use1" {
  command = plan

  variables {
    control_home = "use1"
  }

  assert {
    condition     = length(module.store) == 4 && alltrue([for m in module.store : m.shape.db_deletion_protection]) && alltrue([for k in ["cms", "engine", "fm"] : module.store[k].shape.valkey.secret_recovery_days == 7])
    error_message = "home = use1: all four Postgres are deletion-protected, the Valkey secrets keep 7 days"
  }
}

run "control_home_from_the_file" {
  command = plan

  variables {
    control_home = null
  }

  assert {
    condition     = alltrue([for m in module.store : m.shape.db_deletion_protection == (jsondecode(file("../control-home.json")).home == "use1")])
    error_message = "without the variable the stack follows envs/prod2/control-home.json"
  }
}

run "unknown_control_home_refused" {
  command = plan

  variables {
    control_home = "us-east-1"
  }

  expect_failures = [aws_security_group.efs]
}

run "admit_another_product_refused" {
  command = plan

  variables {
    products = { fm = { create = true, admit = "cms" } }
  }

  expect_failures = [var.products]
}
