# Retire the OLD shared database and cache on PROD (`gkoi-prod2-pg` + `gkoi-prod2-valkey`)

> **Historical. Done on 2026-12-18.** Since then the whole us-west-2 control plane was removed too (2026-12-24,
> SPEC-PROD-OREGON-REMOVAL-V1): `db-restore` with its transit bucket, `compute` and `ops` are gone (directories removed, see git). **What
> still holds:** the snapshots are in **us-west-2**, and step 9 (three log groups in `data`, on or after 2027-01-17). `db-restore`'s
> log group is no longer in Terraform: delete it by hand then. **"Restore":** no product's subnet or security group is left in
> us-west-2. Make new ones there, or copy the snapshot to us-east-1 first.

> **WHAT CANNOT BE UNDONE: step 7.** It deletes the RDS instance `gkoi-prod2-pg` and the ElastiCache group
> `gkoi-prod2-valkey`. After it, the way back is a RESTORE from their final snapshots into NEW resources (section
> "Restore" below) — never the same instances, endpoints or auth token. Every other step is a code-only undo.

Agreed scope (operator 2026-12-17 / 2026-12-18, workspace `docs/TODO.md` "12-18: RETIRE the old shared stores"), ONE
removal: the two old stores; `envs/prod2/db-home.json` and the `db_home` switch in compute / stats / ops (removed, not
left behind a switch); the split's copy tasks, key-carry task, run configs, execution roles; the stats copy task;
`tools/gkoi-db-split` + its test, the retired `tools/gkoi-db-dump`; `iam/gkoi-orchestrator-db-split.json`; the
`valkey_peer_cidrs` leftovers and the Singapore rule on the OLD Valkey; the alarms and dashboard rows of the old stores.

**Kept on purpose** (not in the agreed scope): the transit bucket `gkoi-prod2-db-transit-127214190346` (stack
`db-restore`; empty — 0 objects on 2026-12-18 — a separate decision); the log groups `/gkoi/prod2/ecs/db-restore`,
`/aws/rds/instance/gkoi-prod2-pg/{postgresql,upgrade}`, `/gkoi/prod2/valkey/slow-log` until their 30-day retention has
run out (step 9, on or after 2027-01-17); the shared ECS tasks SG on the app tasks (the CMS EFS still admits it).

**Forward only.** Each apply needs the orchestrator's reading of its plan, line by line, against the list here. A plan
that shows ANY resource not listed for its step is not applied: stop and find out why.

## The steps at a glance (counts from REAL plan previews of this tree, 2026-12-18 ~18:35–18:50Z — "How the counts were derived")

| Step | Commit | Stack | `== plan summary` must be | Needs |
|---|---|---|---|---|
| 0 | — | — | §0 checks all pass | — |
| 1 | C1 | `compute` | 0, 0, 0, 0 (No changes) — nothing to apply | — |
| 2 | C1 | `ops` | 0, 0, 0, 0 (+ output `homes` loses its `home` key) — apply for the output | — |
| 3 | C1 | `stats` | 0 create, 1 update, 1 replace, 8 delete | `--allow-destroy` |
| 4 | C2 | `observability` | 0, 1 update, 0, 6 delete | `--allow-destroy` |
| 5 | C3 | `db-restore` | 0, 0, 0, 13 delete | `--allow-destroy` |
| 6 | C4 | `data` | 0, 1 update, 0, 0 (`deletion_protection` true → false) | — |
| 7 | C5 | `data` | 0, 0, 0, 17 delete — **IRREVERSIBLE** | `--allow-destroy` |
| 8 | — | — | manual: IAM check, the `~/prod-db-split/` summary, docs | — |
| 9 | C6 (on/after 2027-01-17) | `data`, `db-restore` | 0, 0, 0, 3 delete / 0, 0, 0, 1 delete | `--allow-destroy` |
| — | C3 | `media` | **NOT APPLIED in this window** (see step 5b) | — |

The order matters twice: **step 3 before step 7** (the stats SGs' egress rules `to_rds["app"]` / `["bootstrap"]`
reference the old RDS SG; while they exist AWS refuses to delete `gkoi-prod2-pg`'s SG and step 7 would stop half-way,
the instance already gone), and **steps 1–5 before step 7** (they stop every reader of the data stack's old outputs —
step 7 deletes those outputs, and a stack that still read one would fail its next plan).

## The commits (the orchestrator makes them; the builder left one working tree)

| Commit | Files |
|---|---|
| C1 "stop every reader" | `envs/prod2/db-home.json` (deleted); `envs/prod2/compute/{main,variables,outputs}.tf` + `tests/{no-crossover,plan,release-118,scaler,site-roles}.tftest.hcl`; `envs/prod2/ops/{main,variables,outputs}.tf`, `README.md`, `tests/no-crossover.tftest.hcl`; `envs/prod2/stats/{main,variables}.tf`, `stack/{bootstrap,iam,network,outputs,services,variables}.tf`, `scripts/db-bootstrap.sh`, `README.md`, `tests/{no-crossover,plan}.tftest.hcl` |
| C2 "old-store alarms" | `envs/prod2/observability/main.tf`, `tests/{product-stores,q11,site-roles}.tftest.hcl` |
| C3 "split tools + db-restore + media rule" | `envs/prod2/db-restore/{main,variables,outputs}.tf`, `scripts/*` (deleted), `tests/db-split.tftest.hcl` (deleted), `tests/retired.tftest.hcl` (new); `tools/gkoi-db-split`, `tools/gkoi-db-dump`, `tools/tests/db-split/*` (deleted); `iam/gkoi-orchestrator-db-split.json` (deleted); `iam/README.md`; `tools/README.md`; `envs/prod2/media/{main,outputs}.tf`, `tests/{plan,multi}.tftest.hcl` |
| C4 "old pg: protection off" | `envs/prod2/data/main.tf` = HEAD's file with ONLY the `deletion_protection = false` hunk (the builder's copy: scratch `retire/step5-data-main.tf`); `modules/product-store/main.tf` (the two `apply_method = "pending-reboot"` lines — see "The parameter-group drift") |
| C5 "old stores gone" | `envs/prod2/data/{main,outputs,variables}.tf` (the working tree's), `tests/product-store.tftest.hcl`; `modules/product-store/outputs.tf` (`shape.db_parameters`, for the test); `README.md`; this runbook |
| C6 (2027-01-17+) | remove `aws_cloudwatch_log_group.pg` + `.valkey_slow` (data) and `aws_cloudwatch_log_group.restore` (db-restore) |

## 0. Before step 1 (all must hold)

1. **The two final snapshots exist and are `available`** (read 2026-12-18 ~18:20Z, both `available`):
   ```
   gkoi-aws rds describe-db-snapshots --db-snapshot-identifier gkoi-prod2-pg-final-split-20261218 \
     --query 'DBSnapshots[0].[Status,SnapshotType,SnapshotCreateTime]'            # available, manual
   gkoi-aws elasticache describe-snapshots --snapshot-name gkoi-prod2-valkey-final-split-20261218 \
     --query 'Snapshots[0].[SnapshotStatus,SnapshotSource]'                        # available, manual
   ```
   Manual snapshots survive the deletes and are kept forever; NOTHING in this repo manages or deletes them.
2. **Nobody uses the old stores.** CloudWatch, the last 24 h: `AWS/RDS DatabaseConnections` for
   `DBInstanceIdentifier=gkoi-prod2-pg` = 0 every hour; `AWS/ElastiCache GetTypeCmds` + `SetTypeCmds` for
   `CacheClusterId=gkoi-prod2-valkey-001` = 0 (its ~5 idle connections are the service's own monitoring). Checked by the
   orchestrator at 18:1xZ on 2026-12-18 (0 since 2026-12-17 09Z).
3. **No running task names an old endpoint** (read 2026-12-18 by the builder, values never printed): the plaintext
   environment of the running task definitions of all 9 services in `gkoi-prod2` (cms 37, cms-api 1, cms-worker 1,
   engine-api 21, engine-worker 21, fm-api 9, fm-worker 9, statd 4, stats-app 5) holds neither
   `gkoi-prod2-pg.c9omcco2ybo5` nor `master.gkoi-prod2-valkey.o4gcp8`; no SSM String parameter under `/gkoi/prod2/` in the
   five regions does; of the 58 secrets, ONLY `gkoi/prod2/valkey` (the data stack's own, deleted at step 7) holds an old
   endpoint in AWSCURRENT. The hand-written `gkoi/prod2/engine/REDIS_URL`, `gkoi/prod2/fm/REDIS_URL` and
   `gkoi/prod2/cms/RATE_LIMIT_REDIS_URL` name the NEW stores (their AWSPREVIOUS versions still hold the old URLs: inert).
   The old RDS-managed master secret (`rds!db-5acdac07-…`) is deleted by RDS with the instance.
4. **AWS access** for the orchestrator (the runner via `gkoi-aws`, and the AWS MCP for the reads). The policy
   `gkoi-orchestrator-db-split` is NOT on the role (read 2026-12-18: the inline policies are cdn-prewarm, ci-images,
   night, ops, sprint, upgrade-page; no attached policies).
5. GKOI Live told ("data stack change on PROD, no service restarts") — no service rolls in any step.

## Step 1 — compute (C1): nothing to apply

```
tools/gkoi-infra-run compute plan
#   No changes. Your infrastructure matches the configuration.
#   == plan summary: 0 to create, 0 to update, 0 to replace, 0 to delete
```
Every app's `DB_HOST` / `POSTGRES_HOST` was already its own instance (db-home.json "own" since C1 / C2 of 12-17); the
code now reads ONLY `product_db` (the preflight refuses a missing store or product SG; there is no fallback). **No task
definition changes, no service rolls.** No apply needed (an apply would be empty).

## Step 2 — ops (C1)

```
tools/gkoi-infra-run ops plan
#   Changes to Outputs:  ~ homes = { cms / engine / fm: - home = "own" }   (pghost unchanged)
#   == plan summary: 0 to create, 0 to update, 0 to replace, 0 to delete
tools/gkoi-infra-run ops apply                     # records the output only
```
Verify: `prod-psql.sh cms -c 'select current_database()'` (one read) answers from `gkoi-prod2-pg-cms`.

## Step 3 — stats (C1)

```
tools/gkoi-infra-run stats plan
#   -/+ module.stack[0].aws_ecs_task_definition.bootstrap          (PGHOST gkoi-prod2-pg.… -> gkoi-prod2-pg-stats.…;
#                                                                     PGUSER/PGPASSWORD from rds!db-5acdac07-… (OLD master)
#                                                                     -> the stats instance's master; the script without
#                                                                     its "shared instance only" guard)
#   ~   module.stack[0].aws_iam_role_policy.exec["stats-db-bootstrap"]  (OwnSecrets: the OLD master ARN -> the stats master ARN)
#   -   module.stack[0].aws_ecs_task_definition.copy[0]            (gkoi-prod2-stats-db-copy)
#   -   module.stack[0].aws_iam_role.exec["db-split-stats"]
#   -   module.stack[0].aws_iam_role_policy.exec["db-split-stats"]
#   -   module.stack[0].aws_ssm_parameter.copy_run_config[0]       (/gkoi/prod2/stats/db-copy-run-config)
#   -   module.stack[0].aws_vpc_security_group_egress_rule.to_rds["app"], ["bootstrap"]           (to the OLD RDS SG)
#   -   module.stack[0].aws_vpc_security_group_ingress_rule.rds_from_stats["stats-app"], ["stats-db-bootstrap"]  (on it)
#   Plan: 1 to add, 1 to change, 9 to destroy.
#   == plan summary: 0 to create, 1 to update, 1 to replace, 8 to delete
tools/gkoi-infra-run stats apply --allow-destroy --yes
```
Nothing under `module.stack[0].module.app` / `module.statd` (the services) changes: `STATS_DATABASE_URL` already named
`gkoi-prod2-pg-stats`. The bootstrap is a ONE-OFF task definition (no service); it is not run here (it is idempotent on
the live database if ever run: it re-asserts the role and the owner and re-sets the password from the secret).
Verify: `curl -s -o /dev/null -w '%{http_code}\n' https://stats-admin.gkoi.com/` (the admin sign-in page, 200) and the
stats-app service steady (`gkoi-aws ecs describe-services --cluster gkoi-prod2 --services stats-app`).

## Step 4 — observability (C2)

```
tools/gkoi-infra-run observability plan
#   ~ aws_cloudwatch_dashboard.prod2      (the RDS widget loses the gkoi-prod2-pg CPU + connections rows; the Valkey
#                                          widget loses the gkoi-prod2-valkey memory + CPU rows; product rows unchanged)
#   - aws_cloudwatch_metric_alarm.rds_cpu, .rds_storage, .rds_memory, .rds_connections   (gkoi-prod2-rds-*)
#   - aws_cloudwatch_metric_alarm.valkey_memory, .valkey_cpu                             (gkoi-prod2-valkey-*-high)
#   Plan: 0 to add, 1 to change, 6 to destroy.
#   == plan summary: 0 to create, 1 to update, 0 to replace, 6 to delete
tools/gkoi-infra-run observability apply --allow-destroy --yes
```
Verify: `gkoi-aws cloudwatch describe-alarms --alarm-name-prefix gkoi-prod2-pg- --query 'length(MetricAlarms)'` → 16
(4 per product instance, untouched); `--alarm-name-prefix gkoi-prod2-rds-` → 0.

## Step 5 — db-restore (C3)

```
tools/gkoi-infra-run db-restore plan
#   - aws_ecs_task_definition.copy["cms"], ["engine"], ["fm"]      (gkoi-prod2-db-copy-*)
#   - aws_ecs_task_definition.keys[0]                              (gkoi-prod2-valkey-keys-engine)
#   - aws_iam_role.split_exec["cms"], ["engine"], ["fm"] + aws_iam_role_policy.split_exec["cms"], ["engine"], ["fm"]
#   - aws_iam_role.keys_exec[0] + aws_iam_role_policy.keys_exec[0]
#   - aws_ssm_parameter.run_config                                 (/gkoi/prod2/db-restore/run-config)
#   Changes to Outputs: images, run_config_parameter, split_exec_role_arns, split_task_families removed
#   Plan: 0 to add, 0 to change, 13 to destroy.
#   == plan summary: 0 to create, 0 to update, 0 to replace, 13 to delete     (NO line on the transit bucket or the log group)
tools/gkoi-infra-run db-restore apply --allow-destroy --yes
```
(ECS keeps the deregistered task definition revisions as INACTIVE; nothing runs them.)

### 5b. media — committed with C3, NOT applied now

The media stack's only retirement change is removing `aws_vpc_security_group_ingress_rule.valkey_from_home_box[0]` (a
rule ON the old Valkey SG; it disappears with that SG at step 7) and the `valkey_peer_cidrs` output. Its real plan today
ALSO shows 10 in-place updates that have nothing to do with this work: every region's `aws_launch_template.box`
(`image_id` → Canonical's newer Ubuntu 24.04 AMI from the SSM public parameter) and `aws_autoscaling_group.box` (the new
launch-template version) — `Plan: 0 to add, 10 to change, 1 to destroy`. Do not apply media in this window; its next
planned apply (an AMI / box change of its own) carries the rule's removal, and after step 7 the rule is already gone in
AWS (refresh drops it from state: no action). No running box changes either way (no `instance_refresh`), but that is the
media owner's change to make, not this one's.

## Step 6 — data: protection off (C4)

C4's `envs/prod2/data/main.tf` is HEAD's file with ONE hunk (the instance block):
```hcl
  deletion_protection       = false     # was true; with a comment naming this runbook
  skip_final_snapshot       = false
  final_snapshot_identifier = "${local.db_id}-final"
```
plus `modules/product-store/main.tf`'s two `apply_method = "pending-reboot"` lines (they make the plan show NOTHING on the
product stores — "The parameter-group drift").
```
tools/gkoi-infra-run data plan
#   ~ aws_db_instance.pg      deletion_protection = true -> false     (71 unchanged attributes hidden)
#   Plan: 0 to add, 1 to change, 0 to destroy.
#   == plan summary: 0 to create, 1 to update, 0 to replace, 0 to delete
tools/gkoi-infra-run data apply
```
Verify: `gkoi-aws rds describe-db-instances --db-instance-identifier gkoi-prod2-pg --query 'DBInstances[0].DeletionProtection'` → `false`.
(Undo: commit `true` back and apply — nothing else changed.)

**Final snapshot choice.** The instance keeps `skip_final_snapshot = false` and `final_snapshot_identifier =
"gkoi-prod2-pg-final"` (both already in state): the delete at step 7 takes a SECOND final snapshot,
`gkoi-prod2-pg-final`, at the moment of deletion, beside the manual `gkoi-prod2-pg-final-split-20261218`. Why not
`skip_final_snapshot = true`: it would need its own apply too (the provider reads it from STATE at delete time), it
saves only a few minutes and a few cents, and the second snapshot covers anything written between the manual snapshot
and the delete (expected: nothing — 0 connections). The name was checked free on 2026-12-18 (the only manual snapshots
are `…-final-split-20261218` and `gkoi-prod2-pg-pre118-20261130-1148`); if it existed, the delete would stop BEFORE
deleting anything. `delete_automated_backups = true` (state): the 7-day automated backups go with the instance; the
two final snapshots are the restore points. The ElastiCache group has no final-snapshot setting: its delete takes none;
the manual `gkoi-prod2-valkey-final-split-20261218` is the restore point (manual ElastiCache snapshots outlive the group).

## Step 7 — data: the old stores (C5) — IRREVERSIBLE

Only after steps 3 and 6 are applied (and 1, 2, 4, 5: no stack reads the outputs this step removes).
```
tools/gkoi-infra-run data plan
#   - aws_db_instance.pg                                  (gkoi-prod2-pg; deletion_protection false once step 6 is applied,
#                                                          skip_final_snapshot false, final_snapshot_identifier gkoi-prod2-pg-final)
#   - aws_db_parameter_group.pg16                         (gkoi-prod2-pg16 — the products use gkoi-prod2-pg16-<p>)
#   - aws_db_subnet_group.pg                              (gkoi-prod2-pg — the products use gkoi-prod2-pg-<p>)
#   - aws_security_group.pg + aws_vpc_security_group_ingress_rule.pg_from_tasks
#   - aws_elasticache_replication_group.valkey            (gkoi-prod2-valkey, member gkoi-prod2-valkey-001)
#   - aws_elasticache_parameter_group.valkey              (gkoi-prod2-valkey — the products use gkoi-prod2-valkey-<p>)
#   - aws_elasticache_subnet_group.valkey                 (gkoi-prod2-valkey — the products use gkoi-prod2-valkey-<p>)
#   - aws_security_group.valkey + aws_vpc_security_group_ingress_rule.valkey_from_tasks
#   - aws_vpc_security_group_ingress_rule.valkey_from_peers["10.20.0.0/16"], ["10.30.0.0/16"], ["10.40.0.0/16"],
#     ["10.50.0.0/16"]                                    (euc1, use1, apne1 and the Singapore rule)
#   - aws_secretsmanager_secret.valkey + aws_secretsmanager_secret_version.valkey   (gkoi/prod2/valkey; 7-day recovery)
#   - random_password.valkey_auth                         (state only)
#   Changes to Outputs: db_endpoint, db_instance_id, db_master_secret_arn, db_port, db_security_group_id, valkey_id,
#     valkey_primary_endpoint, valkey_secret_arn, valkey_security_group_id removed
#   Plan: 0 to add, 0 to change, 17 to destroy.
#   == plan summary: 0 to create, 0 to update, 0 to replace, 17 to delete
#   NOTHING under module.store[…], no EFS line, no bucket line, no log-group line.
tools/gkoi-infra-run data apply --allow-destroy --yes
```
The RDS delete runs ~5–15 minutes (the final snapshot first); the SG goes after the instance's network interface is
released (the provider retries). Verify:
```
gkoi-aws rds describe-db-instances --query 'DBInstances[].DBInstanceIdentifier'
#   ["gkoi-prod2-pg-cms","gkoi-prod2-pg-engine","gkoi-prod2-pg-fm","gkoi-prod2-pg-stats"]   (4, all available)
gkoi-aws elasticache describe-replication-groups --query 'ReplicationGroups[].[ReplicationGroupId,Status]'
#   gkoi-prod2-valkey-cms / -engine / -fm, all available   (3)
gkoi-aws rds describe-db-snapshots --snapshot-type manual --query 'DBSnapshots[].[DBSnapshotIdentifier,Status]'
#   gkoi-prod2-pg-final (available), gkoi-prod2-pg-final-split-20261218 (available), gkoi-prod2-pg-pre118-20261130-1148
gkoi-aws elasticache describe-snapshots --snapshot-name gkoi-prod2-valkey-final-split-20261218 --query 'Snapshots[0].SnapshotStatus'
curl -s -o /dev/null -w '%{http_code}\n' https://www.gkoi.com/health                 # 200 (the site)
curl -s -o /dev/null -w '%{http_code}\n' https://engine.gkoi.com/api/v1/healthz      # 200 (the engine)
curl -s -o /dev/null -w '%{http_code}\n' https://files.gkoi.com/api/v1/healthz       # 200 (the file server)
curl -s -o /dev/null -w '%{http_code}\n' https://stats-admin.gkoi.com/               # 200 (stats admin)
tools/site-roles-rollout-check                                                       # no service rolled
```
plus the observability alarms (`gkoi-prod2-pg-*`, `gkoi-prod2-valkey-*`): none red.

## 8. The manual steps (after step 7)

1. **IAM:** `gkoi-orchestrator-db-split` was an INLINE policy on `gkoi-orchestrator`, detached on 2026-12-17 after the
   switch (confirmed absent on 2026-12-18). Confirm once more: `aws iam list-role-policies --role-name gkoi-orchestrator`
   must not list it; if it does, `aws iam delete-role-policy --role-name gkoi-orchestrator --policy-name
   gkoi-orchestrator-db-split` (the operator or the orchestrator — the builder made no IAM call).
2. **`~/prod-db-split/`** (the switch's logs on this box): write a ONE-page summary into the workspace
   `docs/audit/` (what was copied when, the verify results, the fences, this retirement's apply times), then delete the
   folder.
3. Workspace docs: `docs/TODO.md` (the retirement line done; the log groups' 2027-01-17 removal), `docs/JOURNAL.md`,
   `docs/AWS-INFRASTRUCTURE-MANUAL.md` §12 items 5, 7, 8 and §13 item 2 (the old stores are gone), and the session-tools
   `prod-psql.sh` header that still names `gkoi-prod2-pg`.

## 9. On or after 2027-01-17 — the log groups (C6)

Remove `aws_cloudwatch_log_group.pg` and `aws_cloudwatch_log_group.valkey_slow` from `envs/prod2/data/main.tf` and
`aws_cloudwatch_log_group.restore` from `envs/prod2/db-restore/main.tf` (+ their test assertions); plans: data 0, 0, 0,
3 delete; db-restore 0, 0, 0, 1 delete. (`/aws/rds/instance/gkoi-prod2-pg/*` keep receiving nothing once the instance is
gone; their last events expire 30 days after step 7.)

## Restore (outline — only if an old database or cache is ever needed again)

Nothing restores INTO the deleted resources. A restore makes NEW ones beside the product stores; no service points at
them unless a later, separate change says so.
- **Postgres:** `aws rds restore-db-instance-from-db-snapshot --db-snapshot-identifier gkoi-prod2-pg-final (or
  …-final-split-20261218) --db-instance-identifier gkoi-prod2-pg-restored --db-instance-class db.t4g.small
  --db-subnet-group-name <a product's subnet group, e.g. gkoi-prod2-pg-cms> --vpc-security-group-ids <an SG that admits
  only the reader> --no-publicly-accessible --deletion-protection`, then the parameter group (`rds.force_ssl=1`), then
  read the data out (pg_dump through an ops-style one-off task). The master password: `--manage-master-user-password`
  on a modify. ~15–30 minutes.
- **Valkey:** `aws elasticache create-replication-group --replication-group-id gkoi-prod2-valkey-restored
  --snapshot-name gkoi-prod2-valkey-final-split-20261218 --engine valkey --cache-node-type cache.t4g.small
  --cache-subnet-group-name <a product's> --security-group-ids <…> --transit-encryption-enabled
  --at-rest-encryption-enabled --auth-token <new>` (the old auth token is gone with `gkoi/prod2/valkey`).
- Both are PROD writes: the operator's word first.

## The parameter-group drift (found by the step-6 preview, fixed in C4)

The first real `data` plan of this tree (before the fix) showed, besides the protection flag, `~ module.store["cms" |
"engine" | "fm" | "stats"].aws_db_parameter_group.this` — `rds.force_ssl` and `log_autovacuum_min_duration` from
`apply_method = "pending-reboot"` (as RDS records them) to `"immediate"` (the module's default), same values. It is the
drift data f173bdb fixed on the shared group, never fixed on the product groups (main had it too: any data apply since
the stores exist would have rewritten the four product parameter groups). The module now names both as
`pending-reboot`; the plan then shows nothing on the product stores. Pinned by `data/tests/product-store.tftest.hcl`.

## Shared resources that stay (checked)

| Resource | Why it is safe | How checked |
|---|---|---|
| the 4 product instances + their subnet / parameter groups, SGs, secrets | separate resources in `module.store[*]`, own names (`gkoi-prod2-pg-<p>`, `gkoi-prod2-pg16-<p>`) | step-7 preview: 0 lines under `module.store`; AWS: each instance's subnet / parameter group is its own |
| the 3 product Valkey groups + their subnet / parameter groups, SGs, secrets | own names (`gkoi-prod2-valkey-<p>`) | step-7 preview; AWS DescribeCacheClusters: each member uses `gkoi-prod2-valkey-<p>` groups and its own SG |
| the shared ECS tasks SG (`gkoi-prod2-ecs-tasks`, network) | only rules ON the old SGs reference it; those rules go with the old SGs | network is not planned; AWS: no SG has a rule TO the old Valkey SG; only the stats SGs had one TO the old RDS SG (removed at step 3) |
| KMS `aws/rds` (one AWS-managed key for all five instances), `aws/secretsmanager`, ElastiCache's | AWS-managed, not in any state | AWS: all five instances report the same key |
| EFS `gkoi-prod2-cms` + SG + rules, the two buckets | unchanged in data | step-7 preview: no EFS / bucket line |
| the data stack outputs other stacks read | `efs_*`, `product_db`, `product_valkey`, `rehearsal_vods_bucket`, `vod_archive_bucket` stay | `grep` of every `local.data.*` / `terraform_remote_state.data.outputs.*` in `envs/` after the change |
| the transit bucket (db-restore) | not in scope; no line | step-5 preview |
| the alerts topic, the dashboard | read only / updated in place (rows removed) | step-4 preview |

## Cost (Pricing API, us-west-2 on-demand, read 2026-12-18; 730 h / month)

| Retired | $ / month |
|---|---|
| RDS `gkoi-prod2-pg` db.t4g.small Single-AZ ($0.032 / h) | 23.36 |
| its gp3 storage, 20 GiB ($0.115 / GB-month) | 2.30 |
| ElastiCache `gkoi-prod2-valkey`, 1 × cache.t4g.small Valkey ($0.0256 / h) | 18.69 |
| 2 secrets (`gkoi/prod2/valkey`, the RDS-managed master) | 0.80 |
| 6 alarms | 0.60 |
| **saved** | **≈ 45.75** |

Added: the final snapshots' storage (RDS $0.095 / GB-month for snapshots once the instance is gone; ElastiCache $0.085 /
GB-month) — the databases held ~0.1 GB, so cents a month, kept forever.

## How the counts were derived

Real `tools/gkoi-infra-run <stack> plan --worktree` previews of the builder's tree against PROD state on 2026-12-18
(CodeBuild `gkoi-infra-runner`, plan only; logs in the builder's scratch): data (step-6 shape) 18:33Z, compute 18:35Z,
stats 18:38Z, ops 18:40Z, observability 18:42Z, media, db-restore, data (step-7 shape) ~18:48Z. The step-7 preview was
taken BEFORE step 6 is applied, so it shows `deletion_protection = true -> null` on the instance; after step 6 the same
line reads `false`, the counts do not change. Every step's resource list above is the preview's full list.
