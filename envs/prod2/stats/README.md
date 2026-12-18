# `envs/prod2/stats` — the statistics system on prod 2: stats.gkoi.com

GKOIBuilder_AI `docs/specs/SPEC-STATS-ON-AWS-V1.md` (§0 AMENDMENT). The kit: `GKOI_Analytics` tag **`stats-0.5.0-app-0.4.0`** (= commit
9f6179c; `deploy/DEPLOY.md` §2, §2b, §4b, §6, A1–A5): **statd 0.5.0** (the receiver: checks, buffers on disk, forwards)
and the **stats app 0.4.0** (the database writer + the admin pages; 0.4.0 = 0.3.0 + migration 006, the same settings). A STAND-ALONE stack that only ADDS — no shared stack is
re-applied.

```
 browsers (labs / www game page)  POST, OPTIONS /v1/collect ─────┐
 matchd (each game region)        POST /v1/events/<region>/<id> ─┤ https://stats.gkoi.com  (CloudFront, https-only,
 GKOI Live installs               POST /v1/sources/gkoi-live/events┤   no redirects, nothing cached)
 monitoring / the proof           GET /healthz ────────────────────┘
                                         │  Host stats-origin.gkoi.com + X-Origin-Verify: <secret>
                                         ▼
                public ALB gkoi-prod2-alb :443, rules 500–509 ──▶ statd :8997 (collect, events, /healthz) ┐ ONE Fargate task,
                                                                ──▶ statd :8998 (GKOI Live only)            ┘ buffer on its own EFS
 admins ── https://stats-admin.gkoi.com (straight to the ALB) ──▶ stats-app :8860 (/, /assets/*, /v1/auth|game|gkoi-live/*)
                                                                          ▲
 statd ── forward (Bearer forward key) ── internal ALB gkoi-prod2-engine-internal :8860 (/v1/ingest + /healthz only)
                                                                          │
                                                       RDS gkoi-prod2-pg-stats (its own): database `stats`, role `stats_app`
```

`/v1/ingest` is NEVER public: rule 500 answers it 404 on both ALB hosts before anything else, and CloudFront has no
behaviour for it (its default behaviour sends GET/HEAD to the origin, whose rule 505 answers 404).

## What the stack creates (and what it touches that others own)

| Piece | What |
|---|---|
| ECR (`main.tf`, the only thing at `stage = "repos"`) | `gkoi/statd`, `gkoi/stats-app`: immutable tags, scan on push, keep 20. The images run `@sha256:` digests (`data "aws_ecr_image"` resolves `statd_image_tag` 0.5.0 / `stats_app_image_tag` 0.4.0 at plan). No file in `envs/prod2/releases/` (compute reads every json there). |
| EFS `gkoi-prod2-stats` | encrypted, elastic throughput, backups OFF (the buffer is transient), TLS-only policy; mount targets in the two private subnets; access point `/statd` uid/gid 1000, mode 0700; SG `gkoi-prod2-stats-efs` (NFS from statd only) |
| SGs | `gkoi-prod2-statd` (8997/8998 from the public ALB; out: 8860 to the internal ALB, NFS, 443), `gkoi-prod2-stats-app` (8860 from both ALBs; out: 5432 to RDS, 443), `gkoi-prod2-stats-db-bootstrap` (out: 5432, 443; no ingress) — NOT the shared `ecs-tasks` group |
| Secrets `gkoi/prod2/stats/*` | created EMPTY (below) |
| `statd` service | 0.25 vCPU / 0.5 GB, deployment **min 0 % / max 100 %** (a second statd on the same buffer refuses to start), `config-init` (the statd image as root) writes `statd.json` + the key files 0600 uid 1000 into a scratch volume statd mounts read-only at `/etc/statd`; the EFS buffer at `/var/lib/statd`; read-only root; no ECS Exec; target groups `gkoi-p2-statd-8997` + `gkoi-p2-statd-live-8998` |
| `stats-app` service | 0.25 vCPU / 0.5 GB, surge 100/200; `secrets-init` (the app image as root) writes `/run/stats/{forward_key,db_password}` 0600 uid 1000 and opens the scratch `/tmp`; read-only root; no ECS Exec; target groups `gkoi-p2-stats-app-int` (internal, statd's forward) + `gkoi-p2-stats-app-8860` (the admin host) |
| `gkoi-prod2-stats-db-bootstrap` | the one-off task (`scripts/db-bootstrap.sh`), its run config `/gkoi/prod2/stats/db-bootstrap-run-config` (SSM) |
| Roles `/gkoi/` | `gkoi-prod2-exec-{statd,stats-app,stats-db-bootstrap}` (pull own image, own log group, own secrets), `gkoi-prod2-task-statd` (EFS through the access point). The app and the bootstrap have NO task role. |
| Logs (30 days) | `/gkoi/prod2/ecs/{statd,stats-app,stats-db-bootstrap}` (streams `config-init/…`, `statd/…`, `secrets-init/…`, `stats-app/…`, `bootstrap/…`) |
| CloudFront | `stats.gkoi.com` (cert in us-east-1), one origin `stats-origin.gkoi.com` https-only + `X-Origin-Verify`; behaviours `/v1/collect`, `/v1/events/*`, `/v1/sources/gkoi-live/events` (all methods) and `/healthz` (GET + HEAD: CloudFront's smallest method set; the ALB forwards only GET), each with Managed-CachingDisabled + the MANAGED origin request policy **AllViewerExceptHostHeader** (`b689b0a8-53d0-40ab-baf2-68738e2966ac`: every viewer header but Host — so `Authorization`, `Content-Encoding`, `Origin`, `X-Matchd-*` — plus CloudFront's viewer-location headers, which include `CloudFront-Viewer-Address` / `-Country`, the names statd.json reads; Host = the origin's name); a GET/HEAD default |
| DNS | `stats` A + AAAA → CloudFront; `stats-origin`, `stats-admin` A → the ALB (`allow_overwrite = false`: an existing record of that name STOPS the apply); the certificates' validation CNAMEs |
| **On objects other stacks own** (additive resources only; `tests/` pins the list) | public ALB SG: 3 egress rules (8997, 8998, 8860); HTTPS listener: rules 500–509 + `aws_lb_listener_certificate` (stats-origin + stats-admin); the stats own RDS instance's SG (`gkoi-prod2-pg-stats`, the data stack's): 2 ingress rules (app, bootstrap; the two on the retired shared instance's SG went with it on 2026-12-18); internal ALB: listener :8860 + its rule; internal ALB SG: ingress 8860 from statd, egress 8860 to the app |

### The rules (public HTTPS listener)

| Priority | Host | Also | Action |
|---|---|---|---|
| 500 | stats-origin, stats-admin | `/v1/ingest`, `/v1/ingest/*` | 404 |
| 501 | stats-origin | secret + `/v1/collect` + POST, OPTIONS | → statd :8997 |
| 502 | stats-origin | secret + `/v1/events/*` + POST | → statd :8997 |
| 503 | stats-origin | secret + `/v1/sources/gkoi-live/events` + POST | → statd :8998 |
| 504 | stats-origin | secret + `/healthz` + GET (statd answers HEAD 404; a HEAD gets 505's 404) | → statd :8997 (the proof + monitoring) |
| 505 | stats-origin | everything else (also: no / a wrong secret) | 404 |
| 506 | stats-admin | `/`, `/assets/*`, `/v1/auth/*` | → stats-app :8860 |
| 507 | stats-admin | `/v1/game/*`, `/v1/gkoi-live/*` | → stats-app :8860 |
| 509 | stats-admin | everything else | 404 |

**The admin host is OPEN ACCESS for now** (operator 2026-11-30: "it has username and password, that's enough; we'll
secure it later"): the app's own sign-in (`STATS_ADMIN_USER` + the initial password, replaced at the first sign-in) is
the only door. To restrict it: set `admin_source_cidrs` in `stack/alb.tf` (or make it a variable) — 506/507 gain a
`source_ip` condition and everyone else falls to 509's 404 (5 condition values per rule: room for 1 CIDR on 506, 2 on
507; more = split the paths, a precondition says so). Cloudflare Access / an IdP in front would replace that list.
The page uses hash routing (one document at `/`), so no deep path needs a rule. statd's `GET /healthz` IS public
(rule 504 + its CloudFront behaviour: `https://stats.gkoi.com/healthz` → `{"ok":true}`, for the proof and monitoring);
the app's `/healthz` / `/readyz` are not (its target groups check them directly).

### The app's settings that matter for the doors (app 0.4.0 `app/api/src/config.ts`, unchanged since 0.3.0)

- `STATS_TRUST_PROXY = <home VPC CIDR>` (10.10.0.0/16): Fastify trusts the ALB hop's `X-Forwarded-For`, so the sign-in
  limit (`STATS_LOGIN_PER_MINUTE` 5) counts the REAL client address (the right-most entry, the one the ALB added; both
  ALBs live in the VPC and the app's SG admits nothing else).
- `STATS_COOKIE_SECURE = true` (the session cookie is `Secure`, HttpOnly, SameSite=Strict).
- `STATS_DATABASE_URL = postgres://stats_app@<rds>:5432/stats?sslmode=no-verify` (no password: it comes from
  `STATS_DATABASE_PASSWORD_FILE`). `no-verify` = TLS without certificate checking, the same as every other prod service's
  `PGSSLMODE=require`: node-postgres 8.23 reads `sslmode=require` as verify-full and the image has no RDS CA bundle.

## Apply order (each step a commit + `tools/gkoi-infra-run stats plan`, read it, then `apply`)

1. **Repos.** The defaults (`stage = "repos"`, `parked = true`). Plan: **4 to create** (2 repositories, 2 lifecycle
   policies), nothing else.
2. **Build both images from GKOI_Analytics tag `stats-0.5.0-app-0.4.0` (= commit 9f6179c), push, pin by digest.** From a
   clean checkout of that tag: `docker build -f deploy/statd.Dockerfile -t <repo>/gkoi/statd:0.5.0 .` and
   `docker build -f deploy/stats-app.Dockerfile -t <repo>/gkoi/stats-app:0.4.0 .`, push both. We own the kit and build
   it ourselves: there is no SHA256SUMS step — the integrity check is the digest the plan pins (`data "aws_ecr_image"`;
   tags are immutable, so a rebuild needs a new tag).
3. **The rest.** Commit `stage = "full"` (variables.tf default). Plan: **88 to create, 0 to update, 0 to replace, 0 to
   destroy** (counted from the code: SG rules 19, secrets 9, listener rules 9 + the internal listener and its rule,
   roles + policies 8, the two services 8 (task definition, service, scaling target + policy each), CloudFront 4 (cert,
   validation record, validation, distribution; the origin request policy is AWS's managed one), EFS 6, ALB cert 5 (cert, 2 records, validation,
   listener certificate), target groups 4, SGs 4, DNS 4, log groups 3, bootstrap 2, the origin header value 1). **Any
   update or destroy of something this stack did not create = stop and read.** Both services exist at 0 tasks.
4. **Put the secrets** (below), each WITHOUT a trailing newline.
5. **Run the bootstrap** — the OPERATOR, with his own AWS user (PowerUserAccess + the /gkoi/ roles), as for the apply;
   `iam/gkoi-orchestrator-stats-bootstrap.json` is NOT attached (`iam/README.md` says why): read
   `/gkoi/prod2/stats/db-bootstrap-run-config` (or the output `db_bootstrap.run_task_request`), `ecs run-task` it,
   wait for STOPPED, `exitCode` must be 0, and the log `/gkoi/prod2/ecs/stats-db-bootstrap` `bootstrap/bootstrap/<task id>`
   ends `proof: stats_app stats limit=25 timeout=30s ssl=true` + `@@END rc=0`. Re-running it is harmless (it re-asserts
   the role and re-sets the password from the secret — the way to apply a changed `DB_PASSWORD`).
6. **Unpark.** Commit `parked = false`. Plan: **2 to update in place** (the two autoscaling targets 0 → 1), nothing else.
   Then: `config-init` log `statd.json + 7 key file(s) written`, statd `serving: regions [...]`, the app migrates and
   answers `/readyz`; both target groups healthy. Proof (spec §8): `curl -si https://stats.gkoi.com/healthz` →
   200 `{"ok":true}` (statd through CloudFront + the origin lock; `curl -si https://stats-origin.gkoi.com/healthz` → 404:
   no secret); `curl -si -X OPTIONS -H 'Origin: https://labs.gkoi.com'
   -H 'Access-Control-Request-Method: POST' https://stats.gkoi.com/v1/collect` → 204 with `Access-Control-Allow-Origin`;
   `curl -si -X POST https://stats.gkoi.com/v1/ingest` → 404 (also on `stats-origin` / `stats-admin`); `curl -si
   http://stats.gkoi.com/v1/collect` → CloudFront 403, never a 301; `https://stats-admin.gkoi.com/` → the sign-in page.

## Secrets to fill (step 4)

The output `secrets_to_fill` lists them. Put each from a file, never on a command line:
`printf '%s' "<value>" > v.txt; aws secretsmanager put-secret-value --secret-id <name> --secret-string file://v.txt`
(then delete `v.txt`). No trailing newline (the 1.1.8 lesson; statd and the app trim one, the ALB / others may not).

| Secret | Value | Read by |
|---|---|---|
| `gkoi/prod2/stats/FORWARD_KEY` | `openssl rand -hex 32` | statd (forward.key_file) + the app (STATS_FORWARD_KEY_FILE): ONE value |
| `gkoi/prod2/stats/GKOI_LIVE_KEY_CURRENT` | `gksk_gkoilive_` + `openssl rand -base64 32 \| tr '+/' '-_' \| tr -d '='` | statd (`gkoi_live.keys` current); the SAME value is built into the shipped GKOI Live build (to the app team by the secrets channel) |
| `gkoi/prod2/stats/GKOI_LIVE_KEY_NEXT` | the same recipe, a different value | statd (`next`): the next build's key |
| `gkoi/prod2/stats/MATCHD_KEY_<region>` (apne1, euc1, use1, usw2) | `openssl rand -hex 32` each | statd (`regions.<region>`); the SAME bytes go to that region's matchd `analytics.push.key_file` at the 2.0 game roll |
| `gkoi/prod2/stats/MATCHD_KEY_apse1` (a NEW region: `statd_regions_staged`) | `openssl rand -hex 32` | nobody yet: created empty while staged; put the value, THEN move the code into `statd_regions` (one more apply: statd's task definition is replaced, and its min 0 % deployment would stop statd if the secret were empty). The game box `apse1` reads the same bytes (game README "Singapore (apse1)") |
| `gkoi/prod2/stats/ADMIN_INITIAL_PASSWORD` | 12+ characters, not `change-me` | the app (`STATS_ADMIN_PASSWORD`); the first sign-in replaces it |
| `gkoi/prod2/stats/DB_PASSWORD` | `openssl rand -hex 24` (24+ characters) | the bootstrap (sets the role's password) + the app (`STATS_DATABASE_PASSWORD_FILE`) |

The origin header's value is NOT one of them: Terraform makes it (`random_password`, in this stack's encrypted state,
as edge-alb's lock values) and puts it on both sides in the same apply. A key revoked / rotated: change the secret,
then force a new statd deployment (its `config-init` re-reads the secrets at task start; a SIGHUP is not possible on
Fargate without Exec). A GKOI Live key rotation keeps `current` working while `next` ships.

### Rotating the origin header

`terraform apply -replace=module.stack[0].random_password.origin_verify` (by hand with the runner's role) changes
CloudFront's header and the four ALB rules in one apply: until CloudFront has deployed (minutes) the intakes answer
404 — matchd retries, GKOI Live keeps its spool, the page's sends for that time are lost. A two-value rotation (as
edge-alb's site-origin lock) is a follow-up if that matters.

## Two things to know before the apply

- **Keep the parked window short.** Between step 3 and step 6 the target groups have no targets, so every request to
  `stats.gkoi.com` / `stats-admin.gkoi.com` gets the ALB's own **503** — and those 503s land on the SHARED public ALB's 5xx
  alarm (observability). Run steps 3–6 back to back, and ship NOTHING that points at `stats.gkoi.com` (a game build, a
  GKOI Live build, matchd's `analytics.push`) before the services are unparked and `/healthz` answers.
- **Senders must send `Content-Length`.** statd refuses a chunked request body, and on AWS nothing buffers the body in
  front of it (CloudFront and the ALB pass the framing through — unlike the dev box's nginx). matchd, the page's
  `fetch` with a fixed body and GKOI Live's gzip'd batch all send a length; a client that streams its body would be
  refused.

## What breaks with each piece off (rule 6)

| Off | What breaks | What does not |
|---|---|---|
| statd (task down / deploying: min 0 % means seconds of 502/503 in a deploy) | the intakes answer 5xx | the game (statd is never in its path); matchd keeps its batches and resends; GKOI Live keeps its spool; the page's sends of that time are lost (fire-and-forget by design); the admin pages |
| the stats app or the `stats` database | the admin pages; nothing is stored | the intakes (statd buffers up to 1 GiB matchd / 256 MiB page / 256 MiB GKOI Live, forwards when the app is back) |
| its RDS instance `gkoi-prod2-pg-stats` | as above | statd buffers |
| the EFS file system | statd cannot start (its buffer) | the app, the admin pages |
| CloudFront | every intake | the admin pages (direct to the ALB) |
| the internal ALB | the forward (statd buffers and retries 1 s → 60 s) | the intakes; the admin pages |
| the website | nothing: no site call is added; the browser intake verifies tokens against the site's labs JWKS (statd caches it; a cold start with the site down fails only the token check) | everything else |
| a secret empty | that task does not start (`config-init` / `secrets-init` exit 64 naming it) | the other service |

## Things not verified offline (check at the plan / on dev)

- The applied prod state matches `main` (the plan's "0 to update" is the proof); `stats`, `stats-origin`, `stats-admin`
  free in the zone (the records refuse to overwrite).
- statd's `File::try_lock` on EFS (NFSv4 locks; the kit says the lock works on EFS — not run here).
- CloudFront delivering `Authorization` (GKOI Live's key) through AllViewerExceptHostHeader: the developer guide's
  "Configure CloudFront to forward the Authorization header" names an all-viewer-headers origin request policy as one of
  the ways (read 2026-11-30); first proved by the first GKOI Live send (a good key answered `401 key_invalid` = it did not
  arrive).
- node-postgres with `sslmode=no-verify` against RDS itself (`rds.force_ssl=1`). Proven locally (2026-11-30) against a
  PostgreSQL 16.15 with TLS on and an untrusted self-signed certificate, and a CREATEROLE + CREATEDB (non-superuser)
  "master": `scripts/db-bootstrap.sh` twice (created, then re-asserted), then `scripts/app-secrets-init.sh` + the real
  `gkoi-stats-app:0.3.0` (0.4.0 reads the same settings; its migration 006 is the War Room's) read-only with this stack's env → 5 migrations owned by `stats_app`, `/readyz` 200, its sessions
  `ssl = t`. Also locally: `scripts/statd-config-init.sh` in the real `gkoi-statd:0.5.0` (read-only root) wrote the
  rendered `statd.json` + 7 keys (0600, uid 1000) and statd 0.5.0 served on 8997 + 8998 (`/healthz` ok on both).
- The bootstrap's `ALTER ROLE … PASSWORD` is a statement RDS logs only if it ran longer than `log_min_duration_statement`
  (it does not; no `log_statement` is set).
- `CONNECT` on the OTHER databases is still granted to PUBLIC (PostgreSQL's default; not changed here — `stats_app` holds
  no right on any object in them). `stats` itself revokes it from PUBLIC.
