# `envs/prod2/ops` — SQL on prod 2's RDS from the dev box

> **Historical. This stack is an empty shell since 2026-12-24** (SPEC-PROD-OREGON-REMOVAL-V1 A3). The same pieces with the same
> names live in us-east-1, stack **`envs/prod2/va-ops`**; `prod-psql.sh` uses that one. How the task works, below, still holds:
> read `va-ops`, `va-compute`, `va-data` for `ops`, `compute`, `data`, and `iam/gkoi-orchestrator-va.json` for `-ops.json`.
> Do not follow "Apply order" here.

Each app's own RDS instance (`gkoi-prod2-pg-{cms,engine,fm}`; the old shared `gkoi-prod2-pg` was retired on
2026-12-18) is private to the VPC. The orchestrator's prod tools (GKOIBuilder_AI `scripts/session-tools/`:
`prod-psql.sh`, and on it `prodop.sh`, `mintlink-prod.sh`, `prod-del-ids.sh`, `stale-members.py`, `mac-readback.py`)
reach it through ONE one-off Fargate task per call:

```
prod-psql.sh <cms|engine|fm> [--write] [-F SEP] [-c SQL | -f FILE | < stdin]
  ssm get-parameter /gkoi/prod2/ops/psql-run-config      cluster, families, log group, networks.<app> (subnets + SGs)
  ecs run-task gkoi-prod2-ops-psql-<app>                 override: RUN_ID, SQL_GZ_B64 (≤ 7000 chars), SQL_SHA256, WRITE, FIELD_SEP
  ecs describe-tasks … until STOPPED
  logs get-log-events /gkoi/prod2/ecs/ops-psql <app>/psql/<task id>   → @@BEGIN / @@OUT / @@ERR / @@END rc=N, base64
```

| Piece | What |
|---|---|
| `aws_ecs_task_definition.psql` | `gkoi-prod2-ops-psql-{cms,engine,fm}`: 0.25 vCPU / 0.5 GiB, `gkoi/ci-postgres:16.15-alpine` by digest, user `postgres`, `scripts/psql.sh` inlined; PGHOST/PGPORT = compute's `app_db.<app>` (the instance that app's services use as applied; the plan REFUSES unless it is that app's own instance, the data stack's `product_db.<app>`; output `homes` shows it); PGDATABASE/PGUSER = the app's database + ONE role (`var.apps`), `PGPASSWORD` = that app's password secret (an ECS secret), `PGSSLMODE=require` |
| `aws_iam_role.exec` | `/gkoi/gkoi-prod2-exec-ops-psql`: pull the mirror, write the log group, read the THREE app password secrets (ARNs from compute's `secrets_to_fill`). **No task role** — the container has no AWS credentials. Never the RDS master. |
| `aws_cloudwatch_log_group.psql` | `/gkoi/prod2/ecs/ops-psql`, 1 day (it holds query RESULTS, base64; the tool reads them within seconds) |
| `aws_ssm_parameter.run_config` | `/gkoi/prod2/ops/psql-run-config` — no secret in it. `networks.<app>` = compute's `run_task_network_by_app.<app>` (the subnets + [shared tasks SG, that app's product SG]; SPEC-PROD-NO-CROSSOVER-V1 B5a), so each app's task can reach its OWN instance after the switch. No top-level `subnets` / `securityGroups` any more |

Inside the task (`scripts/psql.sh`): the SQL's sha256 is checked, then `psql -X -q -t -A -1 -v ON_ERROR_STOP=1` — ONE
transaction, stopped + rolled back at the first error; `default_transaction_read_only=on` unless `WRITE=1` (a
seatbelt, not a fence: the app role OWNS its database, so the task can do whatever the service can — the brief's
"SELECT/INSERT/DELETE only" would need a separate grant-limited DB role, created as the master; not done here);
`statement_timeout` 120 s, `lock_timeout` 10 s, a 300 s wall clock (busybox `timeout`), so a task always stops by
itself. The SQL text is never logged (its size is). Exit = psql's code; 64 bad input.

Why this path (2026-11-11), not ECS Exec into the cms container or an SSM port-forward through a box: both of those
need the Session Manager plugin and an interactive websocket session, which `gkoi-aws` (the AWS CLI in a plain
container) cannot run, and Exec would put ops SQL inside the one live CMS task with its full environment. RunTask +
logs are plain API calls, the pattern the rehearsal already uses, and the task holds only one password.
Cost: ~30–90 s per call (a Fargate start), cents per month.

## Apply order

1. Apply this stack (reads data, compute, registry state; `gkoi/ci-postgres:16.15-alpine` is already mirrored):
   `tools/gkoi-infra-run ops plan`, read it (creates 1 log group, 1 role + policy, 3 task definitions, 1 SSM
   parameter — nothing replaced or destroyed), then `tools/gkoi-infra-run ops apply`.
2. Attach `iam/gkoi-orchestrator-ops.json` to `gkoi-orchestrator` (`iam/README.md` — the operator or an MCP sign-in).
3. From the dev box: `scripts/session-tools/prod-psql.sh cms -c 'select 1'` → `1`; then a read the tools rely on
   (`prod-psql.sh fm -c 'select count(*) from assets'`).
