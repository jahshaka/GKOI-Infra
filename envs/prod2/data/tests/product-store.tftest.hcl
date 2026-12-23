# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B2 as revised by revision 5 (R5.3): per-product stores created EMPTY
# (mock provider: no AWS call, no state).
# From envs/prod2/data:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/data hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
#
# The stack runs are PLANS: the stack holds prevent_destroy buckets, so an applied run could never be torn down.
# The module's own resources are checked through its `shape` output; the last runs apply the module alone.

# Fixed mock values: the stack's policy documents must be JSON, the existing db_master_secret_arn output indexes
# master_user_secret[0], and the alerts topic ARN is compared by the tests. snapshot_identifier is Optional+Computed in
# the provider: the mock fills it ONLY when the config leaves it unset, so "MOCK-NOT-SET-BY-CONFIG" proves an empty
# create.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
      snapshot_identifier = "MOCK-NOT-SET-BY-CONFIG"
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-mock-AbCdEf"
        kms_key_id    = "arn:aws:kms:us-west-2:127214190346:key/mock"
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
    defaults = { arn = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts" }
  }
}

# The network stack's outputs as B1 left them (product SGs for cms / engine / fm only; no stats key).
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_vpc_id                     = "vpc-0home"
      home_private_subnet_ids         = ["subnet-0a", "subnet-0b"]
      ecs_tasks_security_group_id     = "sg-0shared"
      edge_cidrs                      = { euc1 = "10.20.0.0/16", use1 = "10.30.0.0/16", apne1 = "10.40.0.0/16" }
      product_task_security_group_ids = { cms = "sg-0cms", engine = "sg-0engine", fm = "sg-0fm" }
    }
  }
}

# The media stack's state: the usw2 home box's SG (audit M1: the engine store admits it from THIS stack).
override_data {
  target = data.terraform_remote_state.media
  values = {
    outputs = {
      boxes = { usw2 = { security_group_id = "sg-0mediausw2" }, euc1 = { security_group_id = "sg-0mediaeuc1" } }
    }
  }
}

# The runs never depend on the committed control-home.json (one run below reads the file itself).
variables {
  control_home = "usw2"
}

# 1. The committed defaults (audit N2: the audited tree is the applied tree): ALL FOUR stores are created, empty, with
# D1's sizes; no other new rule. CHANGED 2026-12-18 (RETIRE-OLD-SHARED-STORES): the old shared RDS / Valkey, their
# peer rules and var.valkey_peer_cidrs are gone — only their three log groups stay, until their retention runs out.
run "defaults_create_the_four_stores" {
  command = plan

  assert {
    condition     = sort(keys(module.store)) == tolist(["cms", "engine", "fm", "stats"])
    error_message = "the committed defaults plan the four product stores"
  }
  assert {
    condition     = sort(keys(output.product_db)) == tolist(["cms", "engine", "fm", "stats"]) && sort(keys(output.product_valkey)) == tolist(["cms", "engine", "fm"])
    error_message = "four instances, three Valkey groups (stats has none)"
  }
  assert {
    condition = alltrue([for k, m in module.store : (
      m.shape.db_instance_class == "db.t4g.small" && m.shape.db_multi_az && m.shape.db_username == "gkoi_admin" && m.shape.db_managed_master &&
      m.shape.db_deletion_protection && m.shape.db_final_snapshot_id == "gkoi-prod2-pg-${k}-final"
    )])
    error_message = "D1: db.t4g.small Multi-AZ, the shared master's user name with an RDS-managed password, protected, a final snapshot each"
  }
  assert {
    condition     = alltrue([for k in ["cms", "engine", "fm"] : module.store[k].shape.valkey.num_cache_clusters == 2 && module.store[k].shape.valkey.automatic_failover_enabled && module.store[k].shape.valkey.multi_az_enabled])
    error_message = "D1: each Valkey is cache.t4g.small with one replica, failover and Multi-AZ"
  }
  assert {
    condition     = alltrue([for p in values(var.products) : p.create && p.allocated_storage == 20]) && var.db_max_allocated_storage == 100 && var.db_backup_retention_days == 7
    error_message = "D1: gp3 20 -> 100 GiB, 7-day backups"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 0
    error_message = "with defaults no EFS rule from the cms product SG"
  }
  assert {
    condition     = sort(keys(var.products)) == tolist(["cms", "engine", "fm", "stats"])
    error_message = "the default products map has the four keys"
  }
  assert {
    condition = (
      jsonencode(sort([for k, g in aws_cloudwatch_log_group.pg : g.name])) == jsonencode(["/aws/rds/instance/gkoi-prod2-pg/postgresql", "/aws/rds/instance/gkoi-prod2-pg/upgrade"]) &&
      aws_cloudwatch_log_group.valkey_slow.name == "/gkoi/prod2/valkey/slow-log" &&
      alltrue([for g in concat(values(aws_cloudwatch_log_group.pg), [aws_cloudwatch_log_group.valkey_slow]) : g.retention_in_days == 30])
    )
    error_message = "the retired shared stores keep exactly their three log groups (30-day retention) until 2027-01-17"
  }
  # The product stores' two pending-reboot parameters are named as RDS records them, so a data plan shows no change on
  # their parameter groups (2026-12-18).
  assert {
    condition = alltrue([for k, m in module.store : alltrue([
      for p in m.shape.db_parameters : p.apply_method == "pending-reboot" if contains(["rds.force_ssl", "log_autovacuum_min_duration"], p.name)
    ])])
    error_message = "rds.force_ssl and log_autovacuum_min_duration are pending-reboot on every product parameter group"
  }
  # Audit M1: the engine's own Valkey admits the usw2 home media box from THIS stack (with the store), nothing else does.
  assert {
    condition     = module.store["engine"].shape.valkey.ingress_sg_ids == tolist(["sg-0engine", "sg-0mediausw2"])
    error_message = "the engine Valkey admits the engine product SG and the usw2 media box SG (and no other region's box: spokes come by CIDR)"
  }
  assert {
    condition     = module.store["cms"].shape.valkey.ingress_sg_ids == tolist(["sg-0cms"]) && module.store["fm"].shape.valkey.ingress_sg_ids == tolist(["sg-0fm"])
    error_message = "no other product store admits the media box"
  }
}

# M1: a media state with no usw2 box (or no boxes output at all: the defaults) adds no box rule, and fails nothing.
run "engine_without_media_box" {
  command = plan

  variables {
    products = { engine = { create = true } }
  }
  override_data {
    target = data.terraform_remote_state.media
    values = { outputs = { boxes = {} } }
  }

  assert {
    condition     = module.store["engine"].shape.valkey.ingress_sg_ids == tolist(["sg-0engine"])
    error_message = "no usw2 box: only the engine product SG"
  }
}

# The data stack with no store at all (create = false everywhere): nothing new is planned or read.
run "no_store_creates_nothing" {
  command = plan

  variables {
    products = { cms = { create = false }, engine = { create = false }, fm = { create = false }, stats = { create = false } }
  }

  assert {
    condition     = length(module.store) == 0 && length(output.product_db) == 0 && length(output.product_valkey) == 0
    error_message = "create = false everywhere: no product store"
  }
  assert {
    condition     = length(data.aws_sns_topic.alerts) == 0
    error_message = "with no Valkey store the alerts topic is not read"
  }
}

# 2 + 3c. fm: an EMPTY Multi-AZ instance (the shared master name, an RDS-managed password) admitting only the fm SG;
# an EMPTY 2-node Valkey with failover, Multi-AZ, one SG rule, no CIDR, and the alerts topic for its events.
run "fm_on_empty" {
  command = plan

  variables {
    products = { fm = { create = true } }
  }

  assert {
    condition     = keys(module.store) == ["fm"]
    error_message = "exactly the fm store is planned"
  }
  assert {
    condition     = module.store["fm"].shape.db_username == "gkoi_admin" && module.store["fm"].shape.db_managed_master == true
    error_message = "the fm instance is created with the shared master's user name (db_master_username) and an RDS-managed password"
  }
  assert {
    condition     = module.store["fm"].shape.db_multi_az == true && module.store["fm"].shape.db_instance_class == "db.t4g.small"
    error_message = "the fm instance is db.t4g.small Multi-AZ (D1 = A2)"
  }
  assert {
    condition     = module.store["fm"].shape.pg_ingress_sg_ids == tolist(["sg-0fm"])
    error_message = "the fm Postgres SG has exactly one rule, from the fm product SG"
  }
  assert {
    condition     = module.store["fm"].shape.valkey.num_cache_clusters == 2
    error_message = "the fm Valkey has a primary and one replica"
  }
  assert {
    condition     = module.store["fm"].shape.valkey.automatic_failover_enabled && module.store["fm"].shape.valkey.multi_az_enabled
    error_message = "the fm Valkey has automatic failover and Multi-AZ on"
  }
  assert {
    condition     = module.store["fm"].shape.valkey.ingress_sg_ids == tolist(["sg-0fm"]) && length(module.store["fm"].shape.valkey.ingress_cidrs) == 0
    error_message = "the fm Valkey SG has exactly one rule (the fm product SG) and no CIDR"
  }
  assert {
    condition     = module.store["fm"].shape.valkey.notification_topic_arn == "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"
    error_message = "the fm replication group sends its events to the alerts topic (3c)"
  }
  assert {
    condition     = keys(output.product_db) == ["fm"] && keys(output.product_valkey) == ["fm"]
    error_message = "the outputs hold fm in both maps"
  }
  assert {
    condition     = module.store["fm"].shape.db_deletion_protection == true && module.store["fm"].shape.db_skip_final_snapshot == false && module.store["fm"].shape.db_final_snapshot_id == "gkoi-prod2-pg-fm-final"
    error_message = "a product store is deletion-protected by default and keeps its final snapshot gkoi-prod2-pg-fm-final (R1, SF7)"
  }
  assert {
    condition     = module.store["fm"].shape.valkey.secret_recovery_days == 7
    error_message = "a product's Valkey secret keeps the stack's 7-day recovery window (SF7)"
  }
}

# All four on at once (Stage A builds every store in one data apply).
run "all_four_on_empty" {
  command = plan

  variables {
    products = { cms = { create = true }, engine = { create = true }, fm = { create = true }, stats = { create = true } }
  }

  assert {
    condition     = sort(keys(output.product_db)) == tolist(["cms", "engine", "fm", "stats"]) && sort(keys(output.product_valkey)) == tolist(["cms", "engine", "fm"])
    error_message = "four instances, three Valkey groups (stats has none)"
  }
  assert {
    condition     = alltrue([for k, m in module.store : m.shape.db_username == "gkoi_admin" && m.shape.db_managed_master == true && m.shape.db_multi_az])
    error_message = "every store is an empty create with the shared master's name and an RDS-managed password, Multi-AZ"
  }
  assert {
    condition     = module.store["cms"].shape.pg_ingress_sg_ids == tolist(["sg-0cms"]) && module.store["cms"].shape.valkey.ingress_sg_ids == tolist(["sg-0cms"])
    error_message = "the cms stores admit only the cms product SG"
  }
}

# 3. engine: its Valkey takes the engine SG plus one CIDR rule per peered edge VPC; its Postgres admits no CIDR.
run "engine_on" {
  command = plan

  variables {
    products = { engine = { create = true } }
  }

  assert {
    condition     = module.store["engine"].shape.valkey.ingress_sg_ids == tolist(["sg-0engine", "sg-0mediausw2"])
    error_message = "the engine Valkey has two SG rules: the engine product SG and the usw2 media box (audit M1)"
  }
  assert {
    condition     = module.store["engine"].shape.valkey.ingress_cidrs == tolist(["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"])
    error_message = "the engine Valkey has one CIDR rule per edge CIDR"
  }
  assert {
    condition     = module.store["engine"].shape.pg_ingress_sg_ids == tolist(["sg-0engine"])
    error_message = "the engine Postgres admits only the engine product SG"
  }
}

# 3b. Singapore enabled in the network: the engine store follows edge_cidrs (4 CIDRs). CHANGED 2026-12-18: the OLD
# Valkey's peer rules (main a6a6d61's TEMPORARY Singapore exception) are gone with it, and no rule here names a peer CIDR.
run "singapore_reaches_the_engine_store" {
  command = plan

  variables {
    products = { engine = { create = true } }
  }

  override_data {
    target = data.terraform_remote_state.network
    values = {
      outputs = {
        home_vpc_id                     = "vpc-0home"
        home_private_subnet_ids         = ["subnet-0a", "subnet-0b"]
        ecs_tasks_security_group_id     = "sg-0shared"
        edge_cidrs                      = { euc1 = "10.20.0.0/16", use1 = "10.30.0.0/16", apne1 = "10.40.0.0/16", apse1 = "10.50.0.0/16" }
        product_task_security_group_ids = { cms = "sg-0cms", engine = "sg-0engine", fm = "sg-0fm" }
      }
    }
  }

  assert {
    condition     = length(module.store["engine"].shape.valkey.ingress_cidrs) == 4 && contains(module.store["engine"].shape.valkey.ingress_cidrs, "10.50.0.0/16")
    error_message = "the engine store admits 4 CIDRs, Singapore included"
  }
}

# 4. stats: an instance whose SG has 0 ingress rules (its rules live in the stats stack, B6), and no Valkey.
run "stats_on" {
  command = plan

  variables {
    products = { stats = { create = true } }
  }

  assert {
    condition     = keys(output.product_db) == ["stats"]
    error_message = "the stats instance is planned"
  }
  assert {
    condition     = length(module.store["stats"].shape.pg_ingress_sg_ids) == 0
    error_message = "the stats Postgres SG has 0 ingress rules"
  }
  assert {
    condition     = module.store["stats"].shape.valkey == null && length(output.product_valkey) == 0
    error_message = "stats gets no Valkey"
  }
  assert {
    condition     = length(data.aws_sns_topic.alerts) == 0
    error_message = "no Valkey store, so the alerts topic is not read"
  }
}

# R1: deletion_protection is per product.
run "deletion_protection_per_product" {
  command = plan

  variables {
    products = {
      fm  = { create = true }
      cms = { create = true, deletion_protection = false }
    }
  }

  assert {
    condition     = module.store["cms"].shape.db_deletion_protection == false
    error_message = "deletion_protection = false reaches the cms instance"
  }
  assert {
    condition     = module.store["fm"].shape.db_deletion_protection == true && module.store["fm"].shape.db_final_snapshot_id == "gkoi-prod2-pg-fm-final"
    error_message = "fm keeps deletion protection and its final snapshot"
  }
}

# SF4: admit may only narrow a store, never wire it to another product's tasks.
run "admit_none_is_allowed" {
  command = plan

  variables {
    products = { fm = { create = true, admit = "none" } }
  }

  assert {
    condition     = length(module.store["fm"].shape.pg_ingress_sg_ids) == 0 && length(module.store["fm"].shape.valkey.ingress_sg_ids) == 0
    error_message = "admit = none leaves both stores with no SG rule"
  }
}

run "admit_own_key_is_allowed" {
  command = plan

  variables {
    products = { engine = { create = true, admit = "engine" } }
  }

  assert {
    condition     = module.store["engine"].shape.pg_ingress_sg_ids == tolist(["sg-0engine"])
    error_message = "engine may name its own default"
  }
}

run "admit_another_product_refused" {
  command = plan

  variables {
    products = { fm = { create = true, admit = "cms" } }
  }

  expect_failures = [var.products]
}

run "admit_engine_to_fm_refused" {
  command = plan

  variables {
    products = { engine = { create = true, admit = "fm" } }
  }

  expect_failures = [var.products]
}

# stats has no product SG of its own: anything but none is refused, even with create = false.
run "admit_stats_to_cms_refused" {
  command = plan

  variables {
    products = { stats = { admit = "cms" } }
  }

  expect_failures = [var.products]
}

# The products map takes the four keys only: trial (the snapshot-era rehearsal store) is gone with revision 5.
run "trial_key_refused" {
  command = plan

  variables {
    products = { trial = { create = true } }
  }

  expect_failures = [var.products]
}

run "unknown_product_key_refused" {
  command = plan

  variables {
    products = { rehearsal = { create = true } }
  }

  expect_failures = [var.products]
}

# 6. EFS: the switch adds exactly one rule, from the cms product SG.
run "efs_admits_cms_sg" {
  command = plan

  variables {
    efs_admits_cms_sg = true
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 1
    error_message = "exactly one new EFS rule"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].referenced_security_group_id == "sg-0cms" && aws_vpc_security_group_ingress_rule.efs_from_cms_tasks[0].from_port == 2049
    error_message = "the EFS rule is NFS from the cms product SG"
  }
}

# 6b. The disk's lock (SPEC-PROD-MOVE-TO-VIRGINIA-V3 rule 5d): with the control plane in us-west-2 the disk has its one
# rule, from the shared task SG, as before the lock existed.
run "efs_at_usw2_admits_the_tasks_as_before" {
  command = plan

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.efs_from_tasks) == 1 && length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 0
    error_message = "home = usw2: exactly one EFS rule, the shared task SG's"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.efs_from_tasks[0].referenced_security_group_id == "sg-0shared" && aws_vpc_security_group_ingress_rule.efs_from_tasks[0].from_port == 2049 && aws_vpc_security_group_ingress_rule.efs_from_tasks[0].to_port == 2049
    error_message = "the rule is NFS from the shared ECS task SG"
  }
}

# With the control plane in us-east-1 no task reaches this (old) disk, whatever efs_admits_cms_sg says; the disk, its
# mount targets and the stores stay.
run "efs_at_use1_admits_no_task" {
  command = plan

  variables {
    control_home      = "use1"
    efs_admits_cms_sg = true
  }

  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.efs_from_tasks) == 0 && length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 0
    error_message = "home = use1: the old disk admits no task"
  }
  assert {
    condition     = length(aws_efs_mount_target.cms) == 2 && length(module.store) == 4 && alltrue([for m in module.store : m.shape.db_deletion_protection])
    error_message = "home = use1 removes nothing else: the disk's mount targets and the four protected stores stay"
  }
}

run "control_home_from_the_file" {
  command = plan

  variables {
    control_home = null
  }

  assert {
    condition     = local.control_home == jsondecode(file("../control-home.json")).home && length(aws_vpc_security_group_ingress_rule.efs_from_tasks) == (local.control_home == "usw2" ? 1 : 0)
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

# ---------------------------------------------------------------------------------------------------------------
# The module alone (applied with the mock, so it is torn down): the empty create, its outputs after apply.
# ---------------------------------------------------------------------------------------------------------------

run "module_applied_fm_empty" {
  command = apply
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "fm"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    admit_sg_ids            = ["sg-0fm"]
    master_username         = "gkoi_admin"
    instance_class          = "db.t4g.small"
    allocated_storage       = 20
    max_allocated_storage   = 100
    multi_az                = true
    engine_version          = "16"
    log_min_duration_ms     = 1000
    backup_retention_days   = 7
    backup_window           = "10:00-10:30"
    maintenance_window      = "tue:11:00-tue:12:00"
    valkey_engine_version   = "8.0"
    valkey_parameter_family = "valkey8"
    secret_recovery_days    = 7
    valkey                  = true
    valkey_replicas         = 1
    notification_topic_arn  = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"
  }

  assert {
    condition     = aws_db_instance.this.snapshot_identifier == "MOCK-NOT-SET-BY-CONFIG" && aws_elasticache_replication_group.this[0].snapshot_name == null
    error_message = "EMPTY create: no RDS snapshot, no Valkey snapshot"
  }
  assert {
    condition     = aws_db_instance.this.username == "gkoi_admin" && aws_db_instance.this.manage_master_user_password == true && output.db.master_secret_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-mock-AbCdEf"
    error_message = "the master: the given user name, an RDS-managed password, its secret ARN in the output"
  }
  assert {
    condition     = aws_db_instance.this.identifier == "gkoi-prod2-pg-fm" && aws_security_group.pg.name == "gkoi-prod2-pg-fm"
    error_message = "the instance and its SG are gkoi-prod2-pg-fm"
  }
  assert {
    condition     = aws_db_parameter_group.this.name == "gkoi-prod2-pg16-fm" && length(aws_db_parameter_group.this.parameter) == 7
    error_message = "the parameter group gkoi-prod2-pg16-fm copies the 7 shared parameters"
  }
  assert {
    condition = sort([for g in aws_cloudwatch_log_group.pg : g.name]) == tolist([
      "/aws/rds/instance/gkoi-prod2-pg-fm/postgresql", "/aws/rds/instance/gkoi-prod2-pg-fm/upgrade"
    ]) && alltrue([for g in aws_cloudwatch_log_group.pg : g.retention_in_days == 30])
    error_message = "the two RDS log groups exist with 30 days"
  }
  assert {
    condition     = aws_db_instance.this.deletion_protection && aws_db_instance.this.storage_encrypted && !aws_db_instance.this.publicly_accessible && aws_db_instance.this.final_snapshot_identifier == "gkoi-prod2-pg-fm-final" && !aws_db_instance.this.skip_final_snapshot
    error_message = "protected, encrypted, private, with its own final snapshot name"
  }
  assert {
    condition     = aws_elasticache_replication_group.this[0].replication_group_id == "gkoi-prod2-valkey-fm" && aws_elasticache_replication_group.this[0].transit_encryption_enabled && aws_elasticache_replication_group.this[0].at_rest_encryption_enabled
    error_message = "the group gkoi-prod2-valkey-fm is encrypted at rest and in transit"
  }
  assert {
    condition     = aws_elasticache_parameter_group.this[0].name == "gkoi-prod2-valkey-fm"
    error_message = "the Valkey parameter group is the product own"
  }
  assert {
    condition     = aws_secretsmanager_secret.valkey[0].name == "gkoi/prod2/fm/valkey"
    error_message = "the URL secret is gkoi/prod2/fm/valkey"
  }
  assert {
    condition     = sort(keys(jsondecode(aws_secretsmanager_secret_version.valkey[0].secret_string))) == tolist(["auth_token", "host", "port", "tls", "url"])
    error_message = "the secret holds auth_token, host, port, tls, url"
  }
  assert {
    condition     = endswith(jsondecode(aws_secretsmanager_secret_version.valkey[0].secret_string).url, ":6379")
    error_message = "the URL carries no db number"
  }
  assert {
    condition     = length(output.valkey.member_clusters) == 2
    error_message = "member_clusters lists the two nodes (for B4)"
  }
}

run "module_applied_stats_no_valkey" {
  command = apply
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "stats"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    master_username         = "gkoi_admin"
    instance_class          = "db.t4g.small"
    allocated_storage       = 20
    max_allocated_storage   = 100
    multi_az                = true
    engine_version          = "16"
    log_min_duration_ms     = 1000
    backup_retention_days   = 7
    backup_window           = "10:00-10:30"
    maintenance_window      = "tue:11:00-tue:12:00"
    valkey_engine_version   = "8.0"
    valkey_parameter_family = "valkey8"
    secret_recovery_days    = 7
  }

  assert {
    condition     = aws_db_instance.this.manage_master_user_password == true && aws_db_instance.this.snapshot_identifier == "MOCK-NOT-SET-BY-CONFIG"
    error_message = "an empty instance with an RDS-managed master"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.pg) == 0 && output.valkey == null && length(aws_elasticache_replication_group.this) == 0
    error_message = "no admit list and no valkey: 0 ingress rules, no Valkey"
  }
}
