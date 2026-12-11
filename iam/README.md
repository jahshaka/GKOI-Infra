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
  (SPEC-PROD-NO-CROSSOVER-V1 B5b, stack `envs/prod2/db-restore`): `ssm:GetParameter` on
  `/gkoi/prod2/db-restore/run-config` (its `prune_families` / `flush_families` and `networks.<family>`); `ecs:RunTask` on
  `gkoi-prod2-db-prune-{cms,engine,fm,trial}` and `gkoi-prod2-valkey-flush-{cms,engine,fm,trial}` only, only in cluster
  `gkoi-prod2`; `iam:PassRole` on `/gkoi/gkoi-prod2-exec-db-split-*` only (one execution role per product; the tasks have
  NO task role), only to ECS tasks; `ecs:DescribeTasks` in that cluster (the exit code); `logs:GetLogEvents` on
  `/gkoi/prod2/ecs/db-restore`. **The same risk as the stats bootstrap below, and larger:** a RunTask caller may override a
  container's command, and these execution roles inject the OLD RDS master, each product's NEW master, the app
  passwords and both Valkey URLs (with their auth tokens); with the log read, the holder of this policy can read all of
  them. **Agreed 12-11: attached for the rehearsal (spec 6.2) and the release window (spec 6.3) ONLY, and detached
  right after each**; it is never left attached between them or after the window. Not validated with Access Analyzer
  (no AWS call when written). Attach it AFTER `envs/prod2/db-restore` is applied, at the start of the rehearsal or the
  window:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-db-split \
  --policy-document file://iam/gkoi-orchestrator-db-split.json
# check from the dev box (prints the run config JSON, no AccessDenied):
gkoi-aws ssm get-parameter --name /gkoi/prod2/db-restore/run-config --query Parameter.Value --output text
# detach right after the rehearsal, and again right after the window:
aws iam delete-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-db-split
# then check the name is ABSENT. These are INLINE policies: list-attached-role-policies never shows them.
aws iam list-role-policies --role-name gkoi-orchestrator
```

- `gkoi-orchestrator-stats-bootstrap.json` — **window-only (agreed 12-11, as db-split above): attached for the
  rehearsal and the release window ONLY, detached right after each.** Attached, it lets its holder read the RDS master
  password via RunTask overrides plus the log. (A RunTask caller may override the container's command — e.g. to print `PGPASSWORD`, which the task's
  execution role injects from the RDS-managed master secret — and this policy also grants reading the task's log.) The
  stats stack's ONE-OFF database bootstrap (`envs/prod2/stats/README.md` "Apply order" step 5) is run by the OPERATOR's
  own AWS user (PowerUserAccess + the /gkoi/ roles), as the apply is. What the file would grant: `ssm:GetParameter` on
  `/gkoi/prod2/stats/db-bootstrap-run-config`; `ecs:RunTask` on the `gkoi-prod2-stats-db-bootstrap` family only, only in
  cluster `gkoi-prod2`; `iam:PassRole` on `/gkoi/gkoi-prod2-exec-stats-db-bootstrap` only (the task has NO task role),
  only to ECS tasks; `ecs:DescribeTasks` in that cluster (the exit code); `logs:GetLogEvents` on
  `/gkoi/prod2/ecs/stats-db-bootstrap`. At the start of the rehearsal or the window:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-stats-bootstrap \
  --policy-document file://iam/gkoi-orchestrator-stats-bootstrap.json
# check from the dev box (prints the run config JSON, no AccessDenied):
gkoi-aws ssm get-parameter --name /gkoi/prod2/stats/db-bootstrap-run-config --query Parameter.Value --output text
# detach right after the rehearsal, and again right after the window:
aws iam delete-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-stats-bootstrap
# then check the name is ABSENT. These are INLINE policies: list-attached-role-policies never shows them.
aws iam list-role-policies --role-name gkoi-orchestrator
```
