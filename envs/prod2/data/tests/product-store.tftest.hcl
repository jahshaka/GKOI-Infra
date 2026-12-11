# Offline checks of SPEC-PROD-NO-CROSSOVER-V1 B2: per-product stores (mock provider: no AWS call, no state).
# From envs/prod2/data:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/data hashicorp/terraform:1.9.8 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'
#
# The stack runs are PLANS: the stack holds prevent_destroy buckets, so an applied run could never be torn down.
# The module's own resources are checked through its `shape` output; the last runs apply the module alone.

# Fixed mock values: the stack's policy documents must be JSON, the existing db_master_secret_arn output indexes
# master_user_secret[0], and the alerts topic ARN is compared by the tests.
mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_resource "aws_db_instance" {
    defaults = {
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

# The network stack's outputs as B1 left them (product SGs for cms / engine / fm only; no stats / trial key).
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

# 1. Defaults: no store, no new rule, no new read; the old Valkey peers are the three pinned CIDRs.
run "defaults_create_nothing" {
  command = plan

  assert {
    condition     = length(module.store) == 0
    error_message = "with defaults no product store is planned"
  }
  assert {
    condition     = length(output.product_db) == 0 && length(output.product_valkey) == 0
    error_message = "with defaults product_db and product_valkey are empty maps"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.efs_from_cms_tasks) == 0
    error_message = "with defaults no EFS rule from the cms product SG"
  }
  assert {
    condition     = length(data.aws_sns_topic.alerts) == 0
    error_message = "with no Valkey store the alerts topic is not read"
  }
  assert {
    condition     = sort(keys(var.products)) == tolist(["cms", "engine", "fm", "stats", "trial"]) && alltrue([for p in values(var.products) : !p.create])
    error_message = "the default products map has the five keys, every one create = false"
  }
  assert {
    condition     = sort(keys(aws_vpc_security_group_ingress_rule.valkey_from_peers)) == tolist(["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"])
    error_message = "the OLD Valkey admits exactly the three pinned edge CIDRs"
  }
  assert {
    condition     = aws_db_instance.pg.identifier == "gkoi-prod2-pg" && aws_elasticache_replication_group.valkey.replication_group_id == "gkoi-prod2-valkey"
    error_message = "the shared stores are unchanged"
  }
}

# 2 + 3c. fm: restored Multi-AZ instance admitting only the fm SG; a 2-node Valkey with failover, Multi-AZ, one SG
# rule, no CIDR, and the alerts topic for its events.
run "fm_on" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
  }

  assert {
    condition     = keys(module.store) == ["fm"]
    error_message = "exactly the fm store is planned"
  }
  assert {
    condition     = module.store["fm"].shape.db_snapshot_identifier == "gkoi-prod2-pg-final-split-x"
    error_message = "the fm instance is restored from the given snapshot"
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
    condition     = module.store["fm"].shape.valkey.snapshot_name == "gkoi-prod2-valkey-final-split-x"
    error_message = "the fm Valkey is restored from the given snapshot"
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
  assert {
    condition     = sort(keys(aws_vpc_security_group_ingress_rule.valkey_from_peers)) == tolist(["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"])
    error_message = "the OLD Valkey peers are untouched"
  }
}

# 3. engine: its Valkey takes the engine SG plus one CIDR rule per peered edge VPC; its Postgres admits no CIDR.
run "engine_on" {
  command = plan

  variables {
    products = { engine = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
  }

  assert {
    condition     = module.store["engine"].shape.valkey.ingress_sg_ids == tolist(["sg-0engine"])
    error_message = "the engine Valkey has exactly one SG rule, from the engine product SG"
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

# 3b. Singapore enabled in the network: the engine store follows edge_cidrs (4 CIDRs), the OLD SG stays pinned (3).
run "singapore_never_joins_the_shared_valkey" {
  command = plan

  variables {
    products          = { engine = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
    valkey_peer_cidrs = ["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"]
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
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.valkey_from_peers) == 3 && !contains(keys(aws_vpc_security_group_ingress_rule.valkey_from_peers), "10.50.0.0/16")
    error_message = "the OLD Valkey keeps exactly 3 peer CIDRs, none of them Singapore"
  }
}

# 3b'. The same with the committed default (no valkey_peer_cidrs given): the pin holds by itself.
run "singapore_pin_is_the_default" {
  command = plan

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
    condition     = sort(keys(aws_vpc_security_group_ingress_rule.valkey_from_peers)) == tolist(["10.20.0.0/16", "10.30.0.0/16", "10.40.0.0/16"])
    error_message = "with the default valkey_peer_cidrs the OLD Valkey never admits 10.50.0.0/16"
  }
}

# 4. stats: an instance whose SG has 0 ingress rules (its rules live in the stats stack, B6), and no Valkey.
run "stats_on" {
  command = plan

  variables {
    products = { stats = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x" } }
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

# trial: the rehearsal copy of fm admits the fm product SG, with a Valkey.
run "trial_on" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211" } }
  }

  assert {
    condition     = module.store["trial"].shape.pg_ingress_sg_ids == tolist(["sg-0fm"]) && module.store["trial"].shape.valkey.ingress_sg_ids == tolist(["sg-0fm"])
    error_message = "the trial stores admit the fm product SG"
  }
  assert {
    condition     = length(module.store["trial"].shape.valkey.ingress_cidrs) == 0
    error_message = "the trial Valkey admits no peer CIDR"
  }
  assert {
    condition     = module.store["trial"].shape.db_deletion_protection == true
    error_message = "the trial instance is deletion-protected by default too (R1)"
  }
  assert {
    condition     = module.store["trial"].shape.db_skip_final_snapshot == true && module.store["trial"].shape.db_final_snapshot_id == null
    error_message = "the trial instance takes no final snapshot, so a second teardown cannot collide on its name (SF7)"
  }
  assert {
    condition     = module.store["trial"].shape.valkey.secret_recovery_days == 0
    error_message = "the trial Valkey secret is deleted at once, so a second rehearsal can re-create gkoi/prod2/trial/valkey (SF7)"
  }
}

# R1: deletion_protection is per product. trial = false (spec 6.2 step 7, first apply) while fm keeps the default.
run "deletion_protection_off_for_trial_only" {
  command = plan

  variables {
    products = {
      fm    = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" }
      trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211", deletion_protection = false }
    }
  }

  assert {
    condition     = module.store["trial"].shape.db_deletion_protection == false
    error_message = "deletion_protection = false reaches the trial instance"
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
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211", admit = "none" } }
  }

  assert {
    condition     = length(module.store["trial"].shape.pg_ingress_sg_ids) == 0 && length(module.store["trial"].shape.valkey.ingress_sg_ids) == 0
    error_message = "admit = none leaves both stores with no SG rule"
  }
}

run "admit_own_key_is_allowed" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211", admit = "fm" } }
  }

  assert {
    condition     = module.store["trial"].shape.pg_ingress_sg_ids == tolist(["sg-0fm"])
    error_message = "trial may name its own default (fm)"
  }
}

run "admit_another_product_refused" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x", admit = "cms" } }
  }

  expect_failures = [var.products]
}

run "admit_trial_to_engine_refused" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211", admit = "engine" } }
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

# SF8: only the split's and the rehearsal's snapshots.
run "stray_rds_snapshot_refused" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "rds:gkoi-prod2-pg-2026-12-10-09-00", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
  }

  expect_failures = [var.products]
}

run "stray_valkey_snapshot_refused" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-final" } }
  }

  expect_failures = [var.products]
}

# The kinds are not interchangeable: an RDS name in the Valkey field (and the reverse) is refused.
run "crossed_snapshot_kinds_refused" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-valkey-trial-20261211", valkey_snapshot_name = "gkoi-prod2-pg-trial-20261211" } }
  }

  expect_failures = [var.products]
}

# SF8 follow-up: the snapshot kind is tied to the key. trial takes only -trial- snapshots; the real products only
# -final-split- archives. Each run crosses ONE field, so each validation is proved on its own.
run "trial_with_final_split_rds_refused" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211" } }
  }

  expect_failures = [var.products]
}

run "trial_with_final_split_valkey_refused" {
  command = plan

  variables {
    products = { trial = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-20261211" } }
  }

  expect_failures = [var.products]
}

run "fm_with_trial_rds_refused" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
  }

  expect_failures = [var.products]
}

run "fm_with_trial_valkey_refused" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211" } }
  }

  expect_failures = [var.products]
}

run "cms_with_trial_rds_refused" {
  command = plan

  variables {
    products = { cms = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211", valkey_snapshot_name = "gkoi-prod2-valkey-final-split-x" } }
  }

  expect_failures = [var.products]
}

run "engine_with_trial_valkey_refused" {
  command = plan

  variables {
    products = { engine = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x", valkey_snapshot_name = "gkoi-prod2-valkey-trial-20261211" } }
  }

  expect_failures = [var.products]
}

run "stats_with_trial_rds_refused" {
  command = plan

  variables {
    products = { stats = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211" } }
  }

  expect_failures = [var.products]
}

# The products map takes the five keys only.
run "unknown_product_key_refused" {
  command = plan

  variables {
    products = { rehearsal = { create = true, snapshot_identifier = "gkoi-prod2-pg-trial-20261211" } }
  }

  expect_failures = [var.products]
}

# 5. A store is never created empty: create = true without a snapshot fails the plan (the stack's validation here;
# the module's own preconditions are proved by the module runs at the end).
run "no_snapshot_fails" {
  command = plan

  variables {
    products = { stats = { create = true } }
  }

  expect_failures = [var.products]
}

run "no_valkey_snapshot_fails" {
  command = plan

  variables {
    products = { fm = { create = true, snapshot_identifier = "gkoi-prod2-pg-final-split-x" } }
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

# ---------------------------------------------------------------------------------------------------------------
# The module alone (applied with the mock, so it is torn down): its preconditions, its outputs after apply.
# ---------------------------------------------------------------------------------------------------------------

run "module_precondition_rds_snapshot" {
  command = plan
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "fm"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    admit_sg_ids            = ["sg-0fm"]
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
    snapshot_identifier     = null
  }
  expect_failures = [aws_db_instance.this]
}

run "module_precondition_valkey_snapshot" {
  command = plan
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "fm"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    admit_sg_ids            = ["sg-0fm"]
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
    snapshot_identifier     = "snap-rds"
    valkey                  = true
    valkey_snapshot_name    = null
  }
  expect_failures = [aws_elasticache_replication_group.this]
}

run "module_applied_fm" {
  command = apply
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "fm"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    admit_sg_ids            = ["sg-0fm"]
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
    snapshot_identifier     = "snap-rds"
    managed_master          = false
    valkey                  = true
    valkey_snapshot_name    = "snap-valkey"
    valkey_replicas         = 1
    notification_topic_arn  = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"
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
    condition     = aws_db_instance.this.manage_master_user_password == null && output.db.master_secret_arn == null
    error_message = "managed_master = false leaves the master unmanaged and master_secret_arn null"
  }
  assert {
    condition     = aws_db_instance.this.deletion_protection && aws_db_instance.this.storage_encrypted && !aws_db_instance.this.publicly_accessible && aws_db_instance.this.final_snapshot_identifier == "gkoi-prod2-pg-fm-final"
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

run "module_applied_unprotected_trial" {
  command = apply
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "trial"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
    admit_sg_ids            = ["sg-0fm"]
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
    secret_recovery_days    = 0
    snapshot_identifier     = "gkoi-prod2-pg-trial-20261211"
    valkey                  = true
    valkey_snapshot_name    = "gkoi-prod2-valkey-trial-20261211"
    deletion_protection     = false
    skip_final_snapshot     = true
  }

  assert {
    condition     = aws_db_instance.this.deletion_protection == false && aws_db_instance.this.skip_final_snapshot == true && aws_db_instance.this.final_snapshot_identifier == null
    error_message = "deletion_protection = false and skip_final_snapshot = true reach the instance; no final snapshot name"
  }
  assert {
    condition     = aws_secretsmanager_secret.valkey[0].recovery_window_in_days == 0
    error_message = "secret_recovery_days = 0 reaches the Valkey secret"
  }
}

run "module_applied_managed_master" {
  command = apply
  module {
    source = "../../../modules/product-store"
  }
  variables {
    name                    = "stats"
    vpc_id                  = "vpc-0home"
    subnet_ids              = ["subnet-0a", "subnet-0b"]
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
    snapshot_identifier     = "snap-rds"
  }

  assert {
    condition     = aws_db_instance.this.manage_master_user_password == true && output.db.master_secret_arn == "arn:aws:secretsmanager:us-west-2:127214190346:secret:rds!db-mock-AbCdEf"
    error_message = "managed_master (default true) asks RDS to manage the master and exposes its secret ARN"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.pg) == 0 && output.valkey == null && length(aws_elasticache_replication_group.this) == 0
    error_message = "no admit list and no valkey: 0 ingress rules, no Valkey"
  }
}
