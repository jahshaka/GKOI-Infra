# `envs/prod2/va-ops` — SQL on PROD's databases from the dev box

Everything here is in **us-east-1**. (The same stack for the old us-west-2 databases was `envs/prod2/ops`: removed on
2026-12-24, see git.)

Each app's own RDS instance (`gkoi-prod2-pg-{cms,engine,fm,stats}`, stack `va-data`) is private to the VPC. The orchestrator's prod
tools (GKOIBuilder_AI `scripts/session-tools/`: `prod-psql.sh`, and on it `prodop.sh`, `mintlink-prod.sh`, `prod-del-ids.sh`,
`stale-members.py`, `mac-readback.py`) reach it through ONE one-off Fargate task per call:

```
prod-psql.sh <cms|engine|fm|stats> [--write] [-F SEP] [-c SQL | -f FILE | < stdin]
  ssm get-parameter /gkoi/prod2/ops/psql-run-config      cluster, families, log group, networks.<app> (subnets + SGs)
  ecs run-task gkoi-prod2-ops-psql-<app>                 override: RUN_ID, SQL_GZ_B64 (≤ 7000 chars), SQL_SHA256, WRITE, FIELD_SEP
  ecs describe-tasks … until STOPPED
  logs get-log-events /gkoi/prod2/ecs/ops-psql <app>/psql/<task id>   → @@BEGIN / @@OUT / @@ERR / @@END rc=N, base64
```

| Piece | What |
|---|---|
| `aws_ecs_task_definition.psql` | `gkoi-prod2-ops-psql-{cms,engine,fm,stats}`: 0.25 vCPU / 0.5 GiB, `gkoi/ci-postgres:16.15-alpine` by digest from the us-east-1 registry, user `postgres`, `scripts/psql.sh` inlined; PGHOST/PGPORT = `va-compute`'s `app_db.<app>` (the instance that app's services use as applied; the plan REFUSES unless it is that app's own instance, `va-data`'s `product_db.<app>`; output `homes` shows it); PGDATABASE/PGUSER = the app's database + ONE role (`var.apps`), `PGPASSWORD` = that app's password secret (an ECS secret), `PGSSLMODE=require` |
| `aws_iam_role.exec` | `/gkoi/gkoi-prod2-exec-ops-psql-use1` (IAM is global, hence the suffix): pull the mirror, write the log group, read the FOUR app password secrets (ARNs from `va-compute`'s `secrets_to_fill`; stats' from `va-secrets`' `secret_arns`). **No task role** — the container has no AWS credentials. Never the RDS master. |
| `aws_cloudwatch_log_group.psql` | `/gkoi/prod2/ecs/ops-psql`, 1 day (it holds query RESULTS, base64; the tool reads them within seconds) |
| `aws_ssm_parameter.run_config` | `/gkoi/prod2/ops/psql-run-config` — no secret in it. `networks.<app>` = `va-compute`'s `run_task_network_by_app.<app>` (the subnets + [shared tasks SG, that app's product SG]; SPEC-PROD-NO-CROSSOVER-V1 B5a), so each app's task can reach its OWN instance |

**stats** has its own stack, so its values come from elsewhere: host, port, database and role from the applied stats app's
`STATS_DATABASE_URL` (`va-stats`' output `app_env`; the plan refuses unless the host is `va-data`'s `product_db.stats`); the
password secret `gkoi/prod2/stats/DB_PASSWORD`; the network = the home private subnets (`va-network`) + the stats app's own
group `gkoi-prod2-stats-app` ONLY, looked up by name. That group already reaches the stats database, so this stack adds no rule.

Inside the task (`scripts/psql.sh`): the SQL's sha256 is checked, then `psql -X -q -t -A -1 -v ON_ERROR_STOP=1` — ONE
transaction, stopped + rolled back at the first error; `default_transaction_read_only=on` unless `WRITE=1` (a
seatbelt, not a fence: the app role OWNS its database, so the task can do whatever the service can — a
"SELECT/INSERT/DELETE only" rule would need a separate grant-limited DB role, created as the master; not done here);
`statement_timeout` 120 s, `lock_timeout` 10 s, a 300 s wall clock (busybox `timeout`), so a task always stops by
itself. The SQL text is never logged (its size is). Exit = psql's code; 64 bad input.

Why this path (2026-11-11), not ECS Exec into the cms container or an SSM port-forward through a box: both of those
need the Session Manager plugin and an interactive websocket session, which `gkoi-aws` (the AWS CLI in a plain
container) cannot run, and Exec would put ops SQL inside the one live CMS task with its full environment. RunTask +
logs are plain API calls, and the task holds only one password.
Cost: ~30–90 s per call (a Fargate start), cents per month.

## Apply order

Live since 2026-12-23; not part of a normal release. After `va-network`, `va-secrets`, `va-data`, `va-compute` and `va-stats` (it reads their
states; `gkoi/ci-postgres:16.15-alpine` must be in the us-east-1 registry):

1. `tools/gkoi-infra-run va-ops plan`, read it, then `tools/gkoi-infra-run va-ops apply`.
2. The caller, the role `gkoi-orchestrator`, needs `iam/gkoi-orchestrator-va.json` (`iam/README.md`; the operator puts it on).
3. From the dev box: `scripts/session-tools/prod-psql.sh cms -c 'select 1'` → `1`; then a read the tools rely on
   (`prod-psql.sh fm -c 'select count(*) from assets'`).
