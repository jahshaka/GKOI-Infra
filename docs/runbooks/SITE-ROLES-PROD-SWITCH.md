# The website's PROD split into three ECS services — the staged switch

GKOIBuilder_AI `docs/specs/SPEC-SITE-ROLES-V1.md` §6, amended §12 (operator 2026-12-18: "ship with the three servers 1 1 1
… a front-end update won't take the API down"). The site runs as THREE services from ONE image:

| Service | `SERVER_ROLE` | Task | Containers | Target group | Serves |
|---|---|---|---|---|---|
| `cms` | `all` until step D, then `frontend` | 1 vCPU / 2 GB until step D, then 2 vCPU / 4 GB | cache-init, server, nginx | `gkoi-p2-cms-8080` | pages, admin, the page JSON (`/api/v1/<op>`, `/admin/api*`, `/streams/*` …), `/assets`, `/content`, everything not listed below |
| `cms-api` | `api` | 2 vCPU / 4 GB | cache-init, server, nginx | `gkoi-p2-cms-api-8080` | the app, the game, the build tools, the webhooks, `/events`, `/chat/events`, `/streaming/**` — the site's generated list (`envs/prod2/edge-alb/site-roles/service-paths.json`) |
| `cms-worker` | `worker` | 2 vCPU / 4 GB | server | none | `/health` only; holds the timers lock (37 timers, the engine push, the file-server feed, backfills, sweeps) |

Code: `envs/prod2/compute/cms-roles.tf` (the two new services, the role containers), `envs/prod2/edge-alb/site-roles.tf`
(the api target group, the private door, the generated path rules), `tools/site-roles-door-check`,
`tools/site-roles-paths-check`, `tools/gkoi-release --only`, `tools/lib/site-roles.sh`. Offline tests:
`envs/prod2/{compute,edge-alb,observability}/tests/site-roles.tftest.hcl`, `tools/tests/site-roles/run.sh`.

**The rule of the house: forward only.** Each step below has a one-apply undo, used ONLY if the platform breaks, on the
operator's word. Each apply needs the operator's go. Steps A–C change nothing a visitor or an app can notice; step D is
the only one that changes the running `cms` task.

## What a plan shows, and what it must not show

`tools/gkoi-infra-run <stack> plan` (committed HEAD) — read the `== plan summary` line and every `#` resource line. A
plan that touches anything not listed for its step is NOT applied: stop and find out why.

## 0. Before step A (all must hold)

1. **The site release on PROD is the staged code, one process (`all`)** — spec §6 (1): aisolver-www stage 2 or later
   (b21680fc + the performance commit c00325e5 — the api role's boot warm-up, `lib/jit-warmup.ts`, and the 4 GiB finding),
   released as usual (`gkoi-tag`, `gkoi-release aisolver-www <tag>`, migrate, compute apply). Proof that it is live:
   `curl -sI https://www.gkoi.com/health | grep -i '^x-gkoi-role'` → `x-gkoi-role: all` (the 016f1728 build on
   2026-12-18 sends no such header — the door check needs it).
2. **The vendored path list is that release's:** `tools/site-roles-paths-check check <the released commit>` → `OK`.
   Otherwise `tools/site-roles-paths-check update <commit>`, commit, and continue.
3. **The release file names every role on that release:** `jq '.roles | map_values(.tag)'
   envs/prod2/releases/aisolver-www.json` → the same tag three times (a full `gkoi-release` writes it so).
4. The operator attaches `iam/gkoi-orchestrator-site-roles-door.json` (iam/README.md).
5. DEV's stage 3 proof is green (spec §5; §12 condition 1).

## STEP A — the new services exist; no traffic moves (four applies, all ADD-ONLY)

The running `cms` stays exactly as it is: `SERVER_ROLE` unset (= `all`), the leader, 1 vCPU / 2 GB, every path.

**Two questions answered from the site's code (aisolver-www b21680fc):**
- *(i) May a `worker` run beside an `all` process that holds the timers lock?* Yes. `lib/server-role.ts` `mayLead`: only
  `worker` / `all` try the lock; `lib/timer-singleton.ts` + `@cms/kernel` `holdSingletonLock`: the lock is tried at
  once and every 2 s (`SINGLETON_LOCK_POLL_MS`), never blocking; NOTHING is armed until it is taken. So the new worker
  boots, migrates (nothing pending — the migrator lock), runs its boot work and then idles as a standby while `cms`
  leads. Its boot work (backfills, seeds, repairs, sweeps — `runsBootWork`) runs beside the leader exactly as a new
  task's boot does during every rolling deploy today (two `all` tasks overlap for minutes then), so it is not new.
- *(ii) May an `api` process run beside `all`?* Yes: `timerLockPlan` gives it `off` (it never opens the lock's
  connection), it serves only its own routes (`serves`), and everything it shares with `all` goes through the database
  and the cache / NOTIFY buses (stage 0, F1–F9). Until step C only the door reaches it.

**A1 — edge-alb: the api target group + the EMPTY door secret.** This commit's defaults
(`services["cms-api"]`, `site_roles_door = false`, `site_roles_api_paths = false`).
```
tools/gkoi-infra-run edge-alb plan
#   must show exactly: + aws_lb_target_group.svc["cms-api"] (gkoi-p2-cms-api-8080), + aws_secretsmanager_secret.site_roles_door[0],
#   + terraform_data.site_roles;  == plan summary: 3 to create, 0 to update, 0 to replace, 0 to delete
#   (measured 2026-12-18 from the worktree: exactly this.)
tools/gkoi-infra-run edge-alb apply
tools/gkoi-infra-run observability plan    # + the cms-api unhealthy alarm, + gkoi-prod2-cms-worker-not-running, ~ the dashboard (one widget appended)
tools/gkoi-infra-run observability apply
```
Verify: `gkoi-aws elbv2 describe-target-groups --names gkoi-p2-cms-api-8080` (exists, no targets); the listener still has
its 30 rules (`describe-rules`). Undo: none needed (an unused target group and an empty secret).

**A2 — fill the door secret** (never printed; refuses to overwrite a value):
```
tools/site-roles-door-check put-secret      # → "… holds 48 characters of [A-Za-z0-9_-]"
```

**A3 — edge-alb: the private door (rule 140).** Commit `site_roles_door = true` (edge-alb/variables.tf).
```
tools/gkoi-infra-run edge-alb plan
#   must show: + aws_lb_listener_rule.site_roles_door[0] (priority 140: hosts www + origin-www, X-Gkoi-Roles-Door = (sensitive)
#   → cms-api); 1 to create, 0 to update. The value is (sensitive) in the plan; it lands in edge-alb's encrypted state.
tools/gkoi-infra-run edge-alb apply
```
Verify: `describe-rules` shows 140 (31 rules). A request with the header now gets the ALB's 503 (no target yet) — harmless.
Undo: `site_roles_door = false`, `apply --allow-destroy` (1 rule deleted).

**A4 — compute: the two services.** Commit `cms_split = true` (compute/variables.tf). The preflight refuses it unless
edge-alb has the target group AND a rule to it (A1 + A3): ECS cannot register a service in a target group no rule uses.
```
tools/gkoi-infra-run compute plan
#   must show ONLY module.cms_api[0] and module.cms_worker[0]: 2 task definitions (gkoi-prod2-cms-api, gkoi-prod2-cms-worker),
#   2 services, 2 autoscaling targets, 2 CPU policies — 8 to create, 0 to update, 0 to replace, 0 to delete.
#   NOTHING under module.cms (the offline test step_a_adds_two_services_cms_untouched holds cms's container JSON
#   byte-for-byte; the 2026-12-18 plan of this tree against PROD state showed 0 changes with cms_split off).
tools/gkoi-infra-run compute apply           # waits until both services are steady (cms_roll_order_wait)
```
Verify:
```
gkoi-aws ecs describe-services --cluster gkoi-prod2 --services cms-api cms-worker \
  --query 'services[].{s:serviceName,run:runningCount,want:desiredCount,dep:deployments[0].rolloutState}'
gkoi-aws elbv2 describe-target-health --target-group-arn <gkoi-p2-cms-api-8080 arn>     # one healthy target
curl -s https://www.gkoi.com/health | jq '{role, timerLockHeld}'                        # {"role":"all","timerLockHeld":true}: cms still leads
# the worker's log: no "timers armed" line yet (it waits for the lock):
#   Logs Insights, /gkoi/prod2/ecs/cms-server, filter @logStream like 'cms-worker/' | filter @message like /timers/
```
Undo: `cms_split = false`, `compute apply --allow-destroy` (the two services go; `cms` untouched).

## STEP B — the door check (prove the API service on PROD; reads only)

```
tools/site-roles-door-check door --from-secret     # or GKOI_ROLES_DOOR=… exported
```
Straight to the ALB (`--resolve www.gkoi.com:443:<origin-www's address>`; never through CloudFront, whose cache would
answer instead). Every line must PASS: `/health` and `/api/v1/readyz` answered with `x-gkoi-role: api` (the api task,
reaching the database); `/api/v1/app/me` 401; `/api/v1/labs/regions` 200; `/.well-known/labs-jwks.json` with `"keys"`;
`/api/v1/app-updates/tool/info` 200; an update check without a key 401; the two commerce webhooks unsigned 401 / 503;
`/events` opened by the api role; a page (`/`) answered with the api role's role-miss 404 (`x-gkoi-role-miss: api`).
No stream, no write. The apps and the game are not involved: the door exists only on the ALB, and they keep using
`www.gkoi.com` (no app or game address changes, spec header). Their own checks come after step C.

Fail → undo A4 then A3 (delete the new services + the rule): nothing else changed.

## STEP C — the switch: the api paths move to cms-api (`cms` still `all`)

Commit `site_roles_api_paths = true` (edge-alb/variables.tf). Zero-risk order: `cms` is still `all`, so anything that
still lands on it (an open connection, a cached path) is answered as before.
```
tools/gkoi-infra-run edge-alb plan
#   site-origin lock OFF (PROD on 2026-12-18) — must show: + site_roles_frontend["150"] (/api/v1/labs/fights → cms),
#   + site_roles_api["160"…"166"] (3 paths each → cms-api), ~ cms_cdn_media["/api/v1/characters/0x* GET"] (190: target
#   cms → cms-api, in place); 8 to create, 1 to update, 0 to replace, 0 to delete.
#   (with the lock ON: 150 + 160–179 = 21 to create; 190, 191, 228 updated in place.)
tools/gkoi-infra-run edge-alb apply
```
The rule count: 30 today + the door (31) + 8 = **39** of the ALB's 100 (lock on: 39 + 1 + 21 = 61 — `listener_rule_count`
+ the stats stack's 9). Connections already open on `cms` (WebSockets, `/events`) stay there until they reconnect;
new ones go to cms-api.

Verify (minutes, not a watch period):
```
tools/site-roles-door-check paths        # through https://www.gkoi.com: /events answered by the api role; /health by cms (role all)
gkoi-aws cloudwatch get-metric-statistics --namespace AWS/ApplicationELB --metric-name RequestCount \
  --dimensions Name=LoadBalancer,Value=<alb suffix> Name=TargetGroup,Value=<cms-api tg suffix> --statistics Sum --period 60 …
```
plus GKOI Live's quick check (link / sync / update check from one app) and one game identity from the War Room.
Undo: `site_roles_api_paths = false`, `edge-alb apply --allow-destroy` (8 deleted, 190 back to cms).

## STEP D — `cms` becomes the front end (the leader moves to the worker)

One commit, two lines (compute/variables.tf): `cms_frontend_role = "frontend"` AND `sizes.cms = { cpu = 2048, memory =
4096 }`. The preflight refuses the role without the split, without edge-alb's api paths on, with the worker parked, or
below 4096 MiB.
```
tools/gkoi-infra-run compute plan
#   must show: module.cms.aws_ecs_task_definition.this must be REPLACED (a new revision: SERVER_ROLE=frontend, 2048 / 4096,
#   memoryReservation server 512 / nginx 128) and module.cms.aws_ecs_service.this updated in place (the new revision);
#   1 to replace, 1 to update, nothing else.
tools/gkoi-infra-run compute apply --allow-destroy --yes     # a replaced task definition needs --allow-destroy, as every release
```
ECS rolls `cms` (surge 100 / 200): the new front-end task starts, turns healthy in `gkoi-p2-cms-8080`, the old `all` task
is deregistered (30 s), gets SIGTERM, drains (8 s budget; the timers' runs in flight ≤ 6 s) and closes the lock's
connection. **The timers' gap:** the worker polls every 2 s, so it takes the lock ≤ 2 s after that close, reloads the
caches and arms (`lib/timer-singleton.ts` `onAcquired`); measured on real processes 1.9 s after the old leader's SIGTERM
(aisolver-www docs/AWS-EDGE.md "ECS rolling deploys and the worker"). Total ≈ the drain (≤ 6 s) + ≤ 2 s. The engine push
and the file-server feed reconnect from the worker.

Verify:
```
curl -s https://www.gkoi.com/health | jq '{role, timerLockHeld}'     # {"role":"frontend","timerLockHeld":false}
# the worker's log (stream prefix cms-worker/): "timers armed (this process holds the timers lock)"
# Admin → System: the instances by role, the leader = the worker; no "no leader" alert
tools/site-roles-door-check paths
```
Heap check (once, read-only, ECS Exec into each web task):
```
gkoi-aws ecs execute-command --cluster gkoi-prod2 --task <id> --container server --interactive --command \
  "node -e \"const v=require('v8');console.log(v.getHeapStatistics().heap_size_limit>>20, v.getHeapSpaceStatistics().find(s=>s.space_name==='new_space').space_size>>20)\""
#   expected at 4 GiB: ≈ 2048+ MiB heap limit (DEV: the 32 MB young generation); today's 2 GB task: ≈ 1024 (16 MB)
```
Undo (the platform breaks, on his word): `cms_frontend_role = "all"` (the size may stay), `compute apply --allow-destroy`
— `cms` serves everything again and leads beside the worker (the lock decides who).

## STEP E — remove the door

Commit `site_roles_door = false`. Plan: `- aws_lb_listener_rule.site_roles_door[0]`, 0 to create, 1 to delete.
`tools/gkoi-infra-run edge-alb apply --allow-destroy --yes`. Then the operator detaches
`gkoi-orchestrator-site-roles-door`. The secret stays (unused; deleted with cms-api, or by hand). Undo: none needed.

## Afterwards: releases (spec §6 (5))

- **A full release** (anything not page-only, and EVERY migration): `gkoi-release aisolver-www <tag>` moves all three
  pins → run `gkoi-prod2-cms-migrate` (it runs the WORKER's pin) → `compute apply --allow-destroy`: `cms-worker` and
  `cms-api` roll first and the apply waits until both are steady (`cms_roll_order_wait`, module "cms" depends on them),
  then the front end rolls. A `-- update: stop` migration: the C17 runbook (maintenance `all` stops every role).
- **A PAGE-ONLY release:** `gkoi-release aisolver-www <tag> --only frontend` — refused (before anything is built) when the
  diff from the api's and the worker's pinned commits holds a migration, an `infra/roles/` change, or any file outside
  `tools/lib/site-page-only-paths.txt` (the theme, the page views, the admin SPA, docs, tests). Only the front end's pin
  moves; `compute plan` then shows only module.cms replaced + updated. A front-end update never takes the API down.
- `--only api` / `--only worker`: the same migration and `infra/roles/` refusals; no allow-list (the spec defines only
  page-only — use them for a fix that only that role runs, on the orchestrator's judgement).
- **When the site's api paths change** (a release whose `infra/roles/service-paths.json` differs —
  `tools/site-roles-paths-check check <commit>` exits 1): release all three, then at once `site-roles-paths-check update
  <commit>`, commit, `edge-alb plan` (the generated rules change in place / are added) and apply. A path that MOVES between
  roles is served by both for one release (the site's R4 alias pattern) so the order cannot 404 it.
- **Scale one service:** `cms-api` — edge-alb `services["cms-api"].min_capacity / max_capacity`; `cms` — edge-alb
  `services["cms"]` (the README's "max 1 until C16" note); `cms-worker` — compute `worker_capacity["cms-worker"]` (max 1 by
  design: a second worker only idles as a standby; `min = max = 2` makes a warm standby). Sizes: compute `sizes`.

## Cost (estimate; us-west-2 Fargate Linux/x86 on-demand, Pricing API read 2026-12-18: $0.04048 per vCPU-hour, $0.004445 per GB-hour, effective 2026-11-01; 730 h / month)

| Shape | Tasks | Per month |
|---|---|---|
| today: `cms` 1 vCPU / 2 GB × 1 | 1 | **$36.04** |
| steps A–C (cms 1 / 2 + api 2 / 4 + worker 2 / 4) | 3 | $180.20 |
| **1 / 1 / 1 at 2 vCPU / 4 GB** (after step D) | 3 | **$216.24** |
| 2 / 2 / 1 at 2 vCPU / 4 GB | 5 | $360.40 |

One 2 vCPU / 4 GB task = 2 × 0.04048 + 4 × 0.004445 = $0.09874 / h = $72.08 / month. Not included: ALB rule evaluations
(the first 10 rules per request are free; 39 rules at today's request rate is a fraction of one LCU), the ECS-side
CloudWatch logs (the same lines, three streams instead of one), the extra EFS client I/O (none new: the same writes).
