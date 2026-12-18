# iam/ — policies for roles this repo does NOT manage

`gkoi-orchestrator` (`/gkoi/gkoi-orchestrator`, the dev box's unattended AWS access through IAM Roles Anywhere,
`~/.local/bin/gkoi-aws`) was created by hand in P0 with hand-attached inline policies (`gkoi-orchestrator-ci-images`,
`-night`, `-sprint`); the runner role may not edit it, so these files are attached by the operator or an AWS MCP
sign-in, never by a stack.

- `gkoi-orchestrator-ops.json` — what `scripts/session-tools/prod-psql.sh` (GKOIBuilder_AI) needs to run SQL on prod 2's
  RDS through the `ops` stack's task: `ssm:GetParameter` on `/gkoi/prod2/ops/psql-run-config`; `ecs:RunTask` on the
  three `gkoi-prod2-ops-psql-{cms,engine,fm}` families, only in cluster `gkoi-prod2`; `iam:PassRole` on
  `/gkoi/gkoi-prod2-exec-ops-psql` only, only to ECS tasks; `ecs:DescribeTasks` in that cluster; `logs:GetLogEvents` on
  `/gkoi/prod2/ecs/ops-psql`. Nothing else — no Secrets Manager, no ECS Exec, no SSM sessions, no S3 (the SQL travels
  in the RunTask override; the task reads its database password itself, through its execution role). Access Analyzer
  `ValidatePolicy`: no findings (2026-11-11). Attach it AFTER `envs/prod2/ops` is applied (the ARNs must exist for it to
  be useful, not for it to be valid):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-ops \
  --policy-document file://iam/gkoi-orchestrator-ops.json
# check from the dev box (should print the run config JSON, no AccessDenied):
gkoi-aws ssm get-parameter --name /gkoi/prod2/ops/psql-run-config --query Parameter.Value --output text
```

- `gkoi-orchestrator-origin-lock.json` — `secretsmanager:GetSecretValue`, `ListSecretVersionIds` and
  `UpdateSecretVersionStage` on the ONE secret `gkoi/prod2/edge/site-origin` (edge-alb's site-origin lock, README "The
  site-origin lock"). `tools/gkoi-origin-header` needs it from the FIRST roll-out on: `set` reads the stored value back
  (to prove it has no trailing newline) before it goes to CloudFront, `check` compares CloudFront's header with the
  secret, a rotation stages / promotes versions. (Storing a value uses the role's existing `PutSecretValue` on
  `gkoi/prod2/*`, CloudFront its existing `cloudfront:UpdateDistribution`, the lock's state `elasticloadbalancing:Describe*`.)
  Attach it BEFORE `gkoi-origin-header set` (the ARN pattern is valid before the secret exists):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-origin-lock \
  --policy-document file://iam/gkoi-orchestrator-origin-lock.json
# check from the dev box, after edge-alb created the secret (prints 0, no AccessDenied):
gkoi-aws secretsmanager list-secret-version-ids --secret-id gkoi/prod2/edge/site-origin --query 'length(Versions)'
```

- `gkoi-orchestrator-site-roles-door.json` — `secretsmanager:GetSecretValue` on the ONE secret
  `gkoi/prod2/edge/site-roles-door` (edge-alb's private door to the site's API service, GKOIBuilder SPEC-SITE-ROLES-V1
  §6 (3); docs/runbooks/SITE-ROLES-PROD-SWITCH.md). `tools/site-roles-door-check put-secret` reads the stored value
  back (to prove it is byte-exact) and `door --from-secret` reads it for the checks — never printed. (Storing uses the
  role's existing `PutSecretValue` on `gkoi/prod2/*`.) Attach it before step A2 of the runbook; remove it after step E:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-site-roles-door \
  --policy-document file://iam/gkoi-orchestrator-site-roles-door.json
```

- `gkoi-orchestrator-upgrade-page.json` — what `tools/gkoi-upgrade-page` (the maintenance-page switch,
  `envs/prod2/upgrade-page`) needs: `cloudfront:DescribeKeyValueStore` (find the store by name) and
  `cloudfront-keyvaluestore:DescribeKeyValueStore`, `ListKeys`, `GetKey`, `UpdateKeys`, on the account's key-value
  stores (`key-value-store/*` — the store's id is a UUID made at apply; narrow it to the exact ARN, the stack's output
  `kvs_arn`, once applied). Nothing else: no function, no distribution right. Attach it after the stack is applied and
  check with `tools/gkoi-upgrade-page status` (prints `mode: off`, no AccessDenied):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-upgrade-page \
  --policy-document file://iam/gkoi-orchestrator-upgrade-page.json
```

- `gkoi-orchestrator-db-split.json` — what the orchestrator needs to run the no-crossover split's one-off tasks
  (SPEC-PROD-NO-CROSSOVER-V1 revision 5, through `tools/gkoi-db-split`), and NOTHING else: `ssm:GetParameter` on the two
  run configs `/gkoi/prod2/db-restore/run-config` and `/gkoi/prod2/stats/db-copy-run-config`; `ecs:RunTask` on
  `gkoi-prod2-db-copy-{cms,engine,fm}`, `gkoi-prod2-stats-db-copy` and `gkoi-prod2-valkey-keys-engine` only, only in
  cluster `gkoi-prod2`; `iam:PassRole` on `/gkoi/gkoi-prod2-exec-db-split-*` only (one execution role per copy task —
  `…-cms`, `…-engine`, `…-fm`, `…-stats` — and `…-engine-keys` for the key carry; the tasks have NO task role), only to
  ECS tasks; `ecs:DescribeTasks` in that cluster (the exit code); `logs:GetLogEvents` on `/gkoi/prod2/ecs/db-restore` and
  on the `copy/*` streams of `/gkoi/prod2/ecs/stats-db-bootstrap`. The split never needs the stats-bootstrap policy
  below (audit M5: the copy task makes the stats database; the bootstrap never runs on the own instance). **The risk:**
  a RunTask caller may override a container's command, and these execution roles inject each product's NEW RDS master,
  the app passwords and the engine's two Valkey URLs (with their auth tokens); with the log read, the holder of this
  policy can read all of them. (No task carries the OLD RDS master.) **Attached for the build + switch only (R5.2
  Stages A–C: from the db-restore apply through the trial copies, the switch and the fence), detached right after**;
  never left attached after the switch. Not validated with Access Analyzer (no AWS call when written). Attach it AFTER
  `envs/prod2/db-restore` is applied:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-db-split \
  --policy-document file://iam/gkoi-orchestrator-db-split.json
# check from the dev box (prints the run config JSON, no AccessDenied):
gkoi-aws ssm get-parameter --name /gkoi/prod2/db-restore/run-config --query Parameter.Value --output text
# detach right after the switch:
aws iam delete-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-db-split
# then check the name is ABSENT. These are INLINE policies: list-attached-role-policies never shows them.
aws iam list-role-policies --role-name gkoi-orchestrator
```

- `gkoi-orchestrator-stats-bootstrap.json` — **not attached; attaching it would let its holder read the RDS master
  password via RunTask overrides plus the log; only for a future orchestrator-run bootstrap, after that risk is
  accepted.** (A RunTask caller may override the container's command — e.g. to print `PGPASSWORD`, which the task's
  execution role injects from the RDS-managed master secret — and this policy also grants reading the task's log.) The
  stats stack's ONE-OFF database bootstrap (`envs/prod2/stats/README.md` "Apply order" step 5) is run by the OPERATOR's
  own AWS user (PowerUserAccess + the /gkoi/ roles), as the apply is. What the file would grant: `ssm:GetParameter` on
  `/gkoi/prod2/stats/db-bootstrap-run-config`; `ecs:RunTask` on the `gkoi-prod2-stats-db-bootstrap` family only, only in
  cluster `gkoi-prod2`; `iam:PassRole` on `/gkoi/gkoi-prod2-exec-stats-db-bootstrap` only (the task has NO task role),
  only to ECS tasks; `ecs:DescribeTasks` in that cluster (the exit code); `logs:GetLogEvents` on
  `/gkoi/prod2/ecs/stats-db-bootstrap`. Should that risk ever be accepted:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-stats-bootstrap \
  --policy-document file://iam/gkoi-orchestrator-stats-bootstrap.json
# check from the dev box (prints the run config JSON, no AccessDenied):
gkoi-aws ssm get-parameter --name /gkoi/prod2/stats/db-bootstrap-run-config --query Parameter.Value --output text
```
