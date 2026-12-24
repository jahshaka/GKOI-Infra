# The website's PROD split into three ECS services — the staged switch

> **Historical. Done on 2026-12-18, in us-west-2.** Since 2026-12-23 the site runs in us-east-1, and the stacks this runbook
> names were removed on 2026-12-24 (SPEC-PROD-OREGON-REMOVAL-V1; directories removed, see git). Do not run its steps or its undo as written. For what still
> applies ("Why the rollout check", "Afterwards: releases", "Alarms") read `va-compute`, `va-edge-alb`, `va-observability` for
> `compute`, `edge-alb`, `observability`. Releases: the workspace's `docs/runbooks/RELEASE.md`.
> `tools/tests/site-roles/steps.sh`, named below, still loops over the two removed stacks.

> **UNDO ORDER (only if the platform breaks, on the operator's word): D → C → A4 → A3.** Never undo C while `cms` is the
> front end (edge-alb's plan refuses it: it reads compute's `cms_roles.frontend_role`). Each undo is applied AND steady
> (`tools/site-roles-rollout-check`) before the next.

GKOIBuilder_AI `docs/specs/SPEC-SITE-ROLES-V1.md` §6, amended §12 (operator 2026-12-18: "ship with the three servers 1 1 1
… a front-end update won't take the API down"). The site runs as THREE services from ONE image:

| Service | `SERVER_ROLE` | Task | Containers | Target group | Serves |
|---|---|---|---|---|---|
| `cms` | `all` until step D, then `frontend` | 1 vCPU / 2 GB until step D, then 2 vCPU / 4 GB | cache-init, server, nginx | `gkoi-p2-cms-8080` | pages, admin, the page JSON (`/api/v1/<op>`, `/admin/api*`, `/streams/*` …), `/assets`, `/content`, everything not listed below |
| `cms-api` | `api` | 2 vCPU / 4 GB | cache-init, server, nginx | `gkoi-p2-cms-api-8080` | the app, the game, the build tools, the webhooks, `/events`, `/chat/events`, `/streaming/**` — the site's generated list (`envs/prod2/edge-alb/site-roles/service-paths.json`) |
| `cms-worker` | `worker` | 2 vCPU / 4 GB | server | none | `/health` only; holds the timers lock (the timers, the engine push, the file-server feed, backfills, sweeps) |

Code: `envs/prod2/compute/cms-roles.tf`, `envs/prod2/edge-alb/site-roles.tf`, `tools/site-roles-{door,worker,rollout,paths}-check`,
`tools/gkoi-release --only frontend`, `tools/lib/site-roles.sh`, `tools/lib/site-views-reached.py`. Offline tests:
`envs/prod2/{compute,edge-alb,observability}/tests/site-roles.tftest.hcl`, `tools/tests/site-roles/run.sh`.

**Forward only.** Each apply needs the operator's go. Steps A–C change nothing a visitor or an app can notice; step D is
the only one that changes the running `cms` task.

## The steps at a glance (counts DERIVED: the real PROD plan for A1 / observability; the others by `terraform test
-verbose` step runs that carry the state from one step to the next — see "How the counts were derived")

**HOW A STEP IS MADE (fixed 2026-12-18 after the A3 attempt): edit `envs/prod2/site-roles.json` to the step's values,
commit, `tools/gkoi-infra-run <stack> plan`, read it, `apply`.** NEVER a variable's default: the stacks read the switches
from that one file (the db-home.json pattern); the offline tests pin their own values and pass with the file at ANY step
(`tools/tests/site-roles/steps.sh` runs them once per step). The file's values per step are in the table (door / paths /
split / role / worker / cms size); an undo is the previous step's values.

| Step | `site-roles.json` → stack | `== plan summary` must be | Verify | Undo |
|---|---|---|---|---|
| 0 | — | — | §0 checks all pass | — |
| A1 ✔ applied 10:56Z | (`door false, paths false, split false, all, 1/1, 1024/2048`) → edge-alb | 3 create, 0 update, 0 replace, 0 delete | target group exists, 30 rules | not needed |
| A2 ✔ stored | — (`site-roles-door-check put-secret`) | — | 1 AWSCURRENT version, 48 characters (read through the AWS MCP if the orchestrator cannot read) | not needed |
| A3 | `door: true` → edge-alb | 1 create, 0, 0, 0 | 31 rules (140) | door false: 0, 0, 0, 1 delete |
| A4 | `split: true` → compute | 8 create, 0, 0, 0 | `rollout-check cms-worker cms-api`; `worker-check before-d` | split false: 0, 0, 0, 8 delete |
| A5 | (no change to the file) → observability | 6 create, 1 update, 0, 0 | alarms OK (none red) | not needed |
| B | — (`site-roles-door-check door --value-file F` / `--from-secret`) | — | every line PASS | A4 then A3 |
| C | `api_paths: true` → edge-alb | 8 create, 1 update, 0, 0 | `door-check paths` | paths false: 0, 1 update, 0, 8 delete (only while cms is `all`) |
| D0 | `worker: {min 2, max 2}` → compute | 0, 1 update, 0, 0 | `worker-check before-d --db` (2 workers, none leads) | 1 / 1 |
| D | `frontend_role: "frontend"`, `cms_size: {cpu 2048, memory 4096}` → compute | 0, 1 update, 1 replace, 0 | `rollout-check`; `worker-check after-d --db`; `/health` role frontend | role `all`: 0, 1 update, 1 replace, 0 |
| E | `door: false` → edge-alb; `worker: {min 1, max 1}` → compute (one commit, two plans) | edge 0, 0, 0, 1 delete; compute 0, 1 update, 0, 0 | 38 rules; `rollout-check` | not needed |

A plan that shows ANY resource not listed for its step (the resource lists below) is not applied: stop and find out why.
After EVERY compute apply run `tools/site-roles-rollout-check` (see "Why the rollout check").

## 0. Before step A (all must hold)

1. **The site release on PROD is a NEW tag on the final site commit, released as one process (`all`)** — spec §6 (1).
   That commit must contain aisolver-www **b639d2c6** (the role header of stage 2, b21680fc, + the api role's boot
   warm-up and the 4 GiB finding): check with `git -C aisolver-www merge-base --is-ancestor b639d2c6 <commit>`. The
   orchestrator names the commit; `gkoi-tag aisolver-www …` → `gkoi-release aisolver-www <new tag>` (a full release:
   `only = all`, every role pinned to the top level) → migrate → compute apply. **gkoi-2026.12.18-1 (a8a6bcf5) is NOT
   used: it does not contain b639d2c6.** Proof that it is live: `curl -sI https://www.gkoi.com/health | grep -i
   '^x-gkoi-role'` → `x-gkoi-role: all`. (Without the header, `site-roles-door-check` stops with exit 4: "this build has
   no role header: release the stage 2 code first".)
2. **The vendored path list is that release's:** `tools/site-roles-paths-check check <the released commit>` → `OK`.
   Otherwise `tools/site-roles-paths-check update <commit>`, commit, and continue.
3. **The release file is one release:** `jq -e '[.tag] + ((.roles // {}) | [.[].tag]) | unique | length == 1'
   envs/prod2/releases/aisolver-www.json` → `true`. (compute's preflight enforces THE PIN RULE — compute main.tf — on
   every plan as well: no pin may differ from the top level while `cms_split` is off.)
4. The operator attaches `iam/gkoi-orchestrator-site-roles-door.json` (iam/README.md).
5. DEV's stage 3 proof is green (spec §5; §12 condition 1).

## STEP A — the new services exist; no traffic moves

The running `cms` stays exactly as it is: `SERVER_ROLE` unset (= `all`), the leader, 1 vCPU / 2 GB, every path.

**Two questions answered from the site's code (aisolver-www b21680fc):**
- *(i) May a `worker` run beside an `all` process that holds the timers lock?* Yes. `lib/server-role.ts` `mayLead`: only
  `worker` / `all` try the lock; `lib/timer-singleton.ts` + `@cms/kernel` `holdSingletonLock`: tried at once and every
  2 s (`SINGLETON_LOCK_POLL_MS`), never blocking; NOTHING is armed until it is taken. The new worker boots, migrates
  (nothing pending), runs its boot work and idles as a standby while `cms` leads. Its boot work (`runsBootWork`) runs
  beside the leader exactly as a new task's boot does during every rolling deploy today.
- *(ii) May an `api` process run beside `all`?* Yes: `timerLockPlan` gives it `off` (it never opens the lock's
  connection); it serves only its own routes; everything it shares goes through the database and the buses (stage 0).

**A1 — edge-alb: the api target group + the EMPTY door secret** (the file at its A1 values). DONE 2026-12-18 10:56Z.
```
tools/gkoi-infra-run edge-alb plan
#   + aws_lb_target_group.svc["cms-api"]  + aws_secretsmanager_secret.site_roles_door[0]  + terraform_data.site_roles
#   == plan summary: 3 to create, 0 to update, 0 to replace, 0 to delete      (the real plan of this tree, 2026-12-18)
tools/gkoi-infra-run edge-alb apply
```
Verify: `gkoi-aws elbv2 describe-target-groups --names gkoi-p2-cms-api-8080` (no targets); the listener has 30 rules.

**A2 — fill the door secret** (never printed; refuses to overwrite — it asks describe-secret whether a version exists):
`tools/site-roles-door-check put-secret`. An identity that may store but not read (no
`iam/gkoi-orchestrator-site-roles-door.json`) gets exit 0 and "stored; read-back not permitted for this identity": confirm
one AWSCURRENT version of 48 characters with an identity that can read (the AWS MCP). DONE 2026-12-18 (48 characters).
**Who reads it at plan time:** the runner (CodeBuild `gkoi-infra-runner`, role `/gkoi/gkoi-infra-apply`: PowerUserAccess,
no Deny, the secret has no resource policy and the AWS-managed key — checked 2026-12-18), as it already reads
`gkoi/edge/live-origin` on every edge-alb plan. No IAM change is needed for A3.

**A3 — edge-alb: the private door (rule 140).** `envs/prod2/site-roles.json`: `"door": true`; commit; plan; apply.
```
#   + aws_lb_listener_rule.site_roles_door[0]   (140: hosts www + origin-www, X-Gkoi-Roles-Door = (sensitive) → cms-api)
#   == plan summary: 1 to create, 0 to update, 0 to replace, 0 to delete
```
Undo: `site-roles.json` `"door": false`, commit, `apply --allow-destroy` → 1 to delete.

**A4 — compute: the two services.** `site-roles.json`: `"split": true`; commit; plan; apply. The preflight refuses it unless edge-alb has the target
group AND a rule to it (A1 + A3).
```
#   + module.cms_api[0]: aws_ecs_task_definition.this, aws_ecs_service.this, aws_appautoscaling_target.this, aws_appautoscaling_policy.cpu
#   + module.cms_worker[0]: the same four
#   == plan summary: 8 to create, 0 to update, 0 to replace, 0 to delete      NOTHING under module.cms or the migrator
tools/gkoi-infra-run compute apply
tools/site-roles-rollout-check cms-worker cms-api        # MUST pass (see "Why the rollout check")
tools/site-roles-worker-check before-d                   # the worker is up, healthy, booted as worker, has NOT armed the timers
curl -s https://www.gkoi.com/health | jq '{role, timerLockHeld}'   # {"role":"all","timerLockHeld":true}: cms still leads
```
Undo: `"split": false`, commit, `compute apply --allow-destroy` → 8 to delete (`cms` untouched).

**A5 — observability** (this commit; AFTER A4 — before it, cms-api's no-healthy-target alarm, missing data = breaching,
would be red):
```
#   + site_worker_running (cms-worker running < 1)  + tg_unhealthy["cms-api"]
#   + site_no_healthy_target["cms"], ["cms-api"]  + site_target_5xx["cms"], ["cms-api"]   ~ aws_cloudwatch_dashboard.prod2
#   == plan summary: 6 to create, 1 to update, 0 to replace, 0 to delete     (today, before A1: 3 create, 1 update — cms only)
```

## STEP B — the door check (prove the API service on PROD; reads only)

`tools/site-roles-door-check door --value-file <0600 file>` (or `GKOI_ROLES_DOOR` in the environment, or
`--from-secret` with an identity that may read it; never printed) — straight to the ALB (`--resolve www.gkoi.com:443:<origin-www's
address>`, never through CloudFront's cache). It first checks that the answering build sends `x-gkoi-role` (exit 4
otherwise). Every line must PASS: `/health`, `/api/v1/readyz` from `x-gkoi-role: api`; `/api/v1/app/me` 401; labs regions
200; jwks with `"keys"`; `/api/v1/app-updates/tool/info` 200; an update check without a key 401; both commerce webhooks
unsigned 401 / 503; `/events` opened by the api role; a page (`/`) = the api role's role-miss 404. No stream, no write.
Fail → undo A4 then A3: nothing else changed.

## STEP C — the switch: the api paths move to cms-api (`cms` still `all`)

`site-roles.json`: `"api_paths": true`; commit; plan; apply. Zero-risk order: `cms` is still `all` and answers anything still sent to it.
```
#   + site_roles_frontend["150"] (/api/v1/labs/fights → cms)   + site_roles_api["160"] … ["166"] (3 paths each → cms-api)
#   ~ cms_cdn_media["/api/v1/characters/0x* GET"] (190: cms → cms-api, in place)
#   == plan summary: 8 to create, 1 to update, 0 to replace, 0 to delete      (site-origin lock OFF, PROD 2026-12-18)
```
Rules: 31 → 39 of the ALB's 100. Open connections on `cms` (WebSockets, `/events`) stay until they reconnect.
Verify: `tools/site-roles-door-check paths` (`/events` from the api role, `/health` from `all`, the front-end exception
`/api/v1/labs/fights` WITHOUT `x-gkoi-role-miss`), GKOI Live's quick check (link / sync / update check), one War Room
game identity. Undo (ONLY while `cms` is `all`): `"api_paths": false` (edge-alb REFUSES it while compute runs cms as the front end) → 0 create, 1 update, 0, 8 delete.

## BEFORE D — the worker must be alive and waiting (D0)

`site-roles.json`: `"worker": { "min": 2, "max": 2 }`; commit; plan; apply — a WARM STANDBY for the hand-over
(if one worker task dies just as it takes the lock, the other takes it 2 s later). Plan: `~
module.cms_worker[0].aws_appautoscaling_target.this` (min / max 2) — 0 create, 1 update, 0, 0. Apply; Application Auto
Scaling raises the service to its new minimum (2 tasks; not verified on this account — the check below proves it).
```
tools/site-roles-worker-check before-d --db
#   PASS service cms-worker: 1 deployment(s), rollout COMPLETED, running 2 / desired 2
#   PASS task …: RUNNING, task health HEALTHY, container server HEALTHY        (× 2)
#   PASS the log: … worker boot line(s) 'routers mounted for this role' ("role":"worker")
#   PASS the log: no worker has armed the timers (cms, still all, leads; the worker waits)
#   PASS cms_instances: a live worker row, not the leader; a live all row that leads
```
Any FAIL = no step D. Cost of the standby: one more 2 vCPU / 4 GB task = $0.0987 / hour (about $0.10 per hour that
D0 → E takes).

## STEP D — `cms` becomes the front end (the leader moves to the worker)

`site-roles.json`, one commit, two values: `"frontend_role": "frontend"` AND `"cms_size": { "cpu": 2048, "memory": 4096 }`. The preflight
refuses the role without the split, without edge-alb's api paths on, with the worker parked, or below 4096 MiB.
```
#   -/+ module.cms.aws_ecs_task_definition.this (a new revision: SERVER_ROLE=frontend, 2048 / 4096, reservations 512 / 128)
#   ~ module.cms.aws_ecs_service.this (the new revision)
#   == plan summary: 0 to create, 1 to update, 1 to replace, 0 to delete
tools/gkoi-infra-run compute apply --allow-destroy --yes     # a replaced task definition needs it, as every release
tools/site-roles-rollout-check cms
```
ECS rolls `cms` (surge 100 / 200): the new front-end task turns healthy, the old `all` task is deregistered (30 s), gets
SIGTERM, drains (8 s; the timers' runs in flight ≤ 6 s) and closes the lock's connection. **The timers' gap:** a worker
polls every 2 s, takes the lock ≤ 2 s after that close, reloads and arms (measured 1.9 s on real processes, aisolver-www
docs/AWS-EDGE.md). Total ≈ the drain + ≤ 2 s; the engine push and the file-server feed reconnect from the worker.
Verify:
```
curl -s https://www.gkoi.com/health | jq '{role, timerLockHeld}'     # {"role":"frontend","timerLockHeld":false}
tools/site-roles-worker-check after-d --db                           # exactly one worker armed the timers and leads
tools/site-roles-door-check paths
```
Heap check (once, read-only, ECS Exec into each web task):
`node -e "const v=require('v8');console.log(v.getHeapStatistics().heap_size_limit>>20, v.getHeapSpaceStatistics().find(s=>s.space_name==='new_space').space_size>>20)"`
— expected at 4 GiB ≈ 2048+ MiB heap limit (DEV: the 32 MB young generation); today's 2 GB task ≈ 1024 (16 MB).
Undo: `"frontend_role": "all"` (the size may stay), commit, compute plan + apply --allow-destroy → 0 create, 1 update, 1 replace, 0 delete; then rollout-check.

## STEP E — remove the door; the worker back to one

`site-roles.json`, one commit: `"door": false` and `"worker": { "min": 1, "max": 1 }`; then edge-alb plan + apply and
compute plan + apply.
edge-alb: `- aws_lb_listener_rule.site_roles_door[0]` → 0, 0, 0, 1 delete (`apply --allow-destroy --yes`; 38 rules).
compute: `~ module.cms_worker[0].aws_appautoscaling_target.this` → 0, 1 update, 0, 0; rollout-check. The operator
detaches `gkoi-orchestrator-site-roles-door`. The secret stays (unused).

## Database connections (M3)

Per process (aisolver-www docs/AWS-EDGE.md "Database connections": the pool + the dedicated LISTEN / lock connections):
front end `DB_POOL_SIZE` 10 + 6 = 16 · api 12 + 6 = 18 (12, not DEV's 8: the api role runs the browser go-lives,
`goLiveSlotsFor(pool) = floor(pool / 3)` → 4 slots; 8 would give 2, fewer than the one process's 3) · worker 8 + 3 = 11 ·
the migrator ≈ 12 (one-off).

| Moment | Connections |
|---|---|
| today (one `all` task) | ≈ 16 (observed 7-day peak 32, deploy overlaps included) |
| 1 / 1 / 1 steady | 45 |
| D0 → E (two workers) | 56; during D's roll (+ the new front end) 72 |
| a full release: worker + api roll together | 45 + 11 + 18 = 74; then the front end's roll 61 |
| the migrator, before the roll | 45 + 12 = 57 |

The cms database `gkoi-prod2-pg-cms` (db.t4g.small, 2 GiB, Multi-AZ; parameter group `gkoi-prod2-pg16-cms`):
`max_connections = LEAST({DBInstanceClassMemory/9531392}, 5000)` (read 2026-12-18, Source system) → at most
2 147 483 648 / 9 531 392 = 225, and less in fact (DBInstanceClassMemory is the class memory minus what RDS reserves; the
actual value was NOT read — `SHOW max_connections` through prod-psql would), minus 3 superuser-reserved. Peak 74 + the
ops tools ≈ 1/3 of it.

## Why the rollout check (after EVERY compute apply)

`wait_for_steady_state` does not catch a circuit-breaker rollback: hashicorp/aws v5.100.0 (this repo's lock file),
`internal/service/ecs/service.go` `statusServiceWaitForStable` calls a service stable when it has exactly ONE deployment
and `runningCount == desiredCount` — no `rolloutState` check. After a rollback ECS is left with one deployment (the OLD
revision) at its desired count, so the apply reports success, and with `cms_roll_order_wait` the front end then rolls
too. `tools/site-roles-rollout-check` compares each service's deployment and running tasks with the family's newest
registered revision (a replaced revision is INACTIVE) and fails on a rollback. On a FAIL after a release: the services
that did not roll run the previous code; fix forward (the cause is in the rolled-back service's events / log).

## Afterwards: releases (spec §6 (5))

There are two release types and no other:
- **A full release** (anything not page-only; EVERY migration): `gkoi-release aisolver-www <tag>` → `only = all`, all
  three pins = the new build → run `gkoi-prod2-cms-migrate` (the worker's pin = the top level) → `compute apply
  --allow-destroy`: `cms-worker` and `cms-api` roll first, the apply waits until both are steady, then the front end →
  `tools/site-roles-rollout-check`. (A release also updates `terraform_data.preflight` — its input is the image map.)
- **A PAGE-ONLY release:** `gkoi-release aisolver-www <tag> --only frontend` → `only = frontend`, only the front end's pin
  moves; the api and the worker keep theirs. **Page-only means**, against the code the api and the worker run: no
  migration, nothing under `infra/roles/`, and every changed file is in the theme package (`packages/theme-aisolver/`),
  the admin SPA (`apps/admin/`), `docs/`, a `.md`, `tests/`, OR a file under `apps/server/src/views/` that NO api / worker
  code reaches (computed at the new commit by `tools/lib/site-views-reached.py`: entries `apps/server/src/lib/`,
  `apps/server/src/wire/` and every `routes/` file naming an api path; imports followed transitively, never into a
  front-end router). On 2026-12-18 that rule leaves 47 of the 76 views page-only. The tool refuses anything else before
  building. `compute plan` then shows only module.cms (task definition replaced + service updated).
- **When the site's api paths change** (`tools/site-roles-paths-check check <commit>` exits 1): a full release, then at
  once `site-roles-paths-check update <commit>`, commit, `edge-alb plan` + apply. A path that MOVES between roles is served
  by both for one release (the site's R4 alias pattern).
- **Scale one service:** `cms-api` — edge-alb `services["cms-api"]` min / max; `cms` — edge-alb `services["cms"]`;
  `cms-worker` — compute `worker_capacity["cms-worker"]` (max 1 by design; 2 / 2 = a warm standby). Sizes: compute `sizes`.

## Alarms

SNS `gkoi-ops-alerts` (observability): per target group unhealthy hosts (existing), `gkoi-prod2-{cms,cms-api}-no-healthy-
target` (HealthyHostCount < 1, missing = breaching), `gkoi-prod2-{cms,cms-api}-target-5xx`, `gkoi-prod2-cms-worker-not-
running`. NOT observable from AWS: the worker runs but nobody holds the lock, or the leader is wedged — the site raises
that itself from every process (`lib/leader-watch.ts`: `no_leader` > 60 s, `leader_stalled` > 90 s) as its standing
`site.health_alert` on the notifications page's Admin tab and red on Admin → Servers; it does not reach SNS.

## How the counts were derived

A1: the real `gkoi-infra-run edge-alb plan` of this tree against PROD state. Observability before A1: the real plan
(3 create, 1 update); after A1 the three cms-api alarms are added (6 / 1). A3, C, E, the undo of C, A4, D0, E (compute)
and the undos: `terraform test -verbose` over runs that APPLY each step against the mock provider and PLAN the next from
that state (edge-alb: `plan_a3` 1 add · `plan_c` 8 add 1 change · `plan_e` 1 destroy · undo C 1 change 8 destroy; compute:
`plan_a4` 8 add · D0 / E the autoscaling target 1 change · undo A4 8 destroy). The mock shows a task definition change as
"updated in-place"; the real provider REPLACES a task definition (`container_definitions` forces a new revision) and then
updates the service that points at it — hence D = 1 replace + 1 update.

## Cost (estimate; us-west-2 Fargate Linux/x86 on-demand, Pricing API read 2026-12-18: $0.04048 per vCPU-hour, $0.004445 per GB-hour, effective 2026-11-01; 730 h / month)

| Shape | Tasks | Per month |
|---|---|---|
| today: `cms` 1 vCPU / 2 GB × 1 | 1 | **$36.04** |
| steps A–C (cms 1 / 2 + api 2 / 4 + worker 2 / 4) | 3 | $180.20 |
| **1 / 1 / 1 at 2 vCPU / 4 GB** (after step E) | 3 | **$216.24** |
| 2 / 2 / 1 at 2 vCPU / 4 GB | 5 | $360.40 |

One 2 vCPU / 4 GB task = $0.09874 / h = $72.08 / month (the D0 → E standby: ≈ $0.10 per hour). Not included: ALB rule
evaluations (first 10 rules per request free; 39 rules at today's rate is a fraction of an LCU), the same log lines in
three streams.
