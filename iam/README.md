# iam/ — policies for roles this repo does NOT manage

`gkoi-orchestrator` (`/gkoi/gkoi-orchestrator`, the dev box's unattended AWS access through IAM Roles Anywhere,
`~/.local/bin/gkoi-aws`) was created by hand in P0 with hand-attached inline policies (`gkoi-orchestrator-ci-images`,
`-night`, `-sprint`); the runner role may not edit it, so these files are attached by the operator or an AWS MCP
sign-in, never by a stack.

> **Since 2026-12-24 the us-west-2 control plane is gone** (SPEC-PROD-OREGON-REMOVAL-V1). In use: **`-va`** and `-upgrade-page`;
> `-origin-lock` is for the day the lock is switched on; `-site-roles-door` is historical. These are the FILES: the live copies on
> the role are changed by hand to match (SPEC-PROD-OREGON-CLEANUP-V1 Part 4), and until then may still say what the files said before.

- `gkoi-orchestrator-origin-lock.json` — `secretsmanager:GetSecretValue`, `ListSecretVersionIds` and
  `UpdateSecretVersionStage` on the ONE secret `gkoi/prod2/edge/site-origin` in us-east-1 (`va-edge-alb`'s site-origin lock,
  README "The site-origin lock"; off today). `tools/gkoi-origin-header` needs it from the FIRST roll-out on: `set` reads the stored value back
  (to prove it has no trailing newline) before it goes to CloudFront, `check` compares CloudFront's header with the
  secret, a rotation stages / promotes versions. (Storing a value uses the role's existing `PutSecretValue` on
  `gkoi/prod2/*`, CloudFront its existing `cloudfront:UpdateDistribution`, the lock's state `elasticloadbalancing:Describe*`.)
  Attach it BEFORE `gkoi-origin-header set` (the ARN pattern is valid before the secret exists):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-origin-lock \
  --policy-document file://iam/gkoi-orchestrator-origin-lock.json
# check from the dev box (prints a number, no AccessDenied; `va-secrets` made the secret):
gkoi-aws secretsmanager list-secret-version-ids --region us-east-1 --secret-id gkoi/prod2/edge/site-origin --query 'length(Versions)'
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

- `gkoi-orchestrator-va.json` — two jobs, both in us-east-1 only:
  - what `scripts/session-tools/prod-psql.sh` (GKOIBuilder_AI) needs to run SQL on PROD's databases through the `va-ops` stack's
    task: `ssm:GetParameter` on `/gkoi/prod2/ops/psql-run-config`; `ecs:RunTask` on the four
    `gkoi-prod2-ops-psql-{cms,engine,fm,stats}` families, only in cluster `gkoi-prod2`; `iam:PassRole` on
    `/gkoi/gkoi-prod2-exec-ops-psql-use1` only, only to ECS tasks; `ecs:DescribeTasks` and `ecs:StopTask` in that cluster;
    `logs:GetLogEvents` on `/gkoi/prod2/ecs/ops-psql`. The SQL travels in the RunTask override; the task reads its database
    password itself, through its execution role;
  - `ecs:DescribeServices` and `ecs:UpdateService` on the nine live services: a restart after a secret's value changed (the
    AWS manual §4.7).

  Nothing else: no Secrets Manager, no ECS Exec, no S3, no DNS, no scaling limits, no `"Resource": "*"`. The `va-ops` tests pin
  this file: change the two together. Reading the `site-origin` secret is `-origin-lock`'s; `ssm:SendCommand` is in the hand-attached
  `-sprint` policy. Size: 1,976 characters without white space (all inline policies of a role together may hold 10,240):

```bash
aws iam put-role-policy --role-name gkoi-orchestrator --policy-name gkoi-orchestrator-va \
  --policy-document file://iam/gkoi-orchestrator-va.json
# check from the dev box (prints the run config, no AccessDenied):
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

- (`gkoi-orchestrator-ops.json` and `gkoi-orchestrator-stats-bootstrap.json` were REMOVED with SPEC-PROD-OREGON-CLEANUP-V1:
  every object they named was in us-west-2 and is gone. `-ops` is replaced by `-va`; `-stats-bootstrap` was never attached.)
