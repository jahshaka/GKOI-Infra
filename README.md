# GKOI-Infra — the AWS infrastructure for GKOI prod 2, as code

Terraform for account 127214190346 (PLAN-AWS-MIGRATION-PROD2-V1 in GKOIBuilder_AI `docs/specs/`).

- **Regions:** **us-east-1 is the home** (control plane + data) since 2026-12-23. Media + game boxes run in us-west-2,
  eu-central-1, us-east-1, ap-northeast-1 and ap-southeast-1. us-west-2 also keeps the buckets, the primary image registry,
  CodeBuild and every Terraform state. The old us-west-2 control plane was **removed on 2026-12-24** (GKOIBuilder_AI
  `docs/specs/SPEC-PROD-OREGON-REMOVAL-V1.md`; its snapshots are kept).
- **Old names in this file.** The control plane's stacks are now `va-<name>`. Where an older section says `edge-alb`, `compute`
  or `ops`, read `va-edge-alb`, `va-compute`, `va-ops`; for the databases, caches and disks `va-data`; for the home network
  `va-network`; for secrets `va-secrets`. Add `--region us-east-1` to a hand-typed `aws ecs`, `elbv2`, `secretsmanager` or `logs`
  command for the control plane. Releases: GKOIBuilder_AI `docs/runbooks/RELEASE.md`.
- **Rule (operator 2026-11-10):** the full infrastructure is built properly (ALB, NAT, endpoints, RDS, Valkey, EFS, CloudFront,
  Secrets Manager/KMS, CloudWatch, CI); only SERVER COUNTS stay minimal — every ECS service and ASG min 1 / max 1 until raised.
- **No secrets in this repo.** Values live in Secrets Manager; Terraform state lives in the encrypted, versioned S3 bucket
  `gkoi-tfstate-127214190346` (us-west-2) with the DynamoDB lock table `gkoi-tflock`, never in git.
- **CI (ruled 2026-11-10): AWS CodeBuild fed from our own checkout, not GitHub.** The `gkoi-infra-runner` project runs
  `buildspec.yml`; anything that deletes or replaces needs the operator's approval (`ALLOW_DESTROY=yes`).
- **IAM:** every role and policy this repo creates lives under the path `/gkoi/` (the runner role may only touch that path).
- **Tags:** every resource carries `project=gkoi`, `env=prod2`, `managed-by=terraform` (+ `stack=<name>`) via the
  providers' `default_tags`.
- **Terraform 1.9.8 everywhere** (the stacks pin `required_version = "= 1.9.8"`; the buildspec checks the zip's SHA256).
  Provider lock files (`.terraform.lock.hcl`) are committed; CI inits with `-lockfile=readonly`.

## Layout

```
buildspec.yml            the gkoi-infra-runner build (install Terraform 1.9.8, run tools/tf-run.sh)
tools/tf-run.sh          init → plan -out → (apply the saved plan) for one stack, with a plan summary
modules/
  regions/               the region catalogue: CIDRs, roles, enabled/paused — the ONE place to enable a region
  vpc/                   one region's VPC (2 AZs, public + private, IGW, optional NAT, S3 gateway + interface endpoints, flow logs)
  vpc-peering/           hub ↔ spoke inter-region peering with routes on both sides
  codebuild-project/     one app repo's CodeBuild project + its /gkoi/ role + log group
  ecr-creation-template/ replica settings for gkoi/* in a replication destination region
  region-log-groups/     log groups in one region + a read of its existing gkoi-ops-alerts topic
  ecs-service/           one Fargate task definition + ECS service (surge 100/200, circuit breaker, Exec) + CPU target tracking
  media-box/             one region's media box: ASG (1) + launch template, EIP, SGs, /gkoi/ role, SSM config, DNS, alarms
  game-box/              one region's War Room game box: ASG (1) + launch template, EIP, SG, /gkoi/ role, SSM config, DNS, alarms
envs/prod2/
  va-network/  va-edge-alb/  va-data/  va-secrets/  va-compute/  va-stats/  va-observability/  va-ops/   the control plane in us-east-1
  media/  game/  registry/  upgrade-page/  network/  data/  stats/  observability/   the boxes, shared parts, and what stays in us-west-2
                         one state file each: prod2/<stack>/terraform.tfstate
  control-home.json      where the control plane runs (use1); the tools read it
  releases/<repo>.json   the pinned image digests gkoi-release records (va-compute reads them)
iam/                     policies for the hand-made gkoi-orchestrator role (attached by the operator; iam/README.md)
```

The state bucket, lock table, runner project and its role were created by hand in P0 (not managed here).

## The stacks

| Stack | Creates | Reads (never changes) |
|---|---|---|
| `network` | The media / game VPC per enabled region (usw2 10.10/16, euc1 10.20/16, use1 10.30/16, apne1 10.40/16, apse1 10.50/16), 2 AZs, public + private /20s, IGW, S3 gateway endpoint, locked default SG; flow logs (ALL, 10-min aggregation) to `/gkoi/prod2/vpc-flow/<region>` (7 days) + the role `/gkoi/gkoi-prod2-vpc-flow-logs`. No NAT, interface endpoint or peering since 2026-12-24 | — |
| `va-network` | The control plane's OWN VPC in us-east-1, `gkoi-prod2-home-use1` (10.60/16; separate from use1's media / game VPC): 2 AZs, ONE NAT gateway, the nine interface endpoints (ecr.api, ecr.dkr, secretsmanager, logs, ssm, ssmmessages, ec2messages, kms, sts), peering to all five media / game VPCs with routes on both sides, flow logs, the ECS cluster `gkoi-prod2`, the shared `gkoi-prod2-ecs-tasks` SG and one task SG per product | network state |
| `va-edge-alb` | The public ALB `gkoi-prod2-alb` (us-east-1, 2 AZs, deletion protection on), its certificate, HTTP→HTTPS 301, HTTPS default 404, the host and path rules → target groups `cms`, `cms-api`, `engine-api`, `fm-api` (files: public paths for all, the rest only from the home NAT's address, read from `va-network`), the origin-live and site-origin locks (below), ALB↔tasks SG rules; the INTERNAL ALB `gkoi-prod2-engine-internal` (:3000 `/internal/*` from every media VPC; the private listeners :3100 / :3200 for the site); the control-plane DNS records | Route 53 zone `gkoi.com`; the two origin secrets; va-network state |
| `va-data` | Each product's OWN stores in us-east-1 (SPEC-PROD-NO-CROSSOVER-V1, `modules/product-store`): RDS PostgreSQL 16 `gkoi-prod2-pg-{cms,engine,fm,stats}` (db.t4g.small Multi-AZ, encrypted, backups, deletion protection + a final snapshot, master password managed by RDS, `rds.force_ssl=1`); ElastiCache Valkey 8 `gkoi-prod2-valkey-{cms,engine,fm}` (a replica, failover, `noeviction`, TLS, auth token in `gkoi/prod2/<p>/valkey`); each admits only its product's task SG (the engine's Valkey also the five media VPCs). The website's and the statistics' EFS disks | va-network state |
| `data` | What is left in us-west-2: the recordings archive bucket, the empty rehearsal scratch bucket, the log groups of the shared stores retired on 2026-12-18 (until 2027-01-17). The old databases, caches and disk were removed on 2026-12-24 | — |
| `va-secrets` | The secrets `gkoi/prod2/…` in us-east-1, EMPTY (values are put by hand, never in Terraform) | — |
| `registry` | ECR `gkoi/{cms-server, cms-nginx, engine-api, engine-edge, engine-worker, engine-web, media-agent, media-origin, mediamtx, fm-api, fm-worker, fm-web, warroom-game}` in us-west-2 (immutable tags, scan on push, keep last 20) + the `ci-*` mirrors; replication of `gkoi/*` to the other four regions with creation templates there (the control plane pulls the us-east-1 replica); CodeBuild `gkoi-build-{aisolver-www, mikaido, filemanager, warroom-game}` (S3 source `<repo>/source.zip`), each with role `/gkoi/gkoi-build-<repo>` | bucket `gkoi-build-sources-127214190346` |
| `va-observability` | The control plane's log groups in us-east-1, the dashboard `gkoi-prod2-home`, its alarms → us-east-1's `gkoi-ops-alerts` (ALB, target groups, RDS, Valkey, EFS), the streaming events (ingest watch) | va-data, va-edge-alb state |
| `observability` | The boxes' log groups `/gkoi/prod2/{media,game}/<region>/{container,syslog,bootstrap}`, the dashboard `gkoi-prod2-streaming-event`; the old us-west-2 control-plane log groups until 2027-01-23 | the `gkoi-ops-alerts` topics |
| `media` | Per enabled media region (usw2, euc1, use1, apne1, apse1; a map turns one off): an ASG of ONE EC2 media box (`m6in.xlarge`; Ubuntu 24.04, SSM only; fq + BBR pacing), its EIP, SGs (public RTMPS / ICE / CloudFront→443; the engine's private pool ports), role `/gkoi/gkoi-prod2-media-<key>`, `/gkoi/prod2/media/<key>/config`, DNS records, alarms; once: the box bundle in the sources bucket. README in `envs/prod2/media/` | network, va-edge-alb (`engine_internal`), data, observability state; `gkoi/ci-nginx` in each region's ECR; the engine + origin-verify secrets in us-east-1 (ARNs); `releases/mikaido.json`; zone `gkoi.com` |
| `va-compute` | The services in the us-east-1 cluster: `cms`, `cms-api`, `cms-worker`, `engine-api`, `engine-worker`, `fm-api`, `fm-worker` (each held at 0 while in `parked_services`); migrator task definitions `gkoi-prod2-{cms,engine,fm}-migrate`; execution roles and task roles. **Every release applies this one** ("The compute stack" below) | va-network, va-edge-alb, va-data, data, registry state; the secrets of `va-secrets`; the buckets `gkoi-beta-vods` / `gkoi-beta-files` |
| `game` | Per enabled game region (all five): an ASG of ONE War Room game box (`t3a.xlarge` standard credits, Ubuntu 24.04 pinned per region, SSM only) running GKOIBuilder_AI's `ops/warroom-game` from the release's own source.zip, its EIP, SG (tcp 9443, tcp + udp 8443), role `/gkoi/gkoi-prod2-game-<key>`, `/gkoi/prod2/game/<key>/config`, DNS records, alarms; once: the box bundle. The keys are read in us-east-1. README in `envs/prod2/game/` | network, observability state; the secrets of `va-secrets`; `releases/warroom-game.json`; `gkoi/warroom-game` in each region's ECR; zone `gkoi.com` |
| `va-ops` | The orchestrator's SQL path to RDS (`prod-psql.sh` in GKOIBuilder_AI `scripts/session-tools/`): task definitions `gkoi-prod2-ops-psql-{cms,engine,fm,stats}` (psql as the APP role, one transaction, read only unless asked), execution role, log group `/gkoi/prod2/ecs/ops-psql` (1 day), SSM `/gkoi/prod2/ops/psql-run-config`, all in us-east-1. The caller needs `iam/gkoi-orchestrator-va.json`. How it works: `envs/prod2/va-ops/README.md` | va-data, va-compute, va-stats, va-network, va-secrets state; `gkoi/ci-postgres` |
| `stats` + `va-stats` | The statistics system (SPEC-STATS-ON-AWS-V1), in two halves. `stats`: ECR `gkoi/{statd,stats-app}`, CloudFront `stats.gkoi.com` with its certificate and origin lock, the `stats*` DNS records. `va-stats`: the services `statd` and `stats-app`, SGs, load balancer rules and listener. Its secrets are in `va-secrets`, its disk and database in `va-data`. README in `envs/prod2/stats/` | `stats`: va-edge-alb. `va-stats`: stats, va-data, va-edge-alb, va-network state |

**Service counts.** The services live in `va-compute`. `va-edge-alb`'s `services` variable carries each control-plane service's
port, health path, hosts and ECS `min_capacity` / `max_capacity` (all default 1 / 1, operator 2026-11-10) and outputs them
for the compute stack. Raise a `max_capacity` there, never in the compute stack. (The CMS must stay at max 1 until C16.)
The site runs as THREE services (GKOIBuilder SPEC-SITE-ROLES-V1, 2026-12-18): `cms` (the front end), `cms-api` (bounds in
va-edge-alb `services["cms-api"]`) and `cms-worker` (no target group: va-compute `worker_capacity["cms-worker"]`, max 1 by
design) — the staged switch, the door check, the release rule and the cost are `docs/runbooks/SITE-ROLES-PROD-SWITCH.md`.

**Stopping a live service on purpose.** Change the switch **and** the test's expected list in the same commit, and put both back
in the commit that starts the service again. Otherwise the runner stops with exit 4 and plans nothing (a plan would show only
"update", so no `--allow-destroy` would be asked for).

| Switch | Stops | Expected list |
|---|---|---|
| `parked_services` (`va-compute/variables.tf`) | the site, the engine, the file server; not `cms-worker` | `va-compute/tests/control-home.tftest.hcl`, run `the_switch_is_the_committed_file` |
| `parked`, `app_parked` (`va-stats/variables.tf`) | `statd` + `stats-app`; `stats-app` only | `va-stats/tests/plan.tftest.hcl`, run `committed_switch` |
| `hold` in `control-home.json` | any of the nine; the only way for `cms-worker` | **both** runs: each one also expects `hold` to be empty |

**The origin-live lock (va-edge-alb).** The engine edge's nginx (`mikaido/infra/nginx/edge-live-origin-on.conf.template`)
serves ONLY GET/HEAD/OPTIONS `/api/v1/watch/**`, and only with `X-Origin-Verify: <secret>`. The ALB reproduces what a rule can:
priority 10–11 forward host + secret + `/api/v1/watch/*` + GET/HEAD or OPTIONS to engine-api; 12 = secret but another
path/method → 404; 13 = no or wrong secret → 403. A plan-time precondition requires the secret to be 32–128 characters of
`[A-Za-z0-9_-]` (an ALB condition value is at most 128 characters; header matching is case-insensitive). What the ALB can NOT do
(the nginx did): rewrite `X-Forwarded-For` from `CloudFront-Viewer-Address`, strip `Cookie` / `Authorization` /
`X-Origin-Verify`, validate the LL-HLS query string, answer OPTIONS itself. Those need the api (or an nginx in the engine task)
before origin-live moves to the ALB in P3.

**The site-origin lock (va-edge-alb; audit 2026-11-17).** `www` / `cdn` / `labs.gkoi.com` are CloudFront distributions
(hand-managed, not in Terraform) whose origins `origin-www` / `origin-cdn` / `origin-labs.gkoi.com` are this ALB. The ALB
is open to the internet on purpose — `engine.gkoi.com`, `files.gkoi.com` and the apex `gkoi.com` are reached DIRECTLY
(the apps, the game and media boxes, the ECS tasks through the NAT; each has its own gate: the engine edge's
allow-list, the files allow-list, a redirect) — so a security-group restriction to CloudFront's prefix list would cut
those off (they would need a second ALB). The lock is therefore the origin-live one, per host: with
`site_origin_lock = true` every rule that forwards a cms host also demands `X-Origin-Verify` = the secret
`gkoi/prod2/edge/site-origin` (created EMPTY by `va-secrets`, filled by `tools/gkoi-origin-header`), which each
distribution adds as an origin custom header; everything else on those hosts is a fixed 403.

| Priority | Host | Also | Action |
|---|---|---|---|
| 190–191 | origin-cdn | secret + `/api/v1/characters/0x??????/*` (`cms_cdn_media_paths`) + GET or HEAD (lock off: GET/HEAD, no secret, 190 only) | → cms |
| 192 | origin-cdn | that path, anything else (another method / no secret) | 403 |
| 196–199 | origin-cdn | secret + one of `/content/*` `/assets/*` + GET or HEAD | → cms |
| 200 / 201 | origin-cdn | those paths: secret + another method / no secret | 403 |
| 202 / 203 | origin-cdn | another path with the secret / everything else | 404 / 403 |
| 207 | origin-labs | `/robots.txt` + the secret (lock off: + GET/HEAD, no secret) | 200 `User-agent: *` / `Disallow: /` (the ALB's own answer, both lock states) |
| 208–209 | origin-labs | secret + `/content/labs/*` + GET or HEAD | → cms |
| 210 | origin-labs | secret + that path, another method | 403 |
| 211 / 212 | origin-labs | secret + GET/HEAD / everything else | 302 → www/labs / 403 |
| 220 | gkoi.com | — (direct, by design) | 301 → www |
| 140 | www, origin-www | the site-roles door header (`site_roles_door`) | → cms-api (the private test door) |
| 150–159 / 160–189 | www, origin-www | the site's generated front-end exceptions / api paths (`site_roles_api_paths`; + the secret when locked) | → cms / cms-api |
| 228 | origin-www | `cms_origin_open_paths`, NO secret | → cms (cms-api once `site_roles_api_paths` is on; 190 / 191 likewise) |
| 230 / 231 | www, origin-www | secret / everything else | → cms / 403 |

The whole listener, one line per priority, is the output `listener_rule_table`; `envs/prod2/va-edge-alb/tests/site-origin-lock.tftest.hcl` pins it
for lock off (21 rules), lock on (31) and a rotation (31, two accepted values, no rule above 5 condition values); the site
roles' rules (150–189) are pinned beside it in `site-roles.tftest.hcl`.
`tools/tf-run.sh` runs those tests before every va-edge-alb plan / apply (a failure = exit 4, no plan).

- **Which Host CloudFront sends:** www's default behaviour forwards the viewer's Host (`www.gkoi.com`, the managed
  AllViewerAndCloudFrontHeaders policy); its `/assets/*` `/content/*` `/favicon*` `/apple-touch-icon*` behaviours, cdn
  and labs send the origin's own name. Both names are locked: `www.gkoi.com` resolves to CloudFront, but anyone can send
  that Host to the ALB's address.
- **The open door (228)** — `origin-www.gkoi.com` only, never `www`: `/api/v1/downloads/*`,
  `/api/v1/app-updates/submissions*`, `/api/v1/app-updates/tool/info`. That is EXACTLY what the two publish CLIs call
  (`aisolver-www/scripts/downloads/publish.mjs` :211 upload, :217 status; `scripts/updater/submit.mjs` :427 :433 :545
  :579 :638 the submission routes, :493 upload, :656 `/tool/info`): they upload installers of up to 4 GiB to
  `https://origin-www.gkoi.com/api/v1/downloads/<app>/<platform>` — not through CloudFront, on purpose
  (SPEC-PAGE-SPEED-V1) — from OTHER boxes (the Mac, the Windows VM), which must not hold the origin secret. The upload
  and submission routes check their own publisher key; `/tool/info` is public (a version + sha256). NOT open, on
  purpose: the rest of `/api/v1/app-updates/` — `/check` records the TRUSTED viewer country (a direct caller could
  forge it), `/keys`, `/tool`, `/docs`, `/runner/*` — and every other upload API: **labs / games builds and character
  previews go to `https://www.gkoi.com`** (through CloudFront), a direct call gets the ALB's 403. On the three open
  prefixes a direct caller can still hand-write `CloudFront-Viewer-*` headers: the routes behind them do not read the
  viewer country (checked 2026-11-17: `routes/downloads.ts` reads it only on the public `/downloads/…` redirect, which
  is not under the door), but the CMS nginx takes the client address from `CloudFront-Viewer-Address`
  (`CMS_REALIP_MODE=cloudfront`), so a direct caller can still pick the address those routes' rate limits see — the
  publisher key is the gate there. Re-check when a route is added under these prefixes. `cms_origin_open_paths = []` closes the door (then the uploads
  must go through `www.gkoi.com`).
- **The value** lands in this stack's encrypted state while the lock is on (as the live-origin one). Exactly 32–128
  characters of `[A-Za-z0-9_-]`, no whitespace — the tool stores it without a newline, reads it back to prove it, and a
  precondition stops the plan otherwise (never loosen it: the ALB compares byte for byte). The same header NAME as
  origin-live, a DIFFERENT secret (live's is shared with the engine edge and the media boxes).
- **What a plan with the lock on refuses:** an empty secret (the data source fails), a malformed value, a distribution
  that is not `Deployed` (`data.aws_cloudfront_distribution.site`, `cloudfront:GetDistribution` — the runner's
  PowerUserAccess has it). It can NOT see whether the header's VALUE is the secret's: that is
  `tools/gkoi-origin-header check` (exit 0 only when all three send the same value and it is the secret's).
- **labs.gkoi.com keeps crawlers out (owner 2026-11-17: the host is for embedding in the site only).** Rule 207 answers
  `/robots.txt` itself. CloudFront labs serves it through its default behaviour (origin-labs, Host
  `origin-labs.gkoi.com`, GET/HEAD/OPTIONS, cache policy `gkoi-labs-cc-qs`: no `Cache-Control` from the ALB → kept for
  the default 24 h). After the first apply, invalidate the cached 302 once:
  `gkoi-aws cloudfront create-invalidation --distribution-id E28154TBILFIGK --paths /robots.txt`. The build files
  themselves carry no `X-Robots-Tag` — that belongs in the CMS nginx labs block or a CloudFront response-headers policy
  (neither is in this repo).
- **Health checks** are not affected: a target group's health check goes from the ALB nodes straight to the task,
  never through a listener rule. The Route 53 health check on `www.gkoi.com` goes through CloudFront.

Roll-out (each step is safe on its own; nothing is refused before step 5):

0. Operator, once: attach `iam/gkoi-orchestrator-origin-lock.json` to `gkoi-orchestrator` (iam/README.md) — the tool
   reads the secret back and compares it with CloudFront; without it `set` and `check` refuse.
1. Done: the EMPTY secret exists (`va-secrets`) and rule 207 (the labs robots.txt) is live with `site_origin_lock = false`
   (the default). Then the `/robots.txt` invalidation above;
   `curl -s https://labs.gkoi.com/robots.txt` → the two lines. Roll-back: none needed (an unused secret).
2. `tools/gkoi-origin-header set` — makes the value, stores it, reads it back, sets the header on the three
   distributions (harmless: the ALB ignores it), waits until they are Deployed. Roll-back: `tools/gkoi-origin-header remove`.
3. `tools/gkoi-origin-header check` → must END with `READY for site_origin_lock = true` and exit 0.
4. Commit `site_origin_lock = true` (variables.tf default), `gkoi-infra-run va-edge-alb plan` — read it: it must show only
   listener rules, created or updated in place, nothing destroyed (2026-11, before the site roles' rules: 10 to create, 7 to
   update; the new counts are not measured).
5. `gkoi-infra-run va-edge-alb apply`. The new allow rules are created before the old ones change (depends_on). Verify —
   each line is one check, the expected answer after `→`:
   ```
   c() { curl -s -o /dev/null -w '%{http_code} %{content_type}\n' "$@"; }
   A=<a real asset path, e.g. /assets/…css>   B=<a real labs build file, e.g. /content/labs/war-room/<ver>/NOTICES.txt>
   c https://www.gkoi.com/                                        # → 200 text/html             (through CloudFront)
   c https://cdn.gkoi.com$A                                       # → 200
   c https://labs.gkoi.com$B                                      # → 200
   c https://labs.gkoi.com/robots.txt                             # → 200 text/plain            (User-agent: * / Disallow: /)
   c https://origin-labs.gkoi.com/robots.txt                      # → 403 text/plain            (direct: refused)
   c -X POST https://www.gkoi.com/api/v1/devices/mint             # → the APP's answer (401, application/json) — NOT "403 text/plain"
   c https://origin-www.gkoi.com/                                 # → 403 text/plain            (direct: refused)
   c --resolve www.gkoi.com:443:"$(dig +short origin-www.gkoi.com | head -1)" https://www.gkoi.com/   # → 403 text/plain
   c https://origin-cdn.gkoi.com$A                                # → 403 text/plain
   c https://origin-labs.gkoi.com$B                               # → 403 text/plain
   c https://origin-www.gkoi.com/api/v1/app-updates/check         # → 403 text/plain            (not part of the door)
   c https://gkoi.com/                                            # → 301
   c https://engine.gkoi.com/api/v1/healthz                       # → 200                       (direct, by design; /healthz answers 404 from outside)
   c https://files.gkoi.com/api/v1/healthz                        # → 200                       (direct, by design)
   c -X POST https://origin-www.gkoi.com/api/v1/downloads/gkoi-live/macos   # → the APP's 401 application/json (the door: no key)
   c https://origin-www.gkoi.com/api/v1/app-updates/tool/info     # → 200 application/json      (the door)
   ```
   Roll-back: commit `site_origin_lock = false`, `gkoi-infra-run va-edge-alb apply --allow-destroy --yes` (2026-11: 6 in
   place, 9 destroyed; a commit + a CodeBuild run, a few minutes).

**Emergency unlock (the site answers 403 and it cannot wait for a run).** Three `modify-rule` calls put the three
forwards back as they were before the lock; the role needs `elasticloadbalancing:ModifyRule` (`gkoi-orchestrator` has
only `Describe*` — the operator / an AWS MCP sign-in runs these). The FIRST call alone restores `www.gkoi.com`:

```
export AWS_REGION=us-east-1    # the load balancer's region since 2026-12-23
L=$(aws elbv2 describe-listeners --load-balancer-arn "$(aws elbv2 describe-load-balancers --names gkoi-prod2-alb \
      --query 'LoadBalancers[0].LoadBalancerArn' --output text)" --query 'Listeners[?Port==`443`].ListenerArn | [0]' --output text)
arn() { aws elbv2 describe-rules --listener-arn "$L" --query "Rules[?Priority=='$1'].RuleArn | [0]" --output text; }
TG=$(aws elbv2 describe-target-groups --names gkoi-p2-cms-8080 --query 'TargetGroups[0].TargetGroupArn' --output text)
aws elbv2 modify-rule --rule-arn "$(arn 230)" --query 'Rules[0].Priority' \
  --conditions Field=host-header,Values=origin-www.gkoi.com,www.gkoi.com                      # www: host only again
aws elbv2 modify-rule --rule-arn "$(arn 200)" --query 'Rules[0].Priority' --actions Type=forward,TargetGroupArn=$TG \
  --conditions Field=host-header,Values=origin-cdn.gkoi.com Field=path-pattern,Values='/content/*','/assets/*' \
               Field=http-request-method,Values=GET,HEAD                                      # cdn
aws elbv2 modify-rule --rule-arn "$(arn 210)" --query 'Rules[0].Priority' --actions Type=forward,TargetGroupArn=$TG \
  --conditions Field=host-header,Values=origin-labs.gkoi.com Field=path-pattern,Values='/content/labs/*' \
               Field=http-request-method,Values=GET,HEAD                                      # labs
aws elbv2 modify-rule --rule-arn "$(arn 190)" --query 'Rules[0].Priority' --actions Type=forward,TargetGroupArn=$TG \
  --conditions Field=host-header,Values=origin-cdn.gkoi.com Field=path-pattern,Values='/api/v1/characters/0x??????/*' \
               Field=http-request-method,Values=GET,HEAD                                      # cdn character media
```

(`--query` keeps the answer — which would echo the other conditions — off the screen.) Afterwards commit
`site_origin_lock = false` and apply BEFORE anything else: the next va-edge-alb apply from a commit with the lock on would
put the lock back.

**Rotation** — the new value is staged as AWSPENDING, so AWSCURRENT (what CloudFront sends) is accepted by EVERY
va-edge-alb apply, from any commit, at every step; with the lock on the rules accept AWSCURRENT + AWSPENDING whenever the
secret has a pending version:

| Step | Secret | CloudFront sends | ALB accepts (after an apply) |
|---|---|---|---|
| 1. `gkoi-origin-header stage` (a second one is refused) | CURRENT = old, PENDING = new | old | old (before) / old + new |
| 2. `gkoi-infra-run va-edge-alb apply` | same | old | old + new |
| 3. `gkoi-origin-header push` (refused unless the ALB accepts 2; waits Deployed), then `check` | same | new | old + new |
| 4. `gkoi-origin-header promote` (refused unless all three send the pending value, Deployed) | CURRENT = new, PREVIOUS = old | new | old + new (before) / new |
| 5. `gkoi-infra-run va-edge-alb apply` | same | new | new |

Giving a staged value up before step 3: `gkoi-origin-header abort`. A half-done `push` (one distribution failed): run
`push` again. No commit is needed for a rotation (the variable does not change).

Still open after the lock (follow-ups, not built): the CMS's own nginx trusts `CloudFront-Viewer-*` from the whole VPC
(`CMS_REALIP_FROM`) — it could also require the header; a CloudFront distribution in another AWS account can not pass
the lock (it does not know the secret), which is the point of the header over a prefix-list rule.

## Apply order

The control plane today, from nothing: `network` → `va-network` → `va-secrets` (then fill the values) → `va-data` → `registry` → `va-edge-alb` →
`va-observability` → `va-compute` → `stats`, `va-stats` → `va-ops`; then `observability`, `media`, `game`. This order is derived from which
stack reads which (2026-12-24); it was never run as one sequence `[unverified]`. A normal release applies `va-compute` and, for the
boxes, `media` / `game`. **The list below is the order of the first build in us-west-2 (2026-11): history.** The directories `edge-alb`, `compute`,
`rehearsal` and `ops` were removed on 2026-12-24: see git.

1. `network`
2. `edge-alb` (needs network; the ACM validation waits for DNS — a few minutes)
3. `data` (needs network)
4. `registry` (independent — any time)
5. `observability` (reads network, edge-alb and data)
6. `compute` (last: reads network, edge-alb, data and registry; writes into observability's log groups)
7. `media` (P5: after edge-alb's internal ALB, compute's registration in it, data's spoke Valkey rules and the
   `gkoi/ci-nginx` mirror push — `envs/prod2/media/README.md` "Apply order")
8. `rehearsal` (the private go-live rehearsal's driver task: after compute + media flipped their `rehearsal` switch)
9. `game` (P6: independent of 3–8 — needs network, observability and a `gkoi-release warroom-game <tag>` record;
   `envs/prod2/game/README.md` "Apply order")
10. `ops` (after data, compute and registry; then attach the orchestrator's policy; today: `envs/prod2/va-ops/README.md`)
11. `stats` (stand-alone, after network / edge-alb / data / compute: repos → push the images → `stage = "full"` → the
    secrets → the database bootstrap (run by the operator) → `parked = false` —
    `envs/prod2/stats/README.md` "Apply order"; every plan only creates, except the unpark's 2 in-place updates)

Each stack: `plan`, read the summary, then `apply` (which re-plans and applies exactly that saved plan).

## How the orchestrator runs a stack

Today: `tools/gkoi-infra-run <stack> plan|apply` from the clean worktree `gkoi-infra-va` (`tools/README.md`). It does the steps below,
which are what happens underneath.

```bash
cd ~/Development/mikaido/gkoi-infra-va
git archive --format=zip -o /tmp/gkoi-infra-source.zip HEAD          # committed files only, lock files included
# upload (aws-mcp get_presigned_url for a PUT, or any credentialed shell):
#   s3://gkoi-build-sources-127214190346/gkoi-infra/source.zip
# start (aws-mcp run_script → codebuild StartBuild, us-west-2):
#   projectName = gkoi-infra-runner
#   environmentVariablesOverride = [
#     {name: TF_STACK,  value: network, type: PLAINTEXT},
#     {name: TF_ACTION, value: plan,    type: PLAINTEXT}]               # then apply
#   (+ {name: ALLOW_DESTROY, value: yes} ONLY after the operator approves a plan that deletes/replaces)
# read the result: the build's CloudWatch log ("== plan summary: …" and the per-resource lines)
```

`tools/tf-run.sh` exits 2 on a bad `TF_STACK`/`TF_ACTION`, 4 when the stack's `terraform test` fails (before
the plan), with the plan's exit code on a failed plan, and 3 when an apply
would delete or replace without `ALLOW_DESTROY=yes`. `TF_STACK=loadtest` = `envs/loadtest` (the only stack outside
`envs/prod2/`; `TF_ACTION=destroy` is accepted for it alone, with `ALLOW_DESTROY=yes`; exit 5 = state left after the
destroy) — `envs/loadtest/README.md` "Through the runner". Sensitive values are never printed (the plan JSON is read only for the
counts and addresses, then deleted).

## Cost-bearing resources per stack (us-west-2 list prices from memory — verify with the pricing data)

Written in 2026-11 for the first build. The control plane's rows now stand for the `va-` stacks in us-east-1. Not re-priced.

| Stack | Monthly floor | Items |
|---|---|---|
| `network` | **~$170** | NAT gateway ~$33 + $0.045/GB processed; its public IPv4 ~$3.6; interface endpoints 9 × 2 AZs × ~$7.3 ≈ **$131** + $0.01/GB; flow-log ingestion $0.50/GB (+ storage); inter-region peering $0.02/GB each way. Free: VPCs, subnets, IGW, S3 gateway endpoints, routes, peering connections. |
| `edge-alb` | **~$30** | ALB ~$16.4 + LCUs (~$5.8 per LCU-month); 2 public IPv4 ~$7.3. Free: ACM, target groups, rules; validation records are a few Route 53 queries. |
| `data` | **see the split's cost** | The product stores (SPEC-PROD-NO-CROSSOVER-V1: 4 × db.t4g.small Multi-AZ + 3 × cache.t4g.small with a replica). The retired shared stores cost ≈ $45.8 / month (Pricing API 2026-12-18: db.t4g.small Single-AZ $0.032/h + gp3 20 GiB $0.115/GB-month, Valkey cache.t4g.small $0.0256/h, 2 secrets, 6 alarms); their final snapshots cost cents (snapshot storage $0.095/GB-month, ~0.1 GB of data). EFS ~$0.30/GB-month (18 GB ≈ $5.4) + elastic transfer $0.03/GB read / $0.06/GB write; EFS backups ~$0.05/GB; 2 secrets ~$0.80; CloudWatch log ingestion. |
| `registry` | **a few $** | ECR $0.10/GB-month × 3 regions (replicas); replication $0.02/GB; CodeBuild LARGE ~$0.02/min only while building (~$0.20–0.40 per release). |
| `compute` | **~$160 + ~$10** | Fargate at min 1 ("The compute stack" below); 25 secrets × $0.40; Container Insights metrics; log ingestion $0.50/GB. A deploy briefly doubles a service. |
| `observability` | **~$4** | ~12 alarms × $0.10; dashboard $3 (after the account's first 3); log storage $0.03/GB-month, ingestion $0.50/GB. |
| `game` | **~$140 per region** | t3a.xlarge ~$110 (euc1 ~$126), gp3 40 GiB ~$3.2, EIP ~$3.6, CloudWatch agent + matchd metrics + 7 alarms ~$15–25; the secret $0.40. Three regions ≈ $420–450 (`envs/prod2/game/README.md` "Cost"). |

Cheaper knobs if wanted: endpoints in one AZ only (~−$65), drop flow logs to `REJECT`, Valkey `cache.t4g.micro` (~−$10).

## Enabling a paused region

(ap-northeast-1 was the paused one; it was enabled 2026-11-11 this way — the full, exact sequence for Tokyo is
`envs/prod2/media/README.md` "Adding Tokyo (apne1)".)

1. Create the SNS topic `gkoi-ops-alerts` in the region (observability READS it, never creates it; CloudWatch alarm
   actions must name a topic in the alarm's own region).
2. In `modules/regions/main.tf` set `<key>.enabled = true` (a brand-new region also needs a provider alias + module
   blocks in network / registry / observability, and in media / game for its boxes).
3. Apply `network` (the VPC), `va-network` (the peering to the home VPC and its routes), `registry` (replication destination + creation template; ECR
   replicates only NEW pushes — `aws ecr start-replication-backfill` copies what is already there), `observability`,
   then `va-data` (Valkey from the new CIDR) and `va-edge-alb` (the internal ALB from the new CIDR): both read `va-network`'s
   `edge_cidrs`.

## Things to know before the first apply

- **edge-alb, validation CNAMEs:** ACM's validation record for a name is the same for every cert of that name in this account.
  If an existing cert (e.g. a CloudFront one) already validated `engine.gkoi.com` etc., the record exists with the same value and
  `allow_overwrite` adopts it unchanged — but destroying this stack would then delete it and stop that other cert's renewal.
  No other record in the zone is touched; the ALB's own hostnames are NOT pointed at it here (that is the P3/P4 cut-over).
- **edge-alb, the secret format:** `gkoi/edge/live-origin` is read as a plain string. If it is JSON, set
  `live_origin_secret_json_key`. The value lands in this stack's (encrypted) state. Terraform only READS it (a data source — no
  `random_password`, no `aws_secretsmanager_secret_version`): an apply never writes it. After its value is changed (audit
  B3-4), re-apply edge-alb (rules 10–12 carry the value and update in place) and force a new engine-api deployment (the
  edge reads it at task start).
- **edge-alb, the cms hosts (audit 2026-11-11 B4-2/3/4).** Prod's host nginx on the site box fronted the container nginx
  per name. The ALB reproduces: `origin-cdn` → only `/content/*` + `/assets/*` GET/HEAD (else 403 on those paths, 404
  elsewhere) — plus, since 2026-12-13, the site's versioned character media `/api/v1/characters/0x??????/*` GET/HEAD
  (`cms_cdn_media_paths`, rules 190–192; cdn.gkoi.com's behaviour `/api/v1/characters/*`, SPEC-AVATAR-PACKAGE-UNIFIED-V1 §16); `origin-labs` → `/content/labs/*` GET/HEAD, other GET/HEAD 302 to `https://www.gkoi.com/labs`, other
  methods 403; `gkoi.com` → 301 to `www`; `origin-www` + `www` → the whole site. It can NOT (provider < 6.0 has no rule
  `transform`): rewrite Host — so `origin-cdn` / `origin-www` / `origin-labs` reach the container nginx's DEFAULT (main)
  server, and the LABS server block (`server_name labs.invalid ${LABS_HOST}`) is never chosen: isolated-mode Labs builds
  lose their COOP/COEP/DIP headers until aisolver-www names the origin host there (or CloudFront labs forwards Host
  `labs.gkoi.com` and that name joins the cms hosts + certificate); nor strip `Cookie` / `Set-Cookie` /
  `X-Labs-Isolation` (harmless while no `CMS_LABS_ISOLATION_TOKEN` is set: no header value can match an empty token map).
- **edge-alb, the files allow-list (audit B3-6).** `files.gkoi.com`: `fm_public_paths` (prod's public listener:
  `/api/v1/app/*`, `/thumbs/*`, `/api/v1/healthz`, `/api/v1/readyz`) for everyone; every other path only from
  `cms_source_cidrs` (the home NAT — which EVERY ECS task leaves by, the engine pilot included; the Lightsail site
  box's address left the list after P4 and the box was retired on 2026-11-17); else 404. Prod's nginx also refused dot-segment / `%2e` / `%2f` / `//` paths before routing; the ALB
  matches the raw path with no such guard: probe `curl --path-as-is https://files.gkoi.com/api/v1/app/../admin/…` after
  the apply (an ALB rule refusing those shapes is a possible follow-up).
- **registry, replication:** ECR replication is ONE registry-wide setting per region. This stack owns it in us-west-2; an
  existing replication configuration there (old workloads) would be replaced. Check with `ecr describe-registry` first.
- **data:** every product store has deletion protection on and takes a final snapshot; removing one is two applies
  (`products.<p>.deletion_protection = false`, then the entry) — the pattern of `docs/runbooks/RETIRE-OLD-SHARED-STORES.md`.
- **Valkey from the media boxes (P5):** the media agent's `REDIS_URL` is the engine's (`gkoi/prod2/engine/REDIS_URL`, the
  engine's OWN Valkey); the data stack's engine store admits every edge VPC by CIDR (`edge_cidrs`) and the usw2 box by
  its SG. (The old shared Valkey and its `valkey_peer_cidrs` were retired on 2026-12-18.)

## 1.1.8 release (P7)

> **Historical** (the stopped release of 2026-11/12, on the old us-west-2 stacks). Not a procedure for today.

The infra half of the 1.1.8 stopped release (GKOIBuilder_AI `docs/runbooks/PROD-118-STOPPED-RELEASE-DRAFT.md` §0e items
1–2 and §0b "DELETED RECORDINGS"; `PROD-CUTOVER-FILE-SERVER-REBUILD-DRAFT.md` §0 P7). Code only until the stop: prod is
frozen, nothing here has been planned against AWS. Three stacks change: `data`, `edge-alb`, `compute`. (The media
boxes' SRT ports are the one-ingest-address work: `envs/prod2/media/README.md`.)

**What changes**

| Stack | Change |
|---|---|
| `edge-alb` | `fm_public_paths` = the rebuilt file server's public locations: `/api/v1/healthz`, `/api/v1/readyz`, `/api/v2/assets`, `/api/v2/assets/*`, `/api/v2/publish/*`, `/public/*`, `/web/*`. `/api/v1/app/*` and `/thumbs/*` are dropped. Three paths per rule (2 hosts + 3 paths ≤ the ALB's 5 condition values), so 7 paths = THREE rules, priorities 300–302 (was 300–301). `/api/v2/admin/*` and `/ops/*` stay behind `cms_source_cidrs` (rule 320) or the 404 (321). A validation GUARANTEES no public pattern can match `/ops…`, `/api/v2/admin…` or `/api/v1/admin…`: it refuses any pattern whose literal prefix (the text before its first `*` / `?`) starts with one of them, or is a proper prefix of one and is followed by a wildcard (`/api/*`, `/*`, `/api/v2/*`); a fixed regex (never built from the input) reads the prefix, and a second validation allows only the ALB's path-pattern characters (so `/api/v2/*(` is refused). Rule 319 (`files_publishers`: the old `/api/v1/admin/*` from `fm_publisher_cidrs`, `88.20.102.164/32`) is DELETED with its variable — the rebuilt file server has no `/api/v1/admin`; build boxes publish through the public `/api/v2/publish/*` (workspace rule 10). The nginx raw-URI guard of `fm-proxy.conf.example` (a dot segment, `%2e` / `%2f`, `//`) has NO ALB equivalent; the private doors rely on their own credential. |
| `data` | NEW `vod-archive-bucket.tf`: the bucket `gkoi-prod2-vod-archive-127214190346` (us-west-2): every public-access block on, `BucketOwnerEnforced`, SSE-S3, a TLS-only policy, abort incomplete multipart uploads after 7 days, NO expiry, NO versioning (an admin erase must erase), `prevent_destroy`. Not an origin of any CloudFront distribution. Output `vod_archive_bucket`. |
| `compute` | Secrets: `cms/APP_SYNC_SECRET`, `cms/FILES_CLIENT_KEYS_SECRET`, `engine/CONTROL_TOKEN_KEY` created EMPTY; `cms_server_secret_env` maps `APP_SYNC_SECRET` + `FILES_CLIENT_KEYS_SECRET`, `engine_secret_env` maps `CONTROL_TOKEN_KEY` (the api, the worker AND `gkoi-prod2-engine-migrate` — the migrator is `merge(local.engine_api, …)`, the same secrets list). The execution roles' `GetSecretValue` lists follow from the maps (`iam.tf` `exec_apps`), nothing hand-listed. Engine env: `VOD_ARCHIVE_BUCKET` = the data output (api, worker and migrator share one env); `SITE_SERVICE_URL` removed. Engine task roles (`engine-api`, `engine-worker`): `s3:ListBucket` + `GetBucketLocation` on the archive bucket, `Get` / `Put` / `DeleteObject` on its objects. Not in rehearsal mode (no variable, no grant). The plan stops when the data stack has no `vod_archive_bucket` output. FM env: `BOOTSTRAP_ADMIN_EMAIL` from `fm_bootstrap_admin_email` (default `null` = the key is absent = bootstrap closed; `""` and anything zod's `.email()` refuses are refused, they would stop the FM's boot) — **it stays `null` for 1.1.8: the stop does NOT bootstrap the ops console** (below); `PUBLIC_BASE_URL`, `THUMBS_PUBLIC_BASE_URL`, `ASSETS_ORPHAN_SWEEP_MODE`, `ASSETS_AUTO_SYNC_MAX_BYTES` removed. |

Tests (offline, mock provider; both directories were removed on 2026-12-24, see git):
`envs/prod2/edge-alb/tests/site-origin-lock.tftest.hcl` (the tables now pin 300–302 and
no 319; 19 / 28 / 28 rules; new runs: the exact public set and no `/api/v1/admin` rule, `/api/v2/*`, `/o?s/*`, `/*`,
`/ops/api/*`, `/api/v2/admin/sync`, `/api/*`, `/api/v2/*(` refused, near misses allowed) and the new
`envs/prod2/compute/tests/release-118.tftest.hcl` (ten runs: the secrets and their maps incl. the migrator, the archive
env + grants, rehearsal without them, the plan refused without the data output, the bootstrap address set; `""`,
`ops@example.c`, `o!ps@example.com`, `o..ps@…`, `.ops@…` refused).

**Expected plan shape** (estimated from the code — NOT a plan; read the real one row by row)

| Stack | Add | Change | Destroy | Rows |
|---|---|---|---|---|
| `data` | 6 | 0 | 0 | `aws_s3_bucket` + public-access block, ownership, encryption, lifecycle, bucket policy (`vod_archive`) |
| `edge-alb` | 1 | 2 | 1 | `files_public["2"]` created; `files_public["0"]`, `["1"]` updated in place (new path values, same priorities); `files_publishers[0]` (rule 319) DESTROYED — expected, so this apply needs `--allow-destroy` |
| `compute` | 11 | 9 | 8 | 3 secrets; 8 task definitions REPLACED (cms, engine-api, engine-worker, fm-api, fm-worker, the 3 migrators) = 8 add + 8 destroy; services cms, engine-api, engine-worker, fm-api, fm-worker updated (new revision); `aws_iam_role_policy.exec["cms"]`, `["engine"]` and `aws_iam_role_policy.engine["engine-api"]`, `["engine-worker"]` updated. The release pins replace the SAME task definitions, so with the pins the counts stay the same. `ingest_auto_host` is NEVER committed with P7: it is a separate, later compute apply (runbook §5.5, after the media certificates) with its own plan. Replaced task definitions need `--allow-destroy`. |

Anything else in a plan (a bucket or secret DESTROYED, an RDS / EFS / ALB row) = stop and find out why.

**Secrets to create and fill inside the stop** (names only; each ≥ 32 bytes, e.g. `openssl rand -hex 32`):
`gkoi/prod2/cms/APP_SYNC_SECRET` (the prod sync secret made ahead — see the H1 note), `gkoi/prod2/cms/FILES_CLIENT_KEYS_SECRET`,
`gkoi/prod2/engine/CONTROL_TOKEN_KEY`. The compute apply CREATES the three entries empty; the values are put afterwards
and never pass through Terraform. **Put each value WITHOUT a trailing newline** (`--secret-string "$(cat file)"` or
`printf '%s'`, not `file://` of a file that ends in `\n`): the site and the engine use the bytes as they are, and the
pre-made `APP_SYNC_SECRET.prod` file ends in a newline (FM audit H1). Then confirm the site's sync key list shows
`opens: true`.

**Apply order (inside the stop).** The engine migrator needs `CONTROL_TOKEN_KEY`, and the 1.1.8 api AND migrator refuse
to boot without it. The migrate task definition and the execution role's right to read the new secret exist only after
a compute apply, so that apply must come BEFORE the migrators run — with every service still parked, it rolls nothing:

1. The release pins committed (`gkoi-release` for the three repos, the images already in ECR) together with this change.
2. `data` apply (the archive bucket; additive) — first, because compute's plan stops without its output.
3. `compute` apply with `parked_services` = all six (the stop's park, §2): the new pins + P7 — the empty secrets, the
   IAM, the new task definitions and migrators; nothing runs. `edge-alb` apply (the P7 paths) beside it.
4. Put the three secret values (above). Check: none is still empty (an empty ECS secret stops the task).
5. The migrators in the runbook's order (file manager → engine → site) from the generated revisions — no hand-made
   revision. Check: no `FATAL` line in the engine-migrate log.
6. Unpark (`parked_services = []`) and apply `compute` again.

If a hand-made engine migrate revision is used anyway (the 11-18 way: a copy of the last one with the new image), it
must ALSO carry the secret `CONTROL_TOKEN_KEY` → the full ARN of `gkoi/prod2/engine/CONTROL_TOKEN_KEY`, and the
execution role `gkoi-prod2-exec-engine` must already read that ARN — which only the compute apply grants. Without
either, the migrator exits with `FATAL: CONTROL_TOKEN_KEY is required`.

The runbook's §5 order (media images first, the media apply, the boxes, then compute's `ingest_auto_host`) is
unchanged; the `ingest_auto_host` compute apply is a separate, later compute apply (§5.5, after the media
certificates) — never committed with P7.

**The ops console is NOT bootstrapped in the 1.1.8 stop** (decision after the P7 audit). Prod has no route to it, and
while `BOOTSTRAP_ADMIN_EMAIL` is set with no ops admin yet, anything that leaves through the NAT (every ECS task: the
NAT address is in `cms_source_cidrs`) can reach `/ops/auth/bootstrap`. So `fm_bootstrap_admin_email` stays `null` (the
key absent, bootstrap answers 404) and the runbook's §4.1a step 5 is skipped. The access route — an ECS Exec
port-forward to fm-api, or a source-IP rule on the ALB — is an AFTER-RELEASE decision, and the address is set ONLY
together with that route, in the same change.

## The compute stack (`envs/prod2/va-compute`)

> Written for the old `compute` stack in us-west-2 (removed 2026-12-24). `va-compute` is its us-east-1 successor with the same
> services, task shapes and roles. Different today: the secrets are created by `va-secrets`; images come from the **us-east-1**
> registry replica; min / max come from `va-edge-alb`; the site is three services; `fm-web` is off. Prices are us-west-2's of 2026-11.

ECS Fargate (amd64, platform 1.4.0) in the home VPC's private subnets, every task in the SG `gkoi-prod2-ecs-tasks`, no
public IP (ECR, logs, Secrets Manager, SSM through the interface endpoints; S3 through the gateway endpoint; the rest via
the NAT). Every service: min healthy 100 % / max 200 % (a deploy surges, never dips), the circuit breaker with rollback,
ECS Exec on, CPU target tracking at 60 % between min and max. The load-balanced services read min/max from `edge-alb`'s
`services` (raise them THERE); the workers from `worker_capacity` here. All are 1 / 1 today; the CMS stays at max 1
until C16 is proven on two tasks.

| Service | Containers (port) | Size | Notes |
|---|---|---|---|
| `cms` | `cache-init` (one shot) → `server` (8090) → `nginx` (8080 → target group `cms`) | 1 vCPU / 2 GB | EFS access point `/cms-content` at `/data/content`: read-write in `server`, READ-ONLY in `nginx`. A task volume `/data/nginx-cache` shared by both (the server purges what nginx caches); `cache-init` (the nginx image as root) hands it to uid 33 first, because a Fargate task volume starts root:0755. nginx waits for the server to be HEALTHY. |
| `engine-api` | `api` (3000) + `edge` (8080 → target group `engine-api`) | 0.5 vCPU / 1 GB | SPEC-ENGINE-EDGE-SIDECAR-V1. `engine_edge_sidecar = false` = the api alone on 3000 (a rehearsal before the edge image exists). The api trusts only 127.0.0.1 with the edge, the VPC CIDR without it. |
| `engine-worker` | `worker` | 1 vCPU / 2 GB, **60 GiB** ephemeral | The Download MP4 build's scratch is a task volume at `/scratch/vod-build` (`VOD_BUILD_DIR`). Worst case 130 min × 12 Mb/s ≈ 11.7 GB; the build needs ~2.2× ≈ 25.7 GB + the 2 GB reserve ≈ 27.7 GB, plus the image layers on the same disk: 60 GiB = 2× headroom. |
| `fm-api` | `api` (3200 → target group `fm-api`) | 0.5 vCPU / 1 GB | |
| `fm-worker` | `worker` | 0.5 vCPU / 2 GB | compose caps it at 1536 MiB |
| `fm-web` | `web` (80) | 0.25 vCPU / 0.5 GB | NOT in its target group (`fm_web_attach_lb = false`): edge-alb gives it no listener rule, and ECS refuses a target group no load balancer uses. See "fm-web" below. |

`engine-web` (the engine's admin test console) is NOT run: prod runs no engine web today (compose.engine.yml has none).

### Images and tags

`envs/prod2/releases/<repo>.json` (written by `tools/gkoi-release`, committed) pins each image by digest; the stack reads
every file there, and `-var 'images={...}'` (a tag or `sha256:…` per name) overrides one. A task runs
`<account>.dkr.ecr.us-east-1.amazonaws.com/gkoi/<name>@sha256:…` (or `:<tag>`). Until every needed image resolves, the
plan STOPS naming the missing ones (`terraform_data.preflight`); it also stops when the registry stack has no repository
for one (today: `engine-edge`), when a container references a secret the stack does not create, and while an env value
is still `__SET_ME__`. A release = commit the new `releases/<repo>.json`, run the migrator (below), then `compute` apply.

### Secrets: fill before the first task

`va-secrets` creates each `gkoi/prod2/<app>/<NAME>` EMPTY (no version — no value is ever in Terraform state); the
`secrets_to_fill` output lists them. A task whose secret has no value does not start. Fill each once:

```
aws secretsmanager put-secret-value --region us-east-1 --secret-id gkoi/prod2/engine/VAULT_MASTER_KEY --secret-string file://value.txt
```

(from a file you delete afterwards, never on a command line that lands in shell history). One value shared by two apps is
ONE secret: the CMS's `GATEWAY_SHARED_SECRET` IS `engine/GATEWAY_SHARED_SECRET`, its `FILES_SHARED_SECRET` IS
`fm/GATEWAY_SHARED_SECRET`. The engine's and the FM's `POSTGRES_PASSWORD` read their `POSTGRES_APP_PASSWORD` (their
schemas require the admin pair, and the RDS master never reaches a task — it stays RDS-managed). The three Redis URLs are
hand-written: since the no-crossover split (SPEC-PROD-NO-CROSSOVER-V1, 2026-12-17) each points at the product's OWN Valkey
(`gkoi/prod2/<p>/valkey`, key `url`, plus a database number: `engine/REDIS_URL`, `fm/REDIS_URL`,
`cms/RATE_LIMIT_REDIS_URL`, `rediss://`, TLS); a rotation is per product. (The old shared Valkey `gkoi-prod2-valkey` and
its secret `gkoi/prod2/valkey` were retired on 2026-12-18; the hand-written secrets' AWSPREVIOUS versions still hold
its old URLs, which now point nowhere.) The engine edge reads the existing
`gkoi/edge/live-origin` (the ALB's lock reads the same one).

Per app: `cms` DB_PASSWORD, AUTH_ENCRYPTION_KEY, APP_API_SECRET, LABS_SUB_KEY, COMMERCE_PAYOUT_KEY, RATE_LIMIT_REDIS_URL,
SMTP_PASS · `engine` POSTGRES_APP_PASSWORD, REDIS_URL, SESSION_COOKIE_SECRET, VAULT_MASTER_KEY, GATEWAY_SHARED_SECRET,
RELAY_SHARED_SECRET, MK_POOL_READ_SECRET, MK_POOL_API_PASS, PREVIEW_TOKEN_KEY, TWITCH_CLIENT_SECRET, GOOGLE_CLIENT_SECRET,
KICK_CLIENT_SECRET · `fm` POSTGRES_APP_PASSWORD, REDIS_URL, SESSION_COOKIE_SECRET, VAULT_MASTER_KEY, GATEWAY_SHARED_SECRET,
CDN_PRIVATE_KEY_B64 · since 1.1.8 P7 also `cms` APP_SYNC_SECRET, FILES_CLIENT_KEYS_SECRET and `engine` CONTROL_TOKEN_KEY
("1.1.8 release (P7)" above). Optional: `extra_secrets = { cms = ["CMS_LABS_ISOLATION_TOKEN"] }` + `cms_nginx_secret_env`.

Plain env: the defaults are in `env-defaults.tf`; the `*_env` variables are merged on top (one key at a time). The data
addresses (RDS endpoint, buckets, the VPC CIDR) come from state. `__SET_ME__` marks what only the prod box knows (the
CMS DB name/role, `SESSION_COOKIE_NAME` — must equal prod's or everyone is signed out once —, the SMTP set,
`MK_POOL_API_USER`, the platform client ids, the FM's `CDN_KEY_PAIR_ID`): pass them in a git-ignored
`*.tfvars` or `-var`, never a secret. The engine runs `RELAY_REGISTRY_ONLY=1` with NO `RELAY_POOL_INSTANCES`: the media
boxes register their pools (envs/prod2/media); never pass a static list here (the old Lightsail one is dead: those
servers were retired on 2026-11-17).

### Migrate, then update

Migrators run as ONE one-off task BEFORE the service update, never inside every task (the engine and FM migrators take no
lock). Same image and env as the service, and that app's OWN network — compute's `run_task_network_by_app.<app>`
(`cms-migrate` → `cms`, `engine-migrate` → `engine`, `fm-migrate` → `fm`): the shared tasks SG plus the app's product SG,
without which the migrator cannot reach the app's own instance (SPEC-PROD-NO-CROSSOVER-V1):

```
aws ecs run-task --region us-east-1 --cluster gkoi-prod2 --launch-type FARGATE --task-definition gkoi-prod2-engine-migrate \
  --network-configuration 'awsvpcConfiguration={subnets=[…],securityGroups=[…],assignPublicIp=DISABLED}'   # output run_task_network_by_app.engine
aws ecs wait tasks-stopped …; check the container's exitCode = 0 (and its log /gkoi/prod2/ecs/engine-migrate)
# then: compute apply with the new release (the service rolls, surging to 2)
```

The CMS: `gkoi-prod2-cms-migrate` runs `node dist/index.js --migrate` (exit 0 ok · 1 failed · 2 db unreachable · 4 refused
· 5 no ack). A release carrying an `-- update: stop` migration (C17): override the command to
`["node","dist/index.js","--migrate","--enter-maintenance"]`, apply the service, then run it once more with
`["node","dist/index.js","--maintenance=off"]` when every task runs the new build. The CMS boot also migrates (additive files)
— the one-off run makes the order explicit. The FM's `bucket-init` one-shot does not exist here (the bucket and its CORS are
configured outside the app; `S3_CREATE_BUCKET=0`, `S3_MANAGE_CORS=0`).

### Roles

Execution roles, one per app (`/gkoi/gkoi-prod2-exec-{cms,engine,fm}`): `ecr:GetAuthorizationToken` + pull of its own
`gkoi/*` repos, logs to its own `/gkoi/prod2/ecs/*` groups, `GetSecretValue` on exactly the secret ARNs its containers
name. Task roles, one per service (`/gkoi/gkoi-prod2-task-*`), all with the four `ssmmessages` actions (ECS Exec):
`cms` EFS ClientMount/ClientWrite through the content access point; `engine-api` / `engine-worker` the recordings bucket(s)
(`gkoi-beta-vods` + `engine_extra_vod_buckets`), `cloudfront:CreateInvalidation` on vod.gkoi.com's distribution,
`cloudwatch:PutMetricData` in `GKOI/Engine` only, and (1.1.8 P7, not in rehearsal mode) List on the archive bucket
`gkoi-prod2-vod-archive-127214190346` + Get / Put / DeleteObject on its objects; `fm-api` / `fm-worker` the assets bucket `gkoi-beta-files`;
`fm-worker` alone also `cloudfront:CreateInvalidation` on cdn.gkoi.com's distribution (`fm_public_cdn_distribution_id`); `fm-web` and
`migrate` (engine + FM migrators) nothing else. No task role reads Secrets Manager (ECS injects the values through the
execution role; the apps never call it) and no KMS grant is needed (the secrets use the AWS-managed key; both buckets
are SSE-S3).

### TLS to RDS

`PGSSLMODE=require` (encrypted, the certificate NOT verified): no image carries the RDS CA bundle yet, and `verify-full`
needs it (`PGSSLROOTCERT`). Bake the RDS global bundle into the three images, then set `PGSSLMODE=verify-full` +
`PGSSLROOTCERT=<path>` in the `*_env` maps.

### fm-web

The FM admin console is reached through the site's admin mount (`/admin/files-api/**` → the FM API), so nothing routes to
fm-web (off: `fm_web_enabled = false`), and its nginx proxies `/api/` to `fm-api:3200` through Docker's resolver `127.0.0.11` — neither exists on Fargate.
It runs (min 1, ~$9/month) only because the target group exists; `fm_web_enabled = false` removes it.

### Monthly cost at min 1 (us-west-2 Fargate Linux/x86 list: $0.04048 per vCPU-hour, $0.004445 per GB-hour, 730 h)

| Service | Size | ≈ $/month |
|---|---|---|
| cms | 1 vCPU / 2 GB | 36.0 |
| engine-api | 0.5 vCPU / 1 GB | 18.0 |
| engine-worker | 1 vCPU / 2 GB + 40 GB extra ephemeral ($0.000111/GB-h) | 39.3 |
| fm-api | 0.5 vCPU / 1 GB | 18.0 |
| fm-worker | 0.5 vCPU / 2 GB | 21.3 |
| fm-web | 0.25 vCPU / 0.5 GB | 9.0 |
| **Total** | | **≈ $142** (+ 29 secrets ≈ $12, Container Insights, log ingestion; migrators cost seconds) |

### Things to decide / know before the first apply

- **engine-edge:** the registry has no `gkoi/engine-edge` repository and the mikaido buildspec does not build it yet
  (lane B, SPEC-ENGINE-EDGE-SIDECAR-V1). Until both exist, plan with `engine_edge_sidecar = false` or the preflight stops.
  The edge's env names (`EDGE_TLS`, `EDGE_API_HOST`, `EDGE_LIVE_ORIGIN_HOST`, `UPSTREAM`, `REALIP_MODE`, `EDGE_REALIP_FROM`,
  `EDGE_LIVE_ORIGIN_SECRET`) are the spec's — align them with the image.
- **edge-alb's `engine-api` entry** still says port 3000 / health `/api/v1/healthz`. ECS registers the task at the edge's
  8080 (the target group's port is only a default) and the health check follows the traffic port, so it works — and the
  ALB→tasks SG rule for 8080 exists only because the CMS uses 8080 too. Set edge-alb's `engine-api` port to 8080 (and the
  health path to the edge's own, `/healthz` per E3) so the SG rule and the check are explicit.
- **Service to service:** `MIKAIDO_ENGINE_URL` / `FILES_SERVICE_URL` default to the PUBLIC names (CMS → NAT → ALB). That
  works, but costs NAT processing and hides the viewer's address behind the NAT IP on the engine's side. A private path
  (ECS Service Connect / an internal ALB) is not built — decide before P3/P4.
- **Wait for steady state:** off by default (an apply returns once ECS accepted the new task definition); set
  `wait_for_steady_state = true` to have an apply fail on a rollback.
