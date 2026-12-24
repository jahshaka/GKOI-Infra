# iam/ — policies for roles this repo does NOT manage

`gkoi-orchestrator` (`/gkoi/gkoi-orchestrator`, the dev box's unattended AWS access through IAM Roles Anywhere,
`~/.local/bin/gkoi-aws`) was created by hand in P0 with hand-attached inline policies (`gkoi-orchestrator-ci-images`,
`-night`, `-sprint`); the runner role may not edit it, so these files are attached by the operator or an AWS MCP
sign-in, never by a stack.

> **Since 2026-12-24 the us-west-2 control plane is gone** (SPEC-PROD-OREGON-REMOVAL-V1). Four files here name only objects in
> us-west-2 that no longer exist: `-ops`, `-origin-lock`, `-site-roles-door`, `-stats-bootstrap`. They grant nothing useful
> now. The one in use is **`-va`**. Clean-up of the files and of the live copies is that spec's B5: shown to the operator first.

- `gkoi-orchestrator-ops.json` — **historical: us-west-2, its objects were removed 2026-12-24; `prod-psql.sh` works through `-va` (below).** What `scripts/session-tools/prod-psql.sh` (GKOIBuilder_AI) needs to run SQL on prod 2's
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

- `gkoi-orchestrator-origin-lock.json` — **names the us-west-2 secret, removed 2026-12-24. The live one is in us-east-1 (`va-secrets`): a us-east-1 twin of this file is needed before the lock is ever switched on.** `secretsmanager:GetSecretValue`, `ListSecretVersionIds` and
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

- `gkoi-orchestrator-site-roles-door.json` — **historical: the us-west-2 secret, removed 2026-12-24; the switch it served was finished 2026-12-18.** `secretsmanager:GetSecretValue` on the ONE secret
  `gkoi/prod2/edge/site-roles-door` (edge-alb's private door to the site's API service, GKOIBuilder SPEC-SITE-ROLES-V1
  §6 (3); docs/runbooks/SITE-ROLES-PROD-SWITCH.md). `tools/site-roles-door-check put-secret` reads the stored value
  back (to prove it is byte-exact) and `door --from-secret` reads it for the checks — never printed. (Storing uses the
  role's existing `PutSecretValue` on `gkoi/prod2/*`.) Attach it before step A2 of the runbook; remove it after step E:

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-site-roles-door \
  --policy-document file://iam/gkoi-orchestrator-site-roles-door.json
```

- `gkoi-orchestrator-va.json` — the move to us-east-1 (GKOIBuilder SPEC-PROD-MOVE-TO-VIRGINIA-V3 B6): the `ops` policy's
  us-east-1 twin (`envs/prod2/va-ops`), and what `tools/gkoi-move-*` and `gkoi-home-services` called. **State 2026-12-24:** those
  tools are retired and `va-move` is destroyed; only the SQL task's part is still needed. The move statements are still in the
  file and are to be taken out (SPEC-PROD-OREGON-REMOVAL-V1 B5). The rest of this entry is from before the move.
  **Accept this first:** it names no `GetSecretValue`, but a RunTask caller
  may override a container's command, and the move tasks hold the NEW databases' master passwords and roles that read the
  secrets they copy; with the right to read their logs its holder could print them (the risk written at `stats-bootstrap`
  below). When `va-move` goes (G4), take the move statements out; the SQL task's part stays. A role's inline policies may
  hold 10,240 characters together, white space not counted, and this one is about 5,100: if AWS answers `LimitExceeded`,
  attach it as a managed policy (limit 6,144).
  Not in it: `GetSecretValue` on `site-origin` / `site-roles-door` (the `origin-lock` / `site-roles-door` twins, needed only
  when the lock or the door is switched on in us-east-1) and `ssm:SendCommand` (the `-sprint` policy grants it everywhere):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-va \
  --policy-document file://iam/gkoi-orchestrator-va.json
# check from the dev box (prints the run config, no AccessDenied; the move's markers are gone):
gkoi-aws ssm get-parameter --region us-east-1 --name /gkoi/prod2/ops/psql-run-config --query Parameter.Value --output text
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

- (`gkoi-orchestrator-db-split.json` — the no-crossover split's policy for `tools/gkoi-db-split` — was REMOVED on
  2026-12-18 with the split's tasks and the old shared stores (`docs/runbooks/RETIRE-OLD-SHARED-STORES.md`). It was an
  INLINE policy on `gkoi-orchestrator`, detached on 2026-12-17 after the switch; before deleting the file the runbook
  checks it is absent: `aws iam list-role-policies --role-name gkoi-orchestrator` must not list it.)

- `gkoi-orchestrator-stats-bootstrap.json` — **historical: the us-west-2 bootstrap task was removed 2026-12-24 and us-east-1 has none.** **Not attached; attaching it would let its holder read the RDS master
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
