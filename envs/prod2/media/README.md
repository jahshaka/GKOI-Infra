# `envs/prod2/media` — the GKOI media boxes on EC2 (P5)

PLAN-AWS-MIGRATION-PROD2-V1 §P5. One ASG of ONE EC2 instance per enabled region (`var.media_regions`: usw2 / euc1 /
use1 / apne1 — Tokyo added 2026-11-11, "Adding Tokyo (apne1)" below), each running the media agent, N MediaMTX relay pools and the
regional live origin, and **registering its pools with the engine** (SPEC-ENGINE-DYNAMIC-REGIONS-V1 C1:
`MEDIA_BOX_INSTANCES`, no `RELAY_POOL_INSTANCES` entry). Per the 2026-11-11 gap audit (B3-2/B3-3) the media plane moves
**with** the engine: these boxes are brought up and proven privately first, then ONE window flips engine + FM + media.

State: `prod2/media/terraform.tfstate`. Defaults: all four regions enabled, one box each (three by the P5 ruling; Tokyo
added 2026-11-11, media only).

## What an apply creates

Per enabled region (`modules/media-box`, in that region):

| Resource | Detail |
|---|---|
| ASG `gkoi-prod2-media-<key>` | min / desired / max 1 (validation: max ≤ `max_boxes`, default 1 — one address slot per box; "More than one box per region"); EC2 health; group metrics; a terminate lifecycle hook `drain` (heartbeat 900 s, default CONTINUE); **no instance refresh** (see "Replacing the box") |
| Launch template | Canonical Ubuntu 24.04 amd64 (SSM public parameter), `m6in.xlarge` (operator ruling 2026-12-07, was `m7i.xlarge`: 4 vCPU / 16 GiB, x86 — the images are amd64 — and a 6.25 Gb/s network baseline; "Instance type + network pacing" below), gp3 100 GiB encrypted, IMDSv2 only with **hop limit 2** (the agent's S3 client uses the instance role from inside its container), public IP at launch, user-data = only the config parameter's name |
| Elastic IP | stable address for DNS; the box associates it to itself at boot (`phase eip`) |
| SG `gkoi-prod2-media-<key>` | public: RTMPS tcp 11936 / 21936, WebRTC ICE udp 8189 / 8289 + ICE-TCP tcp 8189 / 8289 (per pool; Q13, the `public_ice_tcp` list — never in `public_tcp`, whose first port is the health check's); private: HLS 18888/28888, WHIP/WHEP 18889/28889, control API 19997/29997 from the engine only (home: the ECS tasks SG; spokes: the home VPC CIDR over peering). NOT open: plain RTMP 11935/21935, 22, 80 — exactly the live Lightsail firewall minus its stray 22/80 |
| SG `…-origin` | 443 from CloudFront's origin-facing prefix list (its own SG: the list weighs ~55 rules); `origin_ingress_cidrs` for a tester; `origin_open_to_world` = the retired Lightsail box's rule |
| IAM role + profile `/gkoi/gkoi-prod2-media-<key>` | SSM core + CloudWatch agent (managed); ECR pull of `gkoi/{media-agent,mediamtx,media-origin}` in its region; `GetSecretValue` on exactly the 5 engine secrets + its region's origin-verify; its own SSM parameter; S3 GET on the box bundle + `mikaido/*/source.zip`; the recordings bucket (the engine task role's object set); `AssociateAddress` on its own EIP (tag-conditioned); its own ASG's lifecycle calls; Route 53 TXT `_acme-challenge.<its 4 names>` only |
| SSM `/gkoi/prod2/media/<key>/config` | the box's whole configuration (no secret values: secrets are named by ARN) |
| Route 53 | A records (TTL 60) → the EIP for the two **rehearsal** names; the two **live** names only with `manage_live_records` (allow_overwrite + `prevent_destroy`) |
| Alarms → the region's `gkoi-ops-alerts` | in-service < min (10 min), CPU > 75 % (15 min), status check (5 min), disk > 80 % |

Once, in us-west-2: the box bundle in `s3://gkoi-build-sources-…/gkoi-infra/media-box/` (stable keys; the config
carries each file's sha256); the Valkey SG rule and the internal-ALB SG rule for the usw2 box (both SG references).

Elsewhere (this P5 work, other stacks): **edge-alb** owns the internal ALB `gkoi-prod2-engine-internal` (+ target
group `gkoi-prod2-engine-api-int`, its SG admitting every peered edge VPC on 3000, the ECS-tasks SG rule) and outputs
`engine_internal`; **compute** registers engine-api's `api:3000` in it (`extra_load_balancers`) and runs the engine with
`RELAY_REGISTRY_ONLY=1` and no `RELAY_POOL_INSTANCES`; **data** admits network's `edge_cidrs` to Valkey by default;
**registry** has `gkoi/ci-nginx` (the media origin's image mirror).

## Design choices

- **Registry mode, no static list.** `MEDIA_BOX_ID = <slug>-<instance id>` (one per INSTANCE: a replacement box never
  inherits a departed box's pool ids — A2/A4 re-claim or end those sessions), pool ids `<box>-p<i>`, its own queue
  `relay-box-<box>`. `MEDIA_BOX_INSTANCES` is rendered on the box from IMDS (private IP = `apiHost`) and the config:
  `publicHost` = the stream host, ports `(i+1)1935/1936/8888/8889/9997` and ICE `8189+100·i` exactly as the live box,
  `liveOriginBase https://live.gkoi.com`, `label` Oregon / Frankfurt / Virginia / Tokyo (the engine's built-in `REGION_LABELS` knows only us-west-2 + eu-central-1;
  the config's `label` wins for every region).
- **How a box reaches the engine (`PORTAL_INTERNAL_URL`).** The agent calls `/internal/**` (publish-auth on every
  publish, ingest heartbeats, session state/health, vod events). The public path cannot carry it: the engine edge
  (ECS sidecar, same `edge.conf.template`) answers `/internal/` with 404. Service Connect serves ECS clients only;
  Cloud Map DNS would need its private zone associated with every peered VPC and has no health gate. Chosen: an
  **internal ALB** (in the edge-alb stack, which owns every load balancer and target group, so no stack reads a
  later one) in the home private subnets, listener :3000 forwarding only `/internal/*` + `/api/v1/healthz` to the
  api container's own port 3000 (404 otherwise). Its DNS name is public DNS → private IPs, so every peered VPC uses it
  with no DNS work; peering traffic between regions is encrypted by AWS; the api authenticates these routes with the
  relay secret only (no source-address rule). `HTTP_KEEPALIVE_MS=55000` < the ALB's 60 s idle timeout (G4/G6).
- **Valkey** (`rediss://`, auth token): the agent reads `gkoi/prod2/engine/REDIS_URL` (the engine's own db /0 — the
  registry and the relay queues live there). Node's trust store accepts ElastiCache's certificate (no
  `REDIS_TLS_CA_FILE`). `REDIS_REQUIRE_NOEVICTION` stays unset (CONFIG is refused on ElastiCache; the parameter group
  enforces noeviction — as compute).
- **Images by digest from the box's own region's ECR** (registry replication, checked 2026-11-11: both digests of
  `gkoi-2026.11.11-1` are in euc1 + use1). `media-origin` is stock nginx with the engine's rendered config: the live
  box's exact image (`nginx:1.27-alpine`, Docker Hub index `sha256:65645c7b…`, amd64) mirrored once into
  `gkoi/ci-nginx:1.27-alpine` (replicated); each region resolves the tag to its digest at plan time (a missing push or
  replica stops the plan). No Docker Hub at boot. `media_origin_image_override` is the emergency escape.
- **The engine's config files** (`pool.yml`, `pool-entrypoint.sh`, `media-live-origin-entrypoint.sh`,
  `media-live-origin.conf.template` — bind-mounted by compose on the live box) come from the SAME release's
  `source.zip` that CodeBuild built the images from, checked against `releases/mikaido.json`'s `source_sha256`. No
  copies in this repo, no drift.
- **Compose** is rendered on the box (`media-bootstrap.sh render`): the live box's `compose.media.yml` +
  `compose.pool-rtmps.yml` + the media-origin profile flattened (same healthchecks, grace periods, ulimits, env split:
  the pools never see the agent's env). Secrets reach containers only through `/etc/gkoi-media/{agent,pool,origin}.env`
  (0600, single-quoted literal values). The resolver secret between nginx and the agent is box-local (generated once).
- **TLS:** Let's Encrypt per hostname by DNS-01 with the instance role (as the live box: `certbot --dns-route53`, ECDSA,
  lineage `/etc/letsencrypt/live/<host>/` — the path MediaMTX and the origin read). All four names of a region (2
  rehearsal + 2 live) are issued at first boot, so the window needs no cert step. Renewal: certbot's own timer
  (`snap.certbot.renew.timer` / Ubuntu's `certbot.timer` / `gkoi-certbot-renew.timer` — "No snap store needed" below) →
  `cert-hook.sh` (origin: `nginx -s reload`; pools: restart only when the box is idle, else an hourly retry — the
  engine's own hook rule). The plan's "wildcard in Secrets Manager" was not needed: per-name DNS-01 works on EC2.
- **The ASG** gives self-healing (a failed box is replaced) and the drain hook; with one EIP per region it is held at
  max 1 and has no instance refresh (a new box would take the address from the live one).
- **First boot comes up by itself** (2026-12-12, after Singapore's mirror 503 and Oregon's connection reset): every
  network step retries with backoff (`retry` / `fetch` / `apt_install` / `ecr_login` in media-lib.sh; AWS CLI + boto3
  in standard retry mode), and the user-data re-runs the whole idempotent fetch + bootstrap 6 times (1 → 15 min apart).
  Still failing: the metric `BootstrapFailed` → alarm `<asg>-bootstrap-failed`, then the box marks itself Unhealthy (the
  ASG replaces it) — unless it holds a Let's Encrypt certificate it issued (no slot cache): then it stays for a human,
  so a replacement loop cannot burn the 5-per-week duplicate-certificate limit. Test: `tools/tests/boot-retry/run.sh`.
- **`roll.sh`** rolls a release IN PLACE over SSM (drain → wait idle → recreate → undrain); a release never replaces
  the instance.

## Apply order (cross-stack)

Every step through the runner, from a clean checkout of the branch/tag (`tools/gkoi-infra-run <stack> plan`, read the
summary, then `apply`). `network`, `observability` are unchanged.

| # | Command | What it creates / changes |
|---|---|---|
| 0 | **by hand:** the nginx mirror push (below) — after step 1 | `gkoi/ci-nginx:1.27-alpine` in us-west-2, replicated to euc1 + use1 |
| 1 | `tools/gkoi-infra-run registry apply` | + ECR repo `gkoi/ci-nginx` (immutable, scan, keep 20; replication covers `gkoi/*`) |
| 2 | `tools/gkoi-infra-run edge-alb apply` | + the internal ALB, its target group, listener :3000 (404 default) + the `/internal/*` + health rule, its SG (ingress 3000 from every `edge_cidrs` VPC, egress to the tasks SG), the tasks-SG ingress 3000 from it; output `engine_internal` |
| 3 | `tools/gkoi-infra-run data apply` | + Valkey ingress 6379 from 10.20.0.0/16 (euc1) and 10.30.0.0/16 (use1) |
| 4 | `tools/gkoi-infra-run compute apply` (maybe `--allow-destroy`, see below) | engine-api gets a second load balancer (`api:3000` → the internal TG); engine env: `RELAY_REGISTRY_ONLY=1` added, `RELAY_POOL_INSTANCES` removed (new task definitions for api / worker / migrate; services stay parked at 0) |
| 5 | `tools/gkoi-infra-run media apply` | the three boxes (per region: ASG + launch template, EIP, 2 SGs, role + profile, SSM config, 2 rehearsal A records, 4 alarms), the bundle objects, the usw2 Valkey + internal-ALB rules |

Order matters: media reads edge-alb's `engine_internal` (its plan STOPS without it) and the ci-nginx digests (STOPS if
not pushed/replicated); compute reads `engine_internal` with `try()` (it still plans if edge-alb has not been applied
yet — it then registers nothing extra). **Step 4 and `load_balancer`:** whether the AWS provider (5.100) updates an
ECS service's load balancers in place or REPLACES the service was not verified offline — read the plan: a replace of
`module.engine_api…aws_ecs_service.this` needs `--allow-destroy` (harmless while parked at 0 tasks; the service name
is kept).

The secrets this stack reads (all eight exist WITH a value — DescribeSecret, 2026-11-11; values not read):
`gkoi/prod2/engine/{REDIS_URL,RELAY_SHARED_SECRET,MK_POOL_API_PASS,MK_POOL_READ_SECRET,PREVIEW_TOKEN_KEY}` and
`gkoi/media/<key>/origin-verify` (32–128 of `[A-Za-z0-9_-]` — the origin entrypoint refuses anything else; plain
string, or set `origin_verify_secret_json_key`). Nothing to fill.

The runner role also needs `s3:PutObject` on `gkoi-build-sources-…/gkoi-infra/media-box/*` (the bundle) — see open
questions.

### The nginx mirror (by hand, once — the orchestrator's role may push `gkoi/ci-*`)

```
R=127214190346.dkr.ecr.us-west-2.amazonaws.com
gkoi-aws ecr get-login-password --region us-west-2 | docker login --username AWS --password-stdin $R
docker pull --platform linux/amd64 nginx@sha256:65645c7bb6a0661892a8b03b89d0743208a18dd2f3f17a54ef4b76fb8e2f2a10   # = nginx:1.27-alpine, the live media box's
docker tag nginx@sha256:65645c7bb6a0661892a8b03b89d0743208a18dd2f3f17a54ef4b76fb8e2f2a10 $R/gkoi/ci-nginx:1.27-alpine
docker push $R/gkoi/ci-nginx:1.27-alpine
# replication takes a minute or two; check both replicas before the media plan:
for r in eu-central-1 us-east-1; do gkoi-aws ecr describe-images --region $r --repository-name gkoi/ci-nginx --image-ids imageTag=1.27-alpine --query 'imageDetails[0].imageDigest' --output text; done
```

(The pushed digest is the amd64 manifest's, not Docker Hub's index digest — the stack resolves the tag, so either is
fine; all three regions must print the same digest.)

## Bring one region up privately and prove it against the ECS engine

1. Apply (all three regions are enabled by default; to go one at a time, set `enabled = false` on euc1 / use1 in a
   tfvars first). The ASG launches; the box bootstraps itself (~5–8 min:
   packages, certs, pulls). Follow it in CloudWatch `/gkoi/prod2/media/<key>/bootstrap`, or over SSM:
   `aws ssm start-session --target <instance>` → `sudo /opt/gkoi-media/media-bootstrap.sh check` (exit 0 = EIP on the
   box, 4 certs, env files, every container healthy, lifecycle watcher up; it prints the agent's `/drain` report).
   **Steps 2–5 are automated:** the rehearsal driver (`envs/prod2/rehearsal/README.md`: the rehearsal switch in
   compute + media, the scratch bucket, `tools/gkoi-rehearsal`) runs them for every region from an ECS task and prints
   PASS/FAIL. The manual version, for digging into a failure:
2. **Registration:** the agent log shows its box id + pools; `redis-cli` (from an ECS Exec shell in engine-api) →
   `SMEMBERS relay:registry:pools`, `GET relay:registry:pool:<box>-p0` (TTL 30 s, re-written every 10 s). With the
   engine unparked (rehearsal: api + worker — compute `parked_services`; `RELAY_REGISTRY_ONLY=1` is compute's default now):
   `GET https://engine.gkoi.com/api/v1/app/regions` through the ALB (`curl --connect-to engine.gkoi.com:443:<alb dns>:443`)
   lists the region with its label and probe host `stream-<key>-p2.gkoi.com`; the engine logs no "dropped registration".
3. **Go-live test:** a test user's relay session on the rehearsal DB (a copy of prod) placed in this region → the
   ingest URL names `rtmps://stream-<key>-p2.gkoi.com:11936/…`; publish to it (the app, or ffmpeg with the session's
   key); the agent's publish hook asks `/internal/relay/publish-auth` through the internal ALB → admitted; the session
   goes live; the api's watch proxy reads HLS from `<private ip>:18888` (proves the private SG path).
4. **Recording:** stop the session; the agent uploads the pieces + playlist to the recordings bucket and posts the
   vod event; the worker finalises it (check the vod row + the objects under its key). The bucket: with `rehearsal =
   true` here AND in compute, the data stack's SCRATCH bucket (`gkoi-prod2-rehearsal-vods-…`, 3-day expiry) — the
   boxes' and the engine's roles then cannot write `gkoi-beta-vods` at all; without the switch it is the LIVE
   `gkoi-beta-vods` (audit B3-7) — do not record there from the rehearsal DB.
5. **HLS via the origin:** `curl -H "X-Origin-Verify: <the region's secret>" https://origin-live-<key>-p2.gkoi.com/r/<key>/live/<sid>/hls/index.m3u8`
   from a CIDR in `origin_ingress_cidrs` (the SG admits only CloudFront otherwise; `rehearsal = true` adds the home NAT,
   so an ECS task / ECS Exec shell can) → 200 while live; without the header
   → 403; an unknown session → 404. (A request through CloudFront needs the window's origin change.)
6. **Drain / lifecycle:** over SSM `docker exec <agent> node -e …/drain` POST → the engine stops placing there; DELETE
   clears it. Optionally set the ASG desired to 0 once: the watcher drains, completes the hook; the registry entry
   expires within 30 s.
7. Re-park the engine services (and turn the rehearsal switch off — `envs/prod2/rehearsal/README.md` step 10). Repeat
   the proof for euc1 and use1.

## The window (engine + FM + media, nobody live)

> **HISTORY — done on 2026-11-11.** The Lightsail servers this section moves away from were RETIRED on 2026-11-17
> (servers and static IPs deleted; `34.212.239.200` and the other old addresses may belong to someone else now).
> Kept as the record of what was done. Do NOT point any record at those addresses and do not try to reach those hosts.

Before: lower nothing (the four live records are TTL 300 already — wait ≥ 5 min after each flip); have the Lightsail IPs
for the rollback (stream.gkoi.com + origin-live-usw2 → `34.212.239.200`, stream-euc1 + origin-live-euc1 → `63.179.228.39`).

1. P3's own steps (dump/restore, compute unparked — the engine already runs registry-only, no static list —
   `engine` / `files` / `origin-live` → the ALB). The Lightsail media agents lose Redis at that moment — expected.
2. Per media region: `serve_live_names = true`, `manage_live_records = true`; apply `media`. The config now names the
   live hosts; the A records `stream[-euc1].gkoi.com` + `origin-live-<key>.gkoi.com` move to the EIP.
3. On each box: `roll.sh` over SSM (re-renders `publicHost`, the pools' RTMPS cert path, the origin's server name; the
   live-name certs were issued at boot). The agent re-registers with the live publicHost within 10 s.
4. CloudFront `live.gkoi.com` (E18952ZBU48RL9, hand-managed): set each region origin's `X-Origin-Verify` to the value
   in `gkoi/media/<key>/origin-verify` (the P5 rotation). Between steps 2 and 4 that region's `/r/<key>/*` answers 403
   (nobody live). **use1:** add an origin `origin-live-use1.gkoi.com` (https-only, TLSv1.2, the header, origin request
   policy `gkoi-live-viewer`) and a behaviour `/r/use1/*` like `/r/usw2/*` before taking traffic there; `stream-use1`
   and `origin-live-use1` are new names, so use1 can use `manage_live_records` any time.
5. Prove: an app go-live per region (RTMPS on `stream*.gkoi.com`), HLS through `live.gkoi.com/r/<key>/…`, a recording
   finalised, a WHEP preview (ICE UDP 8189).
6. Stop the Lightsail media stacks (do not delete; P7 retires them).

## Rollback

- **Before the window** (rehearsal): set `enabled = false` and apply — everything of that region goes (the rehearsal
  names included). Nothing live is touched.
- **In / after the window** (back to Lightsail) — **NO LONGER POSSIBLE since 2026-11-17: the Lightsail servers and
  their addresses are gone; a bad change is rolled back inside AWS (a release revert, below).** The record of the
  old path: the engine itself must go back too (P3's DNS rollback) — the Lightsail
  agents only work against the Lightsail Redis. Then: (1) UPSERT the four live A records to the Lightsail IPs above
  (Route 53 console/CLI); (2) CloudFront origin headers back to the old values; (3) `terraform state rm
  'module.box_<key>[0].aws_route53_record.live["<name>"]'` for each live name; (4) `manage_live_records = false`,
  `serve_live_names = false`, apply. Skipping (3) makes the plan STOP (`prevent_destroy`) instead of deleting a live
  name — on purpose.
- **A bad release:** revert `releases/mikaido.json` (or `var.images`), apply, `roll.sh --drain-wait 60`.

## No snap store needed (2026-11-11)

The first Tokyo box could not reach `api.snapcraft.io` for 15+ minutes (and two game boxes hit the same flakiness that
day), so nothing on a box depends on the snap store any more:

- **user-data** (media + game) no longer uses the AWS CLI at all: the config parameter and the bundle are fetched with
  `python3-boto3` (on Canonical's 24.04 AMI — cloud-image manifest; apt-installed if a future AMI lacks it) with the
  instance role, every file sha256-checked as before.
- **The AWS CLI** (`media-lib.sh` / `game-lib.sh` `ensure_aws_cli`): an `aws` that runs is kept; else the snap (three
  tries, 90 s each); else the pinned v2 zip `awscli-exe-linux-x86_64-2.39.7.zip` (sha256 `707a900f…`, whose PGP signature
  was checked against the AWS CLI Team key FB5D B77F … 475C on 2026-11-11) into `/usr/local/aws-cli` + `/usr/local/bin/aws`.
  Bump `AWSCLI_VERSION` + `AWSCLI_SHA256` together (in BOTH libs).
- **certbot + dns-route53** (`media-lib.sh` `ensure_certbot`): a certbot that lists `dns-route53` is kept; else the snaps;
  else Ubuntu's `certbot` + `python3-certbot-dns-route53` (noble universe 2.9.0, renewed by `certbot.timer`); else a venv
  `/opt/certbot` (certbot + certbot-dns-route53 5.10.0 from PyPI, renewed by `gkoi-certbot-renew.timer`, written here).
  The deploy hook stays `/etc/letsencrypt/renewal-hooks/deploy/gkoi-media` → `cert-hook.sh` (every variant runs it).
  After three failed snap attempts the store counts as down for the rest of the run.
- **The SSM agent**: left alone when running (Canonical's preinstalled snap); started if installed but stopped; a missing
  agent is only a warning.
- **Game boxes:** certbot and the SSM check live in the War Room tool (`ops/warroom-game/bootstrap.sh`, GKOIBuilder_AI),
  which still requires the snaps — not changed here.

## Releases

Commit `releases/mikaido.json` (tools/gkoi-release) → apply `media` (rewrites the config parameter: digests, the engine
`source.zip`, the bundle) → on each box:

```
ids="$(aws autoscaling describe-auto-scaling-groups --region <r> --auto-scaling-group-names gkoi-prod2-media-<key> \
  --query 'AutoScalingGroups[0].Instances[?LifecycleState==`InService`].InstanceId' --output text)"
aws ssm send-command --region <r> --document-name AWS-RunShellScript \
  --instance-ids $ids \
  --max-concurrency 1 --max-errors 0 \
  --parameters 'commands=["/opt/gkoi-media/media-bootstrap.sh apply --only config && /opt/gkoi-media/roll.sh --drain-wait 60"]' \
  --timeout-seconds 7200
```

The IN-SERVICE instance ids, not the ASG tag: with autoscaling (`max_size` > 1) the tag also matches the STOPPED boxes
of the warm pool, which SSM cannot reach (their commands would hang until the timeout and count as errors). A warm box
needs no roll: when it leaves the pool its resume re-reads the config parameter and pulls the current digests before it
joins (below). A box launched while the roll runs gets the new release from its own boot.

`--max-concurrency 1`: with several boxes in a region they roll ONE AT A TIME (each drains while the others take the
streams); `--max-errors 0` stops the rest after a failed roll. With one box it changes nothing.
`roll.sh --dry-run` shows the compose diff first. The roll drains the box (with one box per region, the region takes no
new sessions meanwhile), waits for idle (sessions, recordings uploaded, builds), recreates, undrains; still busy after
the wait → refused (exit 3) and the drain cleared; `--force` cuts the live streams. A change to `box/*` (the scripts)
reaches a running box the same way (every file is sha256-checked against the config).

## Replacing the box / more than one box per region

- **Replacing** (a new AMI, instance type, disk): the launch template changes on apply; the running box is not
  touched. In a quiet hour: drain it (roll.sh's drain, or `set-desired-capacity 0` — the hook drains and lets go),
  then desired 1: the new box takes the EIP (`phase eip` refuses while another instance holds it; it is free once the
  old one terminated, or `GKOI_MEDIA_TAKE_EIP=1`) and registers under its new box id. (With slots: the new box claims
  the first FREE slot — `GKOI_MEDIA_TAKE_EIP` does not apply.)

### Instance type + network pacing (operator ruling 2026-12-07 — code only, applied at the next prod window)

**Every media box moves from `m7i.xlarge` to `m6in.xlarge`** — usw2, euc1, use1, apne1, Singapore (apse1) and every
scale-out slot (`max_boxes > 1` boxes come from the same per-region launch template). `default_instance_type` =
`m6in.xlarge`; no region pins a type (`media_regions.<key>.instance_type` still overrides one). Why: 4 vCPU / 16 GiB as
before, but a **6.25 Gb/s** network baseline (~5 Gb/s usable to the internet) instead of 1.5625 Gb/s — bandwidth binds
before CPU (MEDIA-BANDWIDTH-OPTIONS-2026-12-07; `c6in` was not chosen: 8 GiB).

**TODO — PRECONDITION, NOT YET VERIFIED (AWS read owed):** `m6in.xlarge` must be offered in BOTH of each region's
network AZs (the network stack takes the first two by name: usw2 / euc1 / use1 / apne1 / apse1 — see `network` outputs
`azs`). The ASG spreads over both public subnets; an AZ without the type makes every launch there fail (the ASG then
retries in the other AZ — one AZ, silently). Read before the apply, per region (read-only):
`aws ec2 describe-instance-type-offerings --region <r> --location-type availability-zone --filters Name=instance-type,Values=m6in.xlarge`.
Also before the apply: the On-Demand Standard vCPU quota (unchanged: 4 vCPU per box) and the price per region (table below).
The earlier `m7i.xlarge` offering notes (Tokyo below) do NOT carry over.

**Pacing (every media box, always on — `box/media-bootstrap.sh` phase `sysctl`):** `net.core.default_qdisc = fq` +
`net.ipv4.tcp_congestion_control = bbr` in `/etc/sysctl.d/90-gkoi-media.conf`, `tcp_bbr` + `sch_fq` loaded now and at
boot (`/etc/modules-load.d/gkoi-media.conf`); the primary NIC is re-rooted onto `mq` + `fq` per queue (only while the
box is idle — a fresh box always is; a busy box keeps its qdisc with a warning until its next boot or roll). AWS's own
advice for `bw_out_allowance_exceeded` micro-bursts (fq per flow, BBR paces); **no instance-wide `tc` shaping** (AWS
advises against it). Containers get BBR in namespaces created after the sysctl — i.e. at compose time on a new box.
`media-bootstrap.sh check` prints a `pacing:` line (NIC qdisc, default qdisc, congestion control, every container's)
and fails when one is off.

**Optional per-flow cap, OFF by default:** `fq_flow_maxrate_mbit` (0 = off; 50–5000) puts ONE `fq maxrate <n>mbit`
root on the NIC instead (the research suggests 300) and a `gkoi-media-pacing.service` that re-applies it at every boot.
It caps EVERY outbound flow — recording PUTs, origin fetches, WebRTC/UDP — never the total. Turn it on only if the
load test's `bw_out_allowance_exceeded` before/after says fq + BBR is not enough. Changing the rate on a box already
on it is a `tc change` (nothing dropped); switching it on or off re-roots (idle only, or at boot).

**The switch = a box roll per region, between events** (the launch template changes on apply; the running box is
untouched until replaced — "Replacing" above): one region at a time, in a quiet hour with nobody live there: apply →
drain the old box → desired 1 brings an `m6in.xlarge` box that takes the EIP / its slot and registers →
`media-bootstrap.sh check` exit 0 (including the `pacing:` line) → a scripted go-live + a viewer → the next region.
The pacing script change alone reaches a running box like any `box/*` change ("Releases": roll.sh drains, re-applies,
recreates — so the containers come back on BBR). Owed with the switch: the per-stream baseline (Mb/s out +
RAM per stream) on `m6in.xlarge` from a load test, with the ENA `bw_out_allowance_exceeded` counter before/after pacing.

### More than one box per region (SPEC-MEDIA-MULTI-SERVER-V1 — code 2026-12-07, applied with the operator)

Per region `media_regions.<key>.max_boxes` (1–3, **default 1 = today: no new resource, rule, statement or config
key**; the box scripts' new paths run only when the config carries `slots`). With `max_boxes = n > 1`:

| What | Detail |
|---|---|
| Address slots | slot 1 = today's EIP (`aws_eip.this`, same resource and address — only the tag `gkoi-media-slot=1` is added); slots 2..n = new EIPs `gkoi-prod2-media-<key>-s<k>` tagged `gkoi-media-slot=<k>`. **EIP quota: 5 per region by default** (NAT + media + game use some) — check per region before the apply, raise by request if needed |
| Slot names | `stream-<key>-<k>.gkoi.com` → slot k's address (plain A, TTL 60), one per slot (slot 1 included); on the slot's certificate and in the DNS-01 scope |
| Claim at boot | `phase eip` claims the FIRST FREE slot with `associate-address` **without** `--allow-reassociation` (EC2 refuses a slot another box took since the read — a lost race tries the next slot); no free slot = the boot fails, naming the slots (the ASG max ≤ `max_boxes`, so that is a bug signal). A re-run keeps its slot |
| Config | `slots` (slot, allocation, address, name) + `cert_cache` (bucket, region, prefix) — the slot-1 keys `eip_*` stay |
| IAM | `OwnEip` lists every slot allocation (tag-conditioned as before); `CertCacheList` / `CertCacheObjects`: the cache bucket's `slots/*` only |
| Certificate cache | bucket `gkoi-prod2-media-<key>-certs-<account>` in the box's region (SSE-S3, public access blocked, owner-enforced, TLS-only policy, no versions). ONE lineage per slot named for the slot, carrying {slot name, the stream host `stream-<key>`, the origin host `origin-live-<key>`, `stream.gkoi.com`}. Boot: restore the slot's lineage (+ its ACME account) → renew only within 30 days of expiry → else nothing; a cache miss issues ONCE and saves. A renewal on the box (certbot's timer → `cert-hook.sh`) writes the lineage back. **A scale-up issues nothing** (Let's Encrypt's per-name weekly limits — not re-checked 2026-12-07) |
| Served paths | the pools read `live/<slot name>/` (compose); the origin reads `live/<origin host>/`, which is linked to the slot lineage — on an existing box that already has a real `origin-live-<key>` lineage it is left as it is |
| Health | per slot: TCP on the slot's address (pool 0 RTMPS) AND the alarm `…-s<k>-ingest-not-accepting` (IngestAccepting with `Slot=<k>`: the agent gets `GKOI_MEDIA_SLOT=<k>` and Docker's json-file driver writes it into each line's `attrs`; two new metric filters publish the Slot dimension). The region-wide filters/alarm stay |
| A5 | the box SG reaches itself on the pools' HLS ports (18888 / 28888) — a box's origin proxies a sibling's session |
| Alarms | + `…-box-cpu-high`: a Metrics Insights alarm, `MAX(cpu_usage_active)` per InstanceId of the ASG (GKOI/Media, the CloudWatch agent's per-instance series — dimension set AutoScalingGroupName + InstanceId + cpu **not verified against live metrics**) |
| ASG | `max_size` may go up to `max_boxes` (validation). `instance_refresh` is now possible (the terminate hook drains) — a later step |

**`weighted_dns` (the DNS window step, per region, default false).** Until it is on, the region's names route exactly as
today (the live stream + origin names are plain A records on slot 1; `stream.gkoi.com`'s member is an A record on slot
1 with the region health check) — a second box takes only sessions sent to its slot name. With it on:
`stream-<key>` and `origin-live-<key>` are WEIGHTED records, one per slot (set id `<key>-s<k>`, weight 1, the slot's
calculated health check, `prevent_destroy`): a draining / full / dead box leaves both names by itself and the region
stays while one box accepts; `stream.gkoi.com`'s latency member becomes an ALIAS to `stream-<key>` with
evaluate-target-health (Route 53 Developer Guide, "How health checks work in complex configurations": a latency alias
may target a weighted set) — the same record (set id = key), updated in place. A plain A and weighted records cannot
share a name, so the switch is the 1.1.8 pattern:

1. Apply with `max_boxes = n` (weighted_dns false): slots, names, health checks, alarms, the cache. Read output `multi`.
2. The boxes roll (`roll.sh`, one at a time) onto the new bundle: the slot-1 box is slot 1 by its own address (no move;
   roll.sh does not run `phase eip`), issues its slot lineage once, renders `GKOI_MEDIA_SLOT`, its ICE host + `boxHost`
   (the slot name), the NIC stats and `MEDIA_BOX_FULL=dry-run`. The engine must already accept `boxHost` (ms/engine). Check `…-s1-ingest-not-accepting` is OK.
3. ONE manual Route 53 change batch per region: DELETE the plain `stream-<key>` + `origin-live-<key>` A records,
   CREATE their weighted records (from output `multi`: per slot its address + `health_check_id`, set id
   `<key>-s<k>`, weight 1, TTL 60). Then `terraform state rm` the two `live["…"]` records and `import` the weighted
   ones (import blocks, as `imports-118.tf`), set `weighted_dns = true`, apply: the `stream.gkoi.com` member becomes the
   alias. Without the state rm the plan STOPS on prevent_destroy — on purpose.
4. Only then `max_size` above 1 — that turns on autoscaling (below): the ASG decides the count from then on.

On the box, with slots only (a one-box region's compose + `MEDIA_BOX_INSTANCES` stay byte-identical):
- `MEDIA_BOX_INSTANCES` entries carry **`boxHost` = the slot name** (the engine reaches THIS box by it: `live/` URLs,
  a point's own-pool `/ingest` entry, the ingest probe; engine branch `ms/engine` 0b829700 — optional, absent =
  `publicHost`, which stays the region name). Needs that engine release before a slot region is turned on.
- the pools' **`MTX_WEBRTCADDITIONALHOSTS` = the slot name** (WebRTC ICE reaches this exact box, not the region's name);
- the agent gets the host NIC's sysfs `statistics` directory of the default-route interface read-only at
  `/host/sys/class/net/<if>/statistics` + `MEDIA_AGENT_NET_STATS_DIR` (its `txMbps` / `rxMbps`; no interface found = a
  warning and no NIC figures) and **`MEDIA_BOX_FULL=dry-run`** (a one-box region sets nothing = the engine's default `off`;
  an autoscaled region sets `on` — below).

### Autoscaling (warm pool, policies) — SPEC-MEDIA-AUTOSCALING-AWS-V1 (code 2026-12-08, applied with the operator)

EC2 Auto Scaling decides how many boxes a region runs; the engine only PLACES streams (least-loaded box, the FULL hard
stop, the last-box rule). The engine worker's own box-count logic, its FORCE N and compute's IAM grant for it are removed. A region
autoscales exactly when its **`media_regions.<key>.max_size` > 1** (up to `max_boxes`, i.e. its address slots). The
operator sets the max per region; every default is 1 = today (nothing below exists, the plan shows only the box bundle's
script bytes). Virginia (`use1`) is kept like every enabled region and autoscales only with `max_size` > 1 too.

**The signal: FREE STREAM SLOTS.** Every box's media agent publishes `GKOI/Media` `FreeSlots` (dimension
`AutoScalingGroupName`, every 10 s, StorageResolution 1, one datapoint per 10-s bucket): how many more streams it can
take before its first hard stop (tx 4250 Mb/s, CPU 85 %, memory 90 %), from its 60-s averages and the measured cost of
one stream. FULL, draining or booting = 0; a box whose load is unknown publishes nothing (never "has room"). The engine
side is SPEC E2/E3 — until that agent release runs, no FreeSlots exists and only the safety nets act.

| Per region (max_size > 1) | What |
|---|---|
| `stream_cost` | one stream's tx Mb/s, CPU %, memory % — **placeholders 30 / 0.55 / 0.25 until the spec's V1 measures m6in** |
| `box_base` | an idle box's CPU % / memory % — placeholders 5 / 15 |
| slots_per_box | `floor(min(4250 / tx, (85 − base cpu) / cpu, (90 − base mem) / mem))` — 141 at the placeholders (network binds first). Module output `autoscale` |
| reserve | `max(3, ceil(10 % of slots_per_box))` — 15 at the placeholders |
| **out-slots** | step policy +1: `Sum(FreeSlots)` per 10 s below the reserve in 2 of 3 periods (alarm `…-free-slots-low`; missing = notBreaching) |
| **in-slots** | SIMPLE policy −1, cooldown `scale_in_cooldown` (1800 s): `Sum(FreeSlots, 60 s) / 6` above slots_per_box + reserve for `scale_in_minutes` (30) of 30 minutes (alarm `…-free-slots-high`; missing = notBreaching). A simple policy takes no new alarm until its activity — the terminate hook's drain included — and its cooldown are over: one box at a time |
| safety nets | target tracking, `disable_scale_in`: `ASGAverageCPUUtilization` 80, `ASGAverageNetworkOut` 3.0e10 bytes / 60 s (4 Gb/s — the unit is **not verified**, V2), `mem_used_percent` (CloudWatch agent) 85. They only ADD: when several policies fire the largest capacity wins |
| warm pool | `Stopped`, min 0, no reuse on scale-in, prepared capacity = `max_size`: every free address slot holds a stopped, initialised box — only with `warm_pool = true`, **default false** (an explicit second apply, below; false = cold launches) |
| launch hook `ready` | EC2_INSTANCE_LAUNCHING, heartbeat 1800 s, default **ABANDON** — the box completes it itself (below); a box that cannot get ready is replaced |
| ASG | detailed monitoring (launch template), `default_instance_warmup` 180, `AZRebalance` suspended, **`desired_capacity` no longer managed by Terraform** (an apply would reset a loaded region); `min_size` is the floor — the replacement of the engine's FORCE N (PO 12-08 Q3) |
| IAM | + `FreeSlotsMetric`: `cloudwatch:PutMetricData` with `cloudwatch:namespace = GKOI/Media` |
| alarms | `…-cpu-high` and `…-box-cpu-high` at 85 (the hard stop): the boxes run near 80 by design |

**No scale-in protection** (PO 12-08 Q1): least-loaded placement keeps a stream on every box, so protection would block
every scale-in. Nothing live is cut because the terminate hook DRAINS (the box takes no new stream, its streams run to
their natural end ≤ 70 min inside `drain_max_minutes` 120, then it lets go). A burst above the reserve goes on the
least-loaded box above the line (the last-box rule) while the out alarm adds a box (PO Q2: no go-live hold).

**On the box** (config `.autoscale`: `launch_hook`, `asg_name`, `stream_cost`, `hard_stop`, `clear` — absent = today):
- **warm init** (IMDS `target-lifecycle-state` = `Warmed:*`): every phase, but compose only renders + pulls (no `up`);
  `/var/lib/gkoi-media/warm-ready`; completes `ready` CONTINUE. The ASG stops the box; it keeps its slot EIP.
- **resume** (`gkoi-media-resume.service`, written FIRST in every apply, oneshot at boot → `media-bootstrap.sh resume`):
  on the boot out of the pool (target `InService`, warm-ready) `apply --only config,eip,certs,env,compose,lifecycle` (the
  current config + digests), then `check`: 0 → CONTINUE, else ABANDON. A box stopped before its warm init finished (no
  warm-ready) runs the full apply instead.
- **cold launch** (target `InService` at the first boot): user-data's apply as today, then `check` and the same completion.
- each completion as an in-service box writes `/var/lib/gkoi-media/in-service`: a reboot, `roll.sh` or a hand apply is
  never a launch again. An `apply --only …` never completes the hook.
- **phase eip, no free slot while the launch is pending** (a draining box still holds its slot and the pool refilled):
  wait in 60-s steps, heartbeating `ready`, up to `drain_max_minutes` + 30, instead of failing at once.
- the agent: `MEDIA_BOX_FULL=on`, the six marks (`MEDIA_BOX_FULL_{,CLEAR_}{CPU_PCT,TX_MBPS,MEM_PCT}` = 85/80, 4250/4000,
  90/85), `MEDIA_STREAM_COST_{TX_MBPS,CPU_PCT,MEM_PCT}`, `MEDIA_AGENT_ASG_NAME`, `MEDIA_AGENT_METRICS_REGION` + the NIC
  stats. (The memory marks and the costs are read by the engine's E2/E3 agent; an older agent ignores them.)

**Turning a region on — TWO applies** (an ordering trap, not verified live): the warm pool is a block of the ASG, the
`ready` hook a separate resource created AFTER the group. In one apply the pool's first boxes could launch before the
hook exists — AWS then stops them as soon as they run, before their user-data finished (a box stopped before phase
`resume` wrote its unit would later join as an in-service box that never set itself up). So `warm_pool` defaults to
**false** and turning a region on is:
1. raise `max_size` to n (one commit + apply; `warm_pool` stays false): policies, alarms, the `ready` hook, monitoring,
   the config's `autoscale` object — no warm box yet. **Then roll the region** (Releases, below: `apply --only config`
   + `roll.sh`, one box at a time): the RUNNING boxes only get the new agent env (`MEDIA_BOX_FULL=on`, the marks, the
   costs, the FreeSlots publishing target) only from a roll (they need no resume unit: they never leave a warm pool) — until then they publish no FreeSlots and
   only the safety nets act;
2. then set `warm_pool = true` (a second commit + apply): the pool fills with boxes the hook holds.
(A box in service from before keeps running untouched; it has no in-service mark, so its next REBOOT runs the full
apply + `check` once — compose up is refused while it holds live work, as always. A warm box the ASG takes out of the
pool before its init finished — no warm-ready, no stack running — runs compose + lifecycle before its `check`, so it
is started, not ABANDONed.)

Tests: `modules/media-box/tests/autoscale.tftest.hcl`, the `autoscale_*` / `euc1_autoscale` runs of
`tests/multi.tftest.hcl`, `tools/tests/media-autoscale/run.sh`.

| Cost (list prices from memory, **not read**) | Each |
|---|---|
| a running m6in.xlarge | ~$203/mo usw2 ($0.2785/h) — only while the ASG keeps it |
| a warm (stopped) box | its gp3 100 GiB: ~$8 usw2 / ~$9.5 euc1 / ~$9.6 apne1; no instance hours; its slot EIP (~$3.65) exists anyway |
| detailed monitoring | ~$2.10 per running box |
| FreeSlots publishing | ~$2.63 per running box (6 calls / min) + $0.30 per region (one metric) |
| alarms | ~$0.30 high-resolution out + $0.10 in + three target-tracking alarms (~$0.30) per region |
| example | 5 regions at `max_size` 3, one box running each: 10 warm boxes (~$90) + 5 × ~$4.73 + ~$3.50 ≈ **$118/mo** on top of today's running boxes; each extra running box ~$0.29/h while the load lasts |

### The browser region probe port (`media_probe_port`, default false) — RELEASE GATE

`true` opens tcp/8443 to the world on every box SG and the compose publishes the origin's `/probe` listener
`8443:8444` (SPEC-MEDIA-SCALING-V1 §5.3). **Do not turn it on** until the probe has moved into its OWN small nginx
container (own worker connections / fd limit) or the box has a per-address `connlimit` (§9 addendum: nginx
`limit_conn` does not count idle sockets, so a flood on this port could fill the playback origin's connections).

## Adding Tokyo (apne1) — 2026-11-11

A FOURTH media region: `ap-northeast-1`, key `apne1`, label "Tokyo", ONE `m7i.xlarge` box (then; `m6in.xlarge` since
the 2026-12-07 ruling — its Tokyo AZ offering is NOT yet read, "Instance type + network pacing" above). Streaming only: the game
stack keeps `game_regions.apne1.enabled = false` (its plan stays "No changes").

What this branch changes: `modules/regions` (apne1 enabled → network / registry / observability create their apne1
parts, which were already written behind the flag), this stack (provider `aws.apne1`, `data.aws_ecr_image.origin_apne1`,
`module.box_apne1`, the `apne1` default — rehearsal names first — and `apne1` allowed by the `media_regions` validation),
the tests. `data` and `edge-alb` need NO edit: both read network's `edge_cidrs`, so a re-apply adds 10.40.0.0/16.

**Facts read 2026-11-11 (read-only):** Running On-Demand Standard vCPU quota in ap-northeast-1 = **640** (L-1216C47A; a
request for 64 is `CASE_CLOSED` — not 5: the box's 4 vCPUs fit with room for a game box); nothing runs there (no
instance, ASG, EIP, ECS cluster, log group, peering; only the default VPC 172.31/16); the Canonical 24.04 SSM parameter
resolves there (`ami-0830d2e7c1f17b903`); `m7i.xlarge` is offered in 1a / 1c / 1d (the VPC takes the first two, 1a + 1c);
none of `stream-apne1[-p2]` / `origin-live-apne1[-p2]` `.gkoi.com` exists in the zone; no SNS topic in ap-northeast-1;
the secret `gkoi/media/apne1/origin-verify` does not exist; ECR replication = euc1 + use1 only, no repository in
ap-northeast-1. (`gkoi-aws service-quotas get-service-quota` is DENIED for the orchestrator role — read through the
MCP sign-in.)

**The engine needs nothing** (checked at f997524): `regionSlug("ap-northeast-1")` = `apne1` (`liveOrigin.ts`; no
collision — `validateRegionSlugs` / `screenRegistrations` would drop a clash); there is NO region allow-list (the api
runs `RELAY_REGISTRY_ONLY=1`; a registry-only pool is screened only for a bad region name, a queue/slug owned by
another region); the label comes from the box's `MEDIA_BOX_INSTANCES` entry (`REGION_LABELS` knows only Oregon +
Frankfurt; the instance's own label wins); the HLS path is `liveOriginBase` (`https://live.gkoi.com`) + `/r/apn1/…`;
`/api/v1/app/regions` returns one row per region with a healthy, non-draining box (no cap in the engine; four rows).
No compute variable changes. The CMS needs nothing for streaming (its `GAME_REGION_CODES` already list apne1 — game only).

**READ THIS FIRST — there is no private bring-up any more.** The engine is LIVE. The moment the Tokyo agent registers
(seconds after the box's containers start) `/api/v1/app/regions` offers "Tokyo" to every GKOI Live app, and the apps'
region probe sends nearby streamers there. A drained box is hidden, but a drained box also refuses placement, so it
cannot be tested drained. And while the box serves the REHEARSAL names, CloudFront cannot reach it under the live
origin name: the origin nginx presents the certificate of the name it serves (`server_name` + lineage of
`MEDIA_ORIGIN_HOST`), so an origin `origin-live-apne1.gkoi.com` would fail TLS (502) — viewers of a Tokyo stream would
see nothing. Two ways, pick one BEFORE step 9:

- **Path A (as briefed): rehearsal names first.** The defaults in this branch. CloudFront's new origin then points at
  `origin-live-apne1-p2.gkoi.com` (step 8) and is re-pointed at the switch (steps 12–13). One extra roll + CloudFront edit.
- **Path B (recommended): live names from the first boot.** Both live names are NEW (nothing to take over, as use1):
  in `variables.tf` set `serve_live_names = true` + `manage_live_records = true` on apne1 in the same commit before
  step 9; CloudFront points at `origin-live-apne1.gkoi.com` once (step 8); no steps 12–13, no roll. The test (step 10) is the
  same; the region is public from step 9 either way.

Either way, do steps 1–8 first, so that the region works end to end the moment it appears. If the test fails: drain
it at once (step 10's "stop" line), fix, undrain.

Runner: `tools/gkoi-infra-run <stack> plan` → read the summary → `tools/gkoi-infra-run <stack> apply` (from a clean
checkout of the merged commit). "MCP" = a step the orchestrator role (`gkoi-aws`) may NOT do — run it through the AWS
MCP sign-in (boto3 in `run_script`); every value is created and used inside AWS, never printed.

| # | Step | Expect |
|---|---|---|
| 1 | **MCP — the alerts topic** (below) | `arn:aws:sns:ap-northeast-1:127214190346:gkoi-ops-alerts`, one email subscription (pending until confirmed) |
| 2 | `network` | **+28, 0 change, 0 destroy**: `module.vpc_apne1[0]` (VPC 10.40/16, IGW, 4 subnets, 3 route tables + 4 associations, the IGW route, S3 gateway endpoint, flow log + `/gkoi/prod2/vpc-flow/apne1`, the locked default SG = 18) + `module.peer_apne1[0]` (peering + accepter + 2 options + 6 routes: 10.40/16 in usw2's 3 route tables, 10.10/16 in apne1's 3 = 10). No change to usw2 / euc1 / use1 resources. |
| 3 | `registry` | **+1, 1 change, 0 destroy**: `module.template_apne1[0].aws_ecr_repository_creation_template.this`; `aws_ecr_replication_configuration.this[0]` gains the ap-northeast-1 destination (update in place) |
| 4 | **MCP — ECR backfill** (below): replication copies NEW pushes only | the three images in ap-northeast-1 with the source digests |
| 5 | `observability` | **+6**: `/gkoi/prod2/{media,game}/apne1/{container,syslog,bootstrap}` (30 days; the game ones stay empty). Output `alerts_topic_arns.apne1`. The plan FAILS if step 1 was skipped (`data.aws_sns_topic.alerts` in apne1). |
| 6 | `data`, then `edge-alb` | **+1 each**: `aws_vpc_security_group_ingress_rule.valkey_from_peers["10.40.0.0/16"]`; `aws_vpc_security_group_ingress_rule.engine_internal_spokes["apne1"]` (tcp 3000). Nothing else. |
| 7 | **MCP — the origin-verify secret** (below) | `gkoi/media/apne1/origin-verify` in us-west-2, 64 × `[A-Za-z0-9]` |
| 8 | **MCP — CloudFront** (below): origin `origin-live-apne1` + behaviour `/r/apn1/*` | `InProgress` → deployed; probe → 502 (no box / no DNS yet — expected until step 9) |
| 9 | `media` (Path B: after the two-line edit) | Path A **+29**, Path B **+31**; 0 destroy; all under `module.box_apne1[0]` (ASG, launch template, EIP, 2 SGs + 11 ingress + 1 egress rules, role + policy + 2 attachments + profile, SSM `/gkoi/prod2/media/apne1/config`, 4 alarms, the 2 rehearsal A records; Path B also the 2 live A records `stream-apne1` + `origin-live-apne1` — new names, nothing overwritten). `data.aws_ecr_image.origin_apne1` read. **No change to the usw2 / euc1 / use1 boxes' config, ASG, records, the bundle or the Valkey/ALB rules.** The one tolerated change elsewhere: a launch template update in another region if Canonical's AMI parameter moved since the last apply (no instance refresh — the running boxes are untouched). Anything else = stop. |
| 10 | Bring-up + test (below) | `check` exit 0 on the box; Tokyo in `/app/regions`; the scripted go-live passes |
| 11 | `game` + `compute` plans only | **No changes** (the catalogue flag does not touch them) |
| 12 | Path A only — the records: commit `manage_live_records = true` on apne1; `media` apply | **+2**: `module.box_apne1[0].aws_route53_record.live["stream-apne1.gkoi.com"]` + `["origin-live-apne1.gkoi.com"]` → the EIP (new names, nothing overwritten). The box still serves the rehearsal names; nothing uses the live ones yet. |
| 13 | Path A only — the names: commit `serve_live_names = true` on apne1; `media` apply; the roll (below); at once CloudFront's `origin-live-apne1` domain → `origin-live-apne1.gkoi.com` (step 8, the re-point variant) | media: **1 change** (`aws_ssm_parameter.config`: stream/origin host). Between the roll and the CloudFront edit `/r/apn1/*` answers 502 — do them back to back, in a quiet minute (the roll drains Tokyo while it runs). |

### Step 1 — the alerts topic in ap-northeast-1 (MCP)

The three existing topics were made by hand (P0): policy = CloudWatch / Budgets / EventBridge may publish (source
account), the account root may manage; tag `project=gkoi`; one email subscription. Same here, copied from us-west-2:

```python
src = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts"
dst = "arn:aws:sns:ap-northeast-1:127214190346:gkoi-ops-alerts"
pol = (await call_boto3(service_name="sns", operation_name="GetTopicAttributes", region_name="us-west-2",
                        params={"TopicArn": src}))["Attributes"]["Policy"].replace(src, dst)
t = await call_boto3(service_name="sns", operation_name="CreateTopic", region_name="ap-northeast-1",
                     params={"Name": "gkoi-ops-alerts", "Attributes": {"Policy": pol}, "Tags": [{"Key": "project", "Value": "gkoi"}]})
subs = await call_boto3(service_name="sns", operation_name="ListSubscriptionsByTopic", region_name="us-west-2", params={"TopicArn": src})
n = 0
for x in subs["Subscriptions"]:
    if x["Protocol"] == "email":
        await call_boto3(service_name="sns", operation_name="Subscribe", region_name="ap-northeast-1",
                         params={"TopicArn": t["TopicArn"], "Protocol": "email", "Endpoint": x["Endpoint"]})
        n += 1
result = {"topic": t["TopicArn"], "email_subscriptions_requested": n}
result
```

The address then gets a confirmation mail. **Note:** on 2026-11-11 the email subscription of EVERY existing
`gkoi-ops-alerts` topic (usw2, euc1, use1) is still `PendingConfirmation` — no alarm reaches anyone today.

### Step 4 — the images in ap-northeast-1 (MCP: `ecr:StartReplicationBackfill`)

ECR replicates only images pushed AFTER a destination is configured ("Only repository content pushed or restored to a
repository after replication is configured is replicated" — ECR user guide, Private image replication). The existing
images reach a new destination through a **replication backfill** (one per destination; it copies every image that
matches the CURRENT rules — `gkoi/*`: 17 repos, ~2.2 GB on 2026-11-11 ≈ $0.22/month of replica storage; tags come with
the images, so `gkoi/ci-nginx:1.27-alpine` resolves there). After step 3:

```bash
aws ecr start-replication-backfill --region us-west-2 --registry-id 127214190346 \
  --destination region=ap-northeast-1,registryId=127214190346          # → replicationBackfillId
aws ecr list-replication-backfills --region us-west-2 --registry-id 127214190346   # until COMPLETE (minutes)
# then (gkoi-aws may read ECR):
for r in gkoi/media-agent gkoi/mediamtx gkoi/ci-nginx; do
  gkoi-aws ecr describe-images --region ap-northeast-1 --repository-name "$r" \
    --query 'imageDetails[].[imageDigest,join(`,`,imageTags)]' --output text; done
```

Expect exactly (`releases/mikaido.json` gkoi-2026.11.11-1 + the mirror):
`gkoi/media-agent sha256:0ca2d707ab6dd37ea0b9447322413bfe198d27e523d6a2e810f8f4e0f0313c3a`,
`gkoi/mediamtx sha256:2dfc8522735bfbbe1b3be4eba71074a8e3685a86dfa8ca56e6b80de5bf63afa1`,
`gkoi/ci-nginx sha256:62223d644fa234c3a1cc785ee14242ec47a77364226f1c811d2f669f96dc2ac8 1.27-alpine`.
The media plan resolves ci-nginx by tag in apne1 and STOPS if it is missing; media-agent / mediamtx are pulled by digest
at boot (a missing replica fails the box's `phase pull`, not the plan). The replicas get the creation template of step 3
(immutable, keep 20) only if step 3 is applied BEFORE the backfill.

(Without the backfill API: push a NEW tag of each image in us-west-2 — `batch-get-image` → `put-image` with the same
manifest and a tag such as `<tag>-apne1` — which replicates to every destination; ci-nginx would then need
`media_origin_image_tag` changed for all regions. The backfill is simpler.)

### Step 7 — the origin-verify secret (MCP; the value is generated by Secrets Manager and never printed)

`gkoi/media/{usw2,euc1,use1}/origin-verify` were made by hand in P0: us-west-2, the default `aws/secretsmanager` key,
a plain string, tags `project=gkoi` + `phase`, description "X-Origin-Verify for the <region> media origin …". The origin
entrypoint and edge-alb accept `[A-Za-z0-9_-]{32,128}`; 64 alphanumerics as the others:

```python
pw = await call_boto3(service_name="secretsmanager", operation_name="GetRandomPassword", region_name="us-west-2",
                      params={"PasswordLength": 64, "ExcludePunctuation": True, "IncludeSpace": False, "RequireEachIncludedType": True})
r = await call_boto3(service_name="secretsmanager", operation_name="CreateSecret", region_name="us-west-2", params={
    "Name": "gkoi/media/apne1/origin-verify",
    "Description": "X-Origin-Verify for the ap-northeast-1 media origin (new 2026-11-11)",
    "SecretString": pw["RandomPassword"],
    "Tags": [{"Key": "project", "Value": "gkoi"}, {"Key": "phase", "Value": "P5"}]})
pw = None
result = {"arn": r["ARN"]}
result
```

(CLI, any shell that may: `aws secretsmanager create-secret --region us-west-2 --name gkoi/media/apne1/origin-verify
--description "…" --tags Key=project,Value=gkoi Key=phase,Value=P5 --secret-string "$(aws secretsmanager
get-random-password --region us-west-2 --password-length 64 --exclude-punctuation --no-include-space
--require-each-included-type --query RandomPassword --output text)"`.) Check without printing:
`… get-secret-value … --query SecretString --output text | tr -d '\n' | grep -cE '^[A-Za-z0-9]{64}$'` → `1`.
The box role reads it by ARN (this stack's `data.aws_secretsmanager_secret.origin_verify["apne1"]` — the media plan
STOPS without it); the rehearsal driver gets it as `ORIGIN_VERIFY_APNE1` once the rehearsal stack is re-applied.

### Step 8 — CloudFront `live.gkoi.com` (E18952ZBU48RL9, hand-managed; MCP for the secret read)

Read 2026-11-11: origins `origin-live-usw2` / `-euc1` / `-use1` / `origin-live` (default), each https-only TLSv1.2 with
Origin Shield in its region and a 64-char `X-Origin-Verify`; behaviours `/r/{euc1,usw2,use1}/*` with cache policy
`gkoi-live-hls` (79d102a8…), origin request `gkoi-live-viewer` (a565c3fd…), response `gkoi-live-cors` (8f657904…);
PriceClass_All (Asian edges included). The use1 script (GKOIBuilder_AI `docs/specs/RUNBOOK-AWS-P3-P5-WINDOW.md` §1.7) for
apne1 — `DOM` = `origin-live-apne1-p2.gkoi.com` on Path A, `origin-live-apne1.gkoi.com` on Path B:

```bash
D=E18952ZBU48RL9; DOM=origin-live-apne1.gkoi.com; W=$(mktemp -d); chmod 700 "$W"; cd "$W"
aws cloudfront get-distribution-config --id $D > cf.json; ETAG=$(jq -r .ETag cf.json)
V=$(aws secretsmanager get-secret-value --region us-west-2 --secret-id gkoi/media/apne1/origin-verify --query SecretString --output text)
jq --arg v "$V" --arg dom "$DOM" '.DistributionConfig
  | (.Origins.Items[] | select(.Id=="origin-live-usw2")) as $o
  | .Origins.Items += [ $o | .Id="origin-live-apne1" | .DomainName=$dom
      | .OriginShield={"Enabled":true,"OriginShieldRegion":"ap-northeast-1"}
      | .CustomHeaders.Items=[{"HeaderName":"X-Origin-Verify","HeaderValue":$v}] ]
  | .Origins.Quantity = (.Origins.Items|length)
  | (.CacheBehaviors.Items[] | select(.PathPattern=="/r/usw2/*")) as $b
  | .CacheBehaviors.Items += [ $b | .PathPattern="/r/apn1/*" | .TargetOriginId="origin-live-apne1" ]
  | .CacheBehaviors.Quantity = (.CacheBehaviors.Items|length)' cf.json > new.json
unset V
aws cloudfront update-distribution --id $D --if-match "$ETAG" --distribution-config file://new.json --query Distribution.Status --output text
shred -u cf.json new.json; aws cloudfront wait distribution-deployed --id $D
```

Path A's step 13 (re-point): the same, but `| (.Origins.Items[] | select(.Id=="origin-live-apne1") | .DomainName) = $dom`
instead of the two `+=` blocks (the header stays). Check after the box is up (from anywhere):
`curl -s -o /dev/null -w '%{http_code}\n' https://live.gkoi.com/r/apne1/live/nosuch/hls/index.m3u8` → **404** (origin
reached with the right header, unknown session). 403 = wrong header; 502/504 = DNS / certificate / name mismatch.
(The orchestrator role has `cloudfront:UpdateDistribution` but not `secretsmanager:GetSecretValue`: run it where both are allowed.)

### Step 10 — bring-up and the test

1. The ASG launches; bootstrap ~5–8 min (packages, 4 certs by DNS-01, the cross-region pulls from apne1's ECR, the bundle
   + engine `source.zip` from the us-west-2 bucket — S3 is global, the box has a public IP, no NAT needed). Follow
   `/gkoi/prod2/media/apne1/bootstrap` (ap-northeast-1), or over SSM: `sudo /opt/gkoi-media/media-bootstrap.sh check` → exit 0.
2. The engine: `engine-api` logs show no "dropped registration"; through the app API (a brokered device token)
   `GET https://engine.gkoi.com/api/v1/app/regions` lists `{region: ap-northeast-1, label: Tokyo, probeHost:
   stream-apne1[-p2].gkoi.com, probePort: 11936}`. **From here Tokyo is public.**
3. **The scripted go-live — the rehearsal driver, apne1 only, against the LIVE engine.** It cannot run in rehearsal
   mode (media's `rehearsal = true` is global and refused while any region serves live names; compute's would move the
   live engine onto the scratch bucket). It can run UN-armed for one region:
   - Let the driver reach the origin: in this stack set `origin_ingress_cidrs = ["32.189.104.202/32"]` on apne1 only
     (the home NAT — 443 from it, besides CloudFront) and apply `media` (+1 SG rule).
   - `tools/gkoi-infra-run rehearsal apply --allow-destroy` — the task definition is REPLACED (its `REGIONS` gains
     apne1, the secret `ORIGIN_VERIFY_APNE1`); nothing else should change.
   - `tools/gkoi-rehearsal --only apne1 --force --dry-run` → the RunTask request; add
     `{"name":"SKIP_BUCKET","value":"1"}` to its `containerOverrides[0].environment` (the recording lands in the LIVE
     `gkoi-beta-vods`, not the scratch bucket); run it with an `ecs:RunTask` + `iam:PassRole` credential (MCP) and follow
     the log (rehearsal README step 8). PASS = the session placed in ap-northeast-1 with ingest
     `rtmps://stream-apne1[-p2].gkoi.com:11936`, publishing, LL-HLS through the origin (with and without the header),
     through the engine's watch proxy (Oregon → Tokyo over peering), the recording available, thumbnails, the MP4.
   - It writes to the LIVE engine database: the identity `rehearsal-p2-driver` (JIT account), its brokered devices
     (revoked by the driver), one ended session and its recording in `gkoi-beta-vods`. Delete them after (`DELETE
     /api/v1/vods/:id` as that identity, then the account), and remove `origin_ingress_cidrs` again (apply `media`).
   - Not verified offline: that the un-armed driver still passes the broker routes against the post-window engine
     (it last ran before P3/P4). Alternative: a manual go-live as a real test account with the orchestrator's app-link
     tooling (`mintlink-prod`, GKOIBuilder_AI `scripts/session-tools/`) and a GKOI Live build or ffmpeg to the ingest
     URL the 201 returns, as in the P3 verification; then watch it on the site (`live.gkoi.com/r/apne1/…`).
4. Plus what the driver does not cover: a WHEP preview (ICE udp 8189), a viewer through `live.gkoi.com` (step 8's
   probe with a real session id), the app's own region probe choosing Tokyo from Asia.
5. **Stop line:** any failure → drain at once (hides the region from `/app/regions` within seconds and stops placement):
   over SSM `docker exec <agent> …/drain` POST (README "Bring one region up" step 6), or the engine admin
   `POST /api/v1/admin/media/boxes/<box>/drain {draining:true}`. Undrain after the fix. Full retreat: `enabled = false`
   on apne1 and apply `media` (the rehearsal-name records go; live records on Path B have `prevent_destroy` — the
   Rollback section's `state rm` first).

### Step 13 on Path A — the roll

```bash
aws ssm send-command --region ap-northeast-1 --document-name AWS-RunShellScript \
  --targets Key=tag:aws:autoscaling:groupName,Values=gkoi-prod2-media-apne1 \
  --parameters 'commands=["/opt/gkoi-media/roll.sh --drain-wait 60"]' --timeout-seconds 7200
```

(re-renders `publicHost` = `stream-apne1.gkoi.com`, the pools' cert path, the origin's server name + lineage; the
live-name certs were issued at first boot). Then the CloudFront re-point at once. The orchestrator role may
`ssm:SendCommand`.

### Cost (Tokyo, per month)

Box ~$210 (table above). Elsewhere: flow logs into `/gkoi/prod2/vpc-flow/apne1` (ingestion ~$0.76/GB in Tokyo); the
alarms ~$0.40; ECR replicas ~$0.22 now (+ every future `gkoi/*` image also lands in Tokyo); Origin Shield in
ap-northeast-1 (per-request fee). Traffic (list prices from memory): a recording uploaded Tokyo → the us-west-2 bucket
and the Valkey / internal-ALB calls cross the peering at ~$0.09/GB (APAC inter-region — not the $0.02 of the US/EU
regions): ≈ $0.24 per recorded 6 Mb/s stream-hour; platform relays leave Tokyo at $0.114/GB (first 10 TB; Pricing
API) ≈ $0.31 per platform per stream-hour; EC2 → CloudFront free. **≈ $215/month + traffic**; the four regions ≈
$750/month (the plan budgeted ~$650 for four). Latency: Tokyo → Oregon is ~100 ms per round trip for the publish-auth,
the 5-s heartbeats and the BullMQ calls to Valkey (G4: keep-alive set; G5's regional api would remove it).

## Adding Singapore (apse1) — code 2026-12-07, applied with the next prod release

`ap-southeast-1`, key **`apse1`**, label "Singapore", CIDR **10.50.0.0/16** (the next free /16: usw2 10.10, euc1 10.20,
use1 10.30, apne1 10.40; the rehearsal's 10.250.0.0/24 does not overlap). Media AND game (SPEC-MEDIA-SCALING-V1 §9).
Template = the Tokyo add above (same order, same MCP snippets with `ap-northeast-1`/`apne1` → `ap-southeast-1`/`apse1`).

**The live-origin slug is `aps1`, NOT `apse1`** (orchestrator ruling 2026-12-07). The engine derives it:
`regionSlug("ap-southeast-1")` = area + first letter of the direction + number = `aps1` (mikaido
`server/packages/shared/src/liveOrigin.ts`); `box/media-bootstrap.sh` (`compose_render`) derives the same for
`MEDIA_ORIGIN_SLUG`. Nothing in this repo sets it. So the CloudFront behaviour is **`/r/aps1/*`**, and watch URLs are
`live.gkoi.com/r/aps1/…`. Everything ELSE uses the key: `stream-apse1` / `origin-live-apse1` (+ `-p2`), the box id
`apse1-<instance>`, `/gkoi/prod2/{media,game}/apse1/*`, `gkoi/media/apse1/origin-verify`, `MATCHD_KEY_apse1`,
`game-apse1` / `gw-apse1`. **Mumbai (ap-south-1) would ALSO be `aps1`** — the engine refuses two regions on one slug at
boot (`validateRegionSlugs`). If Mumbai is ever planned, MUMBAI gets an explicit exception in `liveOrigin.ts` + the
bootstrap's sed; Singapore keeps `aps1` (its CloudFront behaviour and any shared watch URL stay valid).

**What is in the code, OFF** (a plan of today's prod is unchanged in every stack):
- `modules/regions`: `apse1` with `enabled = false` — the ONE switch for network / registry / observability.
- provider `aws.apse1` in network, registry, observability, media, game (stats has no per-region providers).
- network `module.vpc_apse1` + `module.peer_apse1` + outputs; registry `module.template_apse1` (replication follows the
  catalogue's `edge_enabled`); observability `module.logs_apse1` + `module.stream_events_apse1` (Q11) + outputs (the
  streaming dashboard's region lines follow the enabled set by themselves).
- media: `data.aws_ecr_image.origin_apse1`, `module.box_apse1`, `local.boxes`, `media_regions.apse1` (`enabled = false`,
  Path B: live names from the first boot), the two key validations. The `ingest_*` settings apply as to every region:
  the box JOINS the `stream.gkoi.com` latency set (+ its health checks, IngestAccepting filters, SRT) — public at once.
- game: `data.aws_ecr_image.game_apse1`, `module.box_apse1`, outputs, `game_regions.apse1` (`enabled = false`, live
  names from the first boot), the validation. `no_snap_store_regions` is NOT extended: Singapore's snap-store reach is
  unknown and `release_tool_snap_free = true` makes the list moot for the current release (re-check if that changes).
- stats: `statd_regions` default UNCHANGED (no enable flag there; adding apse1 creates `MATCHD_KEY_apse1` EMPTY and
  statd's task would not start until it is filled) — step S below adds it.
- Tests: media `singapore_off_by_default` / `singapore_needs_the_catalogue` / `singapore_enabled`; game the same three;
  stats `singapore_statd_region`; observability's mock provider.

**Outside this repo, before the box goes up:** the CMS's `GAME_REGION_CODES` + names + `GROUP_PREFERENCE` (a new SE Asia
group) and the prod setting `labs.game_regions` (site branch); the War Room is told (it reads `/api/v1/labs/regions`);
the engine needs nothing (registry-only; label from the box's instance entry). GKOI Live needs no release.

| # | Step | Expect (ESTIMATES from the Tokyo add + what landed since — read the real plan, anything else = stop) |
|---|---|---|
| 0 | One commit: `modules/regions` apse1 `enabled = true`; `media_regions.apse1.enabled = true`; `game_regions.apse1.enabled = true` (or keep game for later) | — |
| 1 | **MCP — the alerts topic** in ap-southeast-1 (Tokyo step 1, `ap-southeast-1`) | `arn:aws:sns:ap-southeast-1:127214190346:gkoi-ops-alerts` + email subscription |
| 2 | `network` | **~+28, 0 change, 0 destroy**: `module.vpc_apse1[0]` (VPC 10.50/16 …, flow log `/gkoi/prod2/vpc-flow/apse1`) + `module.peer_apse1[0]` (10.50/16 in usw2's route tables, 10.10/16 in apse1's). No change to the other four regions. |
| 3 | `registry` | **+1, 1 change**: `module.template_apse1[0]…creation_template`; `aws_ecr_replication_configuration.this[0]` gains ap-southeast-1 |
| 4 | **MCP — ECR backfill** to `region=ap-southeast-1` (Tokyo step 4) | `gkoi/media-agent`, `gkoi/mediamtx` at `releases/mikaido.json`'s digests, `gkoi/ci-nginx:1.27-alpine`, `gkoi/warroom-game` at the game release digest |
| 5 | `observability` | **~+6 log groups** `/gkoi/prod2/{media,game}/apse1/{container,syslog,bootstrap}` **+ 9 metric filters** `gkoi-prod2-stream-apse1-*` (Q11); the dashboard `gkoi-prod2-streaming-event` UPDATES (apse1 lines + one ENA widget). Plan FAILS if step 1 was skipped. |
| 6 | `data`, then `edge-alb` | **+1 each**: `valkey_from_peers["10.50.0.0/16"]`; `engine_internal_spokes["apse1"]` (tcp 3000) |
| 7 | **MCP — the origin-verify secret** `gkoi/media/apse1/origin-verify` (Tokyo step 7; description "…ap-southeast-1…") | 64 × `[A-Za-z0-9]` in us-west-2 |
| 8 | **MCP — CloudFront** E18952ZBU48RL9 (Tokyo step 8 with `DOM=origin-live-apse1.gkoi.com`, origin Id `origin-live-apse1`, `OriginShieldRegion` `ap-southeast-1`, **`.PathPattern="/r/aps1/*"`**) | deployed; probe `https://live.gkoi.com/r/aps1/live/nosuch/hls/index.m3u8` → 502 until step 9, **404** after |
| S | stats: `statd_regions` += `"apse1"` (commit); `stats` apply; fill `gkoi/prod2/stats/MATCHD_KEY_apse1` (64 hex) BEFORE statd rolls — the SAME bytes the apse1 matchd box reads (game stack `stats_key_secret_prefix` + `apse1`) | +1 secret, statd task definition replaced (STATD_REGIONS + the key file). Before the game apply (step 10): the game plan STOPS without the secret. |
| 9 | `media` | Tokyo's Path B +31 **plus** what 1.1.8 added per region (the latency record `stream.gkoi.com` set id `apse1`, its health checks, the IngestAccepting filter + alarm, the SRT SG rules, the cert-renewal alarm) — all under `module.box_apse1[0]`; `data.aws_ecr_image.origin_apse1` read. No change to the other boxes beyond a tolerated AMI launch-template bump. |
| 10 | `game` | everything under `module.box_apse1[0]` (game) + `data.aws_ecr_image.game_apse1`; reads `MATCHD_KEY_apse1`. No change to the other game boxes. |
| 11 | Bring-up + test (Tokyo step 10 with `apse1`; the watch path is `/r/aps1/…`) | `check` exit 0; "Singapore" in `/app/regions`; scripted go-live passes; a viewer through `live.gkoi.com/r/aps1/…` |
| 12 | `compute` plan only | **No changes** |

**Q13 (ICE over TCP, `q13/ice-tcp` 84475a7 — not on main):** it adds ports to the media box's SG in `modules/media-box`,
so apse1 gets them with every other region once it lands; nothing apse1-specific to add (re-check the module diff then).
**Cost:** a Tokyo-class box (~$215/month + traffic at m7i; more at `m6in.xlarge` — Singapore's price and AZ offering NOT yet read; APAC inter-region peering ~$0.09/GB as Tokyo) + a game box.

## The one ingest address + SRT (1.1.8)

GKOIBuilder_AI `docs/specs/SPEC-ONE-INGEST-ADDRESS-V1.md` (§14 is binding), its audit (B4 certificates, B5 the DNS swap)
and `docs/runbooks/PROD-118-STOPPED-RELEASE-DRAFT.md` §5. **Applied ONLY inside the 1.1.8 stopped release, on the
operator's go** (operator 2026-11-25: no AWS change ahead of the release). Every variable below DEFAULTS TO TODAY: with
all of them at their defaults a plan changes nothing but the box bundle's script bytes (`aws_s3_object.bundle` + the
`bundle.files` hashes inside each `/gkoi/prod2/media/<key>/config` — the boxes behave exactly as before; the new
bootstrap code only runs on config keys that are absent at the defaults).

| Variable (media unless named) | Default | 1.1.8 value | What it does |
|---|---|---|---|
| `ingest_regional_stream_hosts` | `{}` | `{ usw2 = "stream-usw2.gkoi.com" }` | Oregon's stream host (registered `publicHost`, WebRTC `MTX_WEBRTCADDITIONALHOSTS`, the RTMPS lineage) becomes `stream-usw2`; + its A record → Oregon's EIP. `stream.gkoi.com` stays a managed plain A record (→ Oregon) until the swap. |
| `ingest_auto_host` | `""` | `stream.gkoi.com` | every box's stream lineage gets the name as a 2nd SAN (one lineage, named for the box's stream host, `-d <regional> -d stream.gkoi.com --expand`; the bootstrap compares the certificate's NAME SET and re-issues on a difference, then restarts the idle pools); DNS-01 IAM scope + the name; agents: `INGEST_AUTO_HOST`, `INGEST_ACCEPTING_METRIC=1`; per region: 2 metric filters → `GKOI/Media IngestAccepting`, the alarm `gkoi-prod2-media-<key>-ingest-not-accepting` (60 s, 2 of 3, missing = breaching), 3 Route 53 health checks (TCP pool-0 RTMPS 11936 10 s × 3 from 3 checker regions; CLOUDWATCH_METRIC on the alarm, insufficient data = unhealthy; CALCULATED = both) |
| `ingest_srt` | `false` | `true` | udp 18890 / 28890 open to the world on every box; compose publishes each pool's `:8890/udp` there; each pool registers `publicSrtPort` (the pools' SRT listener is already on: `pool.yml` `srt: yes`, the patched `+gkoi` MediaMTX) |
| `ingest_geoip_country_file` | `""` | `/app/geoip/dbip-country-lite.csv` | `GEOIP_COUNTRY_FILE` of every agent. The file is IN THE MEDIA-AGENT IMAGE (engine repo, below) — this stack only names the path |
| `cert_renewal_alarms` | `false` | `true` | per box: a metric filter on `…/bootstrap` (certbot's log ships there) for `Failed to renew certificate` / `All renewals failed` / the bootstrap's `certbot could not (re-)issue`, and the alarm `…-cert-failure` (≥ 1 in an hour) |
| `ingest_auto_latency_records` | `false` | `true` AFTER the swap | the four latency records of `stream.gkoi.com` (`module.box_<key>[0].aws_route53_record.auto[0]`, prevent_destroy); the plain record leaves Oregon's live map |
| compute `ingest_auto_host` (+ `ingest_auto_rtmps_port` 11936, `ingest_auto_srt_port` 18890) | `""` | `stream.gkoi.com` | the api / worker / migrator env `INGEST_AUTO_HOST`, `INGEST_AUTO_RTMPS_PORT`, `INGEST_AUTO_SRT_PORT` (a registry-only engine hands out no `auto` without the explicit ports) |

**The country file (engine repo, BEFORE the release build).** `infra/docker/media-agent.Dockerfile`, runtime stage:
the DB-IP "IP to Country Lite" CSV of the month at `/app/geoip/dbip-country-lite.csv` — plain CSV, NOT the `.gz`
(the agent reads text; `geoCountry.ts`). Either commit the `.csv.gz` (≈ 5 MB) and gunzip it in the build stage, or
`ADD --checksum=sha256:<…> https://download.db-ip.com/free/dbip-country-lite-2026-11.csv.gz` + gunzip (pinned checksum,
no network at boot). CC-BY 4.0: the attribution line is the website's admin view's. Chosen over an S3 object fetched at
boot because the spec puts it in the image (§14.12 f), it needs no IAM / bootstrap / upload step here, and the image is
rebuilt every release anyway (the monthly refresh rides a release). A missing file is harmless: one error line, every
country unknown.

### Before the day (read-only — the gkoi-orchestrator role may run these)

- The metric filter's regex constructs on REAL Docker-wrapped container lines (`logs:TestMetricFilter` is denied to the
  role; `FilterLogEvents` takes the same pattern syntax). Checked 2026-11-25 on usw2, 2 h window: 
  `gkoi-aws logs filter-log-events --log-group-name /gkoi/prod2/media/usw2/container --filter-pattern '{ $.log = %RTMPS\W{3}conn\D% }' --start-time <ms> --query 'length(events)'`
  → **1440** (the pool's `[RTMPS] [conn …` lines: the `$.log` JSON term, `\W{n}` and `\D` are accepted and match);
  the control `%RTMPS\W{4}conn\D%` → **0**; the two `IngestAccepting` patterns are accepted (0 matches — no agent emits
  the line yet). The exact patterns against the agent's line (decoded `$.log`) were checked with `grep -P`: value-1
  pattern matches only the value-1 line, value-0 only the value-0 line. Re-run the first two lines the day before.
- `aws route53 list-resource-record-sets --hosted-zone-id Z07245612XI342WI698UZ --query "ResourceRecordSets[?Name=='stream.gkoi.com.']"`
  → ONE plain A, TTL 60, `32.188.243.42` (what the swap's DELETE must match); `list-health-checks` → only www's.
- Nobody digs `stream-usw2.gkoi.com` before step 1 (an NXDOMAIN is cached for 900 s).

### Order inside the stop (everything is down; runbook §5)

**The 1.1.8 IMAGES are rolled FIRST** (runbook §4.2: `releases/mikaido.json` → media apply → `roll.sh` on every box,
pools + agents healthy). This infra apply and its roll come AFTER, as their own commit, apply and roll — never in the
same apply as the image bump (a failed certificate must not hold the new images back). During the stop nothing is in
the latency set yet, so the rolls may pass `--dns-drain-wait 0` (roll.sh otherwise stays drained 300 s on a box whose
config names the automatic host — the planned-drain rule for later releases).

| # | Step | Check (each must pass before the next) |
|---|---|---|
| 1 | Commit the five media values above (NOT `ingest_auto_latency_records`); `tools/gkoi-infra-run media plan` — expect **41 to add, 12 to change, 0 to destroy** (review plan 2026-11-25): per region 10 = 2 SRT SG rules, 3 metric filters (accepting 0 / 1, cert failure), 2 alarms, 3 health checks; + `module.box_usw2[0].aws_route53_record.live["stream-usw2.gkoi.com"]`; in place: the 4 config parameters, the 4 box policies (DNS-01 scope), 3 bundle objects (`cloudwatch-agent.json.tmpl` — main's own pending change — `media-bootstrap.sh`, `roll.sh`), `terraform_data.preflight` (if the image apply already shipped this branch's bundle, the bundle objects drop out of the change count). Anything destroyed = stop. Then `apply`. This also creates `stream-usw2.gkoi.com` (A → Oregon's EIP). | `for r in 1.1.1.1 8.8.8.8 9.9.9.9; do dig +short @$r stream-usw2.gkoi.com; done` → `32.188.243.42` three times (do NOT dig it before it exists: the zone caches NXDOMAIN for 900 s). `aws ec2 describe-security-group-rules --region <r> --filters Name=group-id,Values=<box sg> --query "SecurityGroupRules[?IpProtocol=='udp'].[FromPort,CidrIpv4]"` → 8189, 8289, **18890, 28890** |
| 2 | Roll **Oregon FIRST** (its WebRTC host and certificate change): `roll.sh --drain-wait 60 --dns-drain-wait 0` over SSM (README "Releases"; the roll's output also lands in …/bootstrap, where the cert-failure filter reads it). Phase certs issues the `stream-usw2.gkoi.com` lineage with both names, then the pools come up on it. | on the box `media-bootstrap.sh check` → `cert: stream-usw2.gkoi.com names stream-usw2.gkoi.com stream.gkoi.com` and exit 0. From outside: `openssl s_client -connect 32.188.243.42:11936 -servername stream.gkoi.com </dev/null 2>/dev/null \| openssl x509 -noout -ext subjectAltName` → `DNS:stream-usw2.gkoi.com, DNS:stream.gkoi.com` (both names); `nc -vz stream-usw2.gkoi.com 11936` → open |
| 3 | Roll euc1, then use1, then apne1 — ONE box at a time, the same `roll.sh` line (each re-issues its lineage with `stream.gkoi.com` by DNS-01; four boxes write the same `_acme-challenge.stream.gkoi.com` TXT name — one at a time avoids the collision; Let's Encrypt's duplicate limit is 5 / week per exact name set, and every set differs) | the same `check` + `openssl s_client -connect <EIP>:11936 -servername stream.gkoi.com …` → `DNS:stream-<r>.gkoi.com, DNS:stream.gkoi.com`; SRT: the pool's registry entry carries `publicSrtPort` (`redis-cli GET relay:registry:pool:<box>-p0` from an ECS Exec shell) |
| 4 | The health checks — STABLE, not one reading. The alarms start `INSUFFICIENT_DATA` → `ALARM` (missing data = breaching) and turn `OK` once the agents log `IngestAccepting` 1; then wait until each region has been `OK` with NO state change for **30 minutes**, before the swap | per region: `aws cloudwatch describe-alarms --region <r> --alarm-names gkoi-prod2-media-<key>-ingest-not-accepting --query 'MetricAlarms[0].StateValue'` → `OK` AND `aws cloudwatch describe-alarm-history --region <r> --alarm-name gkoi-prod2-media-<key>-ingest-not-accepting --history-item-type StateUpdate --start-date "$(date -u -d '-30 min' +%FT%TZ)" --query 'length(AlarmHistoryItems)'` → `0`; and for each of the three ids of the region (`auto`, `auto_accepting`, `auto_tcp` — the calculated one is in `terraform output -json ingest`): `aws route53 get-health-check-status --health-check-id <id> --query 'HealthCheckObservations[].StatusReport.Status'` → `Success` from EVERY checker. `ALARM` = read the agent's `ingest accepting` line's `reasons` (CloudWatch …/container) |
| 5 | compute: commit `ingest_auto_host = "stream.gkoi.com"`; `tools/gkoi-infra-run compute plan` → only the engine task definitions (+ 3 env values) and their services; apply. AFTER the media agents (the engine env example's deploy order). | `healthz`; a stream key's lists carry `auto` first (`stream.gkoi.com:11936` / `:18890`) |
| 6 | The DNS swap: `terraform output -json ingest > ingest.json` (media) → `tools/gkoi-one-ingest-dns-swap ingest.json` PRINTS the checks, the ONE change batch (DELETE the plain A + CREATE the four latency records), the `terraform state rm` + four `terraform import` lines, and the rollback batch. Submit the batch (write credentials), then the state lines from the commit that sets `ingest_auto_latency_records = true`; `gkoi-infra-run media plan` → no record created or destroyed | `for r in 1.1.1.1 8.8.8.8 9.9.9.9; do dig +short @$r stream.gkoi.com; done` → ONE address each, one of the four EIPs: the region nearest THAT RESOLVER (or the client subnet it forwards) — from Europe Frankfurt's `3.123.247.53`, not Oregon's; it proves the latency set answers, not which region. The per-region proof: `aws route53 test-dns-answer --hosted-zone-id Z07245612XI342WI698UZ --record-name stream.gkoi.com --record-type A --resolver-ip 198.51.100.1 --edns0-client-subnet-ip <a German / a US-East / a US-West / a Japanese address>` → euc1 / use1 / usw2 / apne1's EIP; the health checks still green |
| 7 | Oregon's old one-name lineage: over SSM on the usw2 box `certbot delete --non-interactive --cert-name stream.gkoi.com` (nothing reads it since step 2; it would otherwise keep renewing). Not on any other box (they never had it) | `certbot certificates` lists `stream-usw2.gkoi.com` (Domains: `stream-usw2.gkoi.com stream.gkoi.com`) and no `stream.gkoi.com` lineage; `media-bootstrap.sh check` exit 0; `openssl s_client -connect 32.188.243.42:11936 -servername stream.gkoi.com …` still shows both names |
| 8 | The prod proof (spec §10) + the operator's VPN pass | the admin "Ingest accuracy" view |

**Renewals of the shared name.** Every box's lineage carries `stream.gkoi.com`, so every renewal writes the TXT record
`_acme-challenge.stream.gkoi.com`. Two boxes renewing in the same minute can fail ONE validation (each replaces the
other's value); the next certbot timer run (twice a day, 30 days before expiry) heals it, and the `…-cert-failure`
alarm reports the failed run. No action unless the alarm repeats for days.

**When a certificate does not issue** (DNS-01 refused, rate limit, Let's Encrypt down): phase certs stops the roll
BEFORE env / compose, so that box keeps running its previous containers (old lineage, old names; the 1.1.8 images are
already on it — they were rolled first). That is NOT a resting state: `cert_sans` stays in the box's config, and phase
certs would die again on EVERY later roll, before env / compose — the box could never take new images. So the
automatic address is turned OFF for this release, on both sides, at once:
1. media: `ingest_auto_host = ""` — and, if it was **Oregon's** new lineage that failed, also
   `ingest_regional_stream_hosts = {}` (Oregon keeps serving `stream.gkoi.com` on its existing lineage, as today);
   `ingest_srt` / GeoIP / the cert alarms may stay. Commit, `gkoi-infra-run media plan` (the health checks, accepting
   filters and alarms are DESTROYED — `--allow-destroy`; nothing else), apply;
2. re-roll EVERY box that already took the new config (`roll.sh --drain-wait 60 --dns-drain-wait 0`), so the configs
   no longer carry `cert_sans`; `media-bootstrap.sh check` exit 0 on each;
3. compute `ingest_auto_host = ""` (the api lists no `auto`) — or never set it, if step 5 was not reached;
4. no DNS swap: `stream.gkoi.com` stays the plain record → Oregon; the regional names carry the release.
A box that already re-issued its lineage with both names keeps a valid certificate either way (the extra name is
harmless). The `…-cert-failure` alarm and
`/var/log/letsencrypt/letsencrypt.log` (→ CloudWatch …/bootstrap, stream `<instance>-certbot`) say why. Retry
later, one box at a time; `acme_staging = true` proves the DNS-01 path without spending the weekly limit.

**When a pool's ports ever change** (SRT added now; a pool count or port formula later) — the engine audit's rule: the
engine compares every region's first pool against the automatic ports, so a stale registry entry with the old ports
keeps `auto` out of the lists. Clear the box's old registry entries (`DEL relay:registry:pool:<box>-p<i>` +
`SREM relay:registry:pools …`, or let them lapse: TTL 30 s once the old agent is gone — in the blackout they lapse on
their own) or set the explicit `INGEST_AUTO_*_PORT` (compute). And `pool_count` must stay ≥ 1 with pool 0 on 11936 /
18890 in every region (the automatic entry is pool 0's port everywhere — spec §14.4).

**Costs** (list prices from memory): 12 Route 53 health checks (4 TCP fast-interval ≈ $2 + 4 alarm-based + 4
calculated ≈ $0.50–1 each) + 8 alarms ≈ **$10–15 / month**; the TCP checks open ~1 connection per checker every 10 s on
pool 0 — two RTMPS log lines each (`opened` / `closed: EOF`) shipped to …/container (≈ tens of MB / month per box).

**Not verified without a write** (the rehearsal / the day): the two `IngestAccepting` filters against a LIVE agent line
(the regex constructs were proven on live Docker-wrapped lines with `FilterLogEvents` — "Before the day" — and the exact
patterns against the agent's line format from the engine code with `grep -P`; `TestMetricFilter` is denied to the role); certbot's `--expand` on an existing ECDSA one-name lineage non-interactively; the regex-filter quota (5 per log
group — `DescribeMetricFilters` is denied to the orchestrator role, so existing filters were not listed); Route 53's
alarm-check timing end to end (spec §5: 2–4 min + TTL); that no other session queries `stream-usw2` before step 1.

### Review plan (2026-11-25, read-only — `-refresh=false -lock=false`, no saved plan)

The orchestrator role cannot read some data sources (the AMI parameter, the CloudFront prefix list, the secrets'
resource policies) nor refresh the roles / objects, so the plans ran with `-refresh=false` on a scratch copy whose
unreadable data sources were pinned to the values the last apply recorded (ids / ARNs). They show what the CODE
changes against the state, not live drift. Defaults: media **0 / 12 / 0** (origin/main itself: 0 / 10 / 0 — its
`cloudwatch-agent.json.tmpl` bundle object and the four config parameters are an unapplied main change; the four box
policies show as updates only because their document is "read during apply"); this branch adds only
`aws_s3_object.bundle["media-bootstrap.sh"]` and `["roll.sh"]`. compute: **No changes** (main and branch). Feature on
(before the swap): media **41 / 12 / 0** (above); compute `ingest_auto_host` on: **3 / 2 / 3** — the three engine task definitions
(api, worker, migrate) are REPLACED (task definitions are immutable: a new revision, the old one deregistered — every
env change looks like this; `--allow-destroy`) and the two services updated in place. With
`ingest_auto_latency_records = true` and no state operation the plan STOPS on prevent_destroy of
`live["stream.gkoi.com"]` — as designed (step 6 first).

## Validate (offline)

Autoscaling (2026-12-08): `modules/media-box/tests/autoscale.tftest.hcl` (from `modules/media-box`), the `autoscale_*` /
`euc1_autoscale` runs at the end of `tests/multi.tftest.hcl` (same copy-without-`imports-118.tf` recipe as below), and
`tools/tests/media-autoscale/run.sh` (warm init, resume, cold launch, the slot wait, the agent env; stubbed IMDS / AWS
CLI / docker).

m6in + pacing (2026-12-07): `tools/tests/media-pacing/run.sh` (the sysctl file, the NIC re-root onto fq per queue, the
idle / boot guard, the optional maxrate root + its boot unit, `check`'s pacing line; stubbed tc / sysctl / systemctl) and
the runs `m6in_and_pacing_defaults` / `fq_maxrate_*` at the end of `tests/multi.tftest.hcl`.
Multi-server (2026-12-07): `modules/media-box/tests/slots.tftest.hcl` (from `modules/media-box`), `tests/multi.tftest.hcl`
(`terraform test -filter=tests/multi.tftest.hcl` on a copy of this stack WITHOUT `imports-118.tf` — its import blocks and
`plan.tftest.hcl`'s `live_records_plan` are red under mocks on main), and `tools/tests/media-slots/run.sh` (the slot
claim + certificate cache + compose render, stubbed AWS CLI / certbot / IMDS).
`terraform fmt -check`, `validate` (`init -backend=false`) and `terraform test` (tests/plan.tftest.hcl: mock providers,
no AWS call — three regions, the default four, Tokyo's defaults + its live-name switch, an unknown region key, a bad pool
count, the live-records switch, the rehearsal switch; the runs share one state, so their ORDER matters — see the file) in `hashicorp/terraform:1.9`;
`shellcheck -x` over `box/*.sh` (and the rendered user-data) in `koalaman/shellcheck`.

## Cost (on-demand list prices from memory, per month, one box per region)

| Item | usw2 | euc1 | use1 | apne1 |
|---|---|---|---|---|
| **m6in.xlarge** (the ruled type, 2026-12-07) | **~$203** ($0.2785/h) | ~$244? (NOT read — m7i's euc1/usw2 price ratio applied) | **~$203** ($0.2785/h) | ~$262? (NOT read — same ratio; Asia is higher) |
| m7i.xlarge (before 2026-12-07) | ~$147 | ~$168 | ~$147 | **$190** ($0.2604/h, Pricing API 2026-11-11) |
| gp3 100 GiB | ~$8 | ~$9.5 | ~$8 | $9.6 ($0.096/GB-mo, Pricing API) |
| Elastic IP (public IPv4) | ~$3.6 | ~$3.6 | ~$3.6 | ~$3.6 |
| CloudWatch: ~20 agent metrics (ASG aggregation; network: the main interface only — template 2026-11-18, on a box after its next `apply --only config,cloudwatch`) + 4 alarms + log ingestion | ~$7 + logs | ~$7 + logs | ~$7 + logs | ~$7 + logs (Tokyo ingestion ~$0.76/GB) |
| **Region at m7i** (before 2026-12-07) | **~$166** | **~$188** | **~$166** | **~$210** |
| **Region at m6in** (the ruled type; euc1 / apne1 uncertain until the Pricing API is read) | **~$222** | ~$264? | **~$222** | ~$282? |

m6in.xlarge adds ~$56/month per box in the US regions (operator: "for 50 more it is better and acceptable"); every
scale-out slot box costs the same again. Singapore: not read (expect Tokyo-like or higher).

Once (in edge-alb): the internal ALB ~$16.4 + LCUs (~$5) ≈ **$22**. All three ≈ **$540/month** (+ egress: platform relays
$0.09/GB ≈ $0.24 per platform per stream-hour at 6 Mb/s; a spoke's recording upload to the us-west-2 bucket and its
Valkey/API traffic cross peering at $0.02/GB — ≈ $0.05 per recorded stream-hour; EC2 → CloudFront is free). The plan
budgeted ~$650 for four regions incl. Tokyo. The Lightsail boxes (retired 2026-11-17) were 8 vCPU / 32 GB (`2xlarge_3_0`): the 4/16 box
is the plan's size, unproven by a capacity test (plan §5.5) — watch the CPU alarm; `instance_type` per region resizes.

## Assumptions and open questions

1. **Done in this branch** (were open): compute registers engine-api in the internal TG; the engine env is
   registry-only with no static list; data admits the spoke VPCs to Valkey; nginx comes from our ECR. Left: whether
   step 4 replaces the engine-api service (read the plan).
2. **The rollback to Lightsail** (moot since 2026-11-17 — the servers are retired) needed the Lightsail list back in compute (`engine_env = { RELAY_POOL_INSTANCES = … }`
   + `RELAY_REGISTRY_ONLY` off) only if the ECS engine should drive the Lightsail boxes — it cannot (no route); the
   real rollback is P3's DNS flip back to the Lightsail engine.
3. **No engine code change found necessary.** Checked in the code at the release commit f997524: the agent boots with
   `MEDIA_BOX_INSTANCES` and no static list (`config.ts`), validates its own registration (`registeredInstanceProblem`),
   uses the default AWS credential chain when `S3_ACCESS_KEY/SECRET` are unset (D3), supports `rediss://` + keep-alive
   (G6), and the api's `/internal/**` checks only the relay secret. Not verified by a run: C1-5's "producers accept a
   queue learned from the registry" for a HOME-region box on `relay-box-<id>` (the spec says verified; the dev proof
   used a non-home region) — the rehearsal's go-live in usw2 proves it.
4. **G1 / G2 / G5** are engine/data work (read replicas, regional cache, the regional api) — nothing here needs them;
   G4 measured Frankfurt → Oregon at ~143 ms RTT per call (the publish-auth on every publish, every heartbeat, the
   BullMQ round trips to Valkey); G6's keep-alive (set) removes the extra ~145 ms of a fresh TLS handshake. That
   distance stays for euc1 (and ~65 ms for use1) until G5. **G3** (noeviction) is the data stack's parameter group.
5. **Frankfurt's live bucket:** every box writes `gkoi-beta-vods` (us-west-2), as the Lightsail boxes did (only
   Oregon's env was read — the Frankfurt box's `S3_BUCKET` was not checked; per-region buckets (C6) are not created).
6. **Valkey from the spokes** admits whole VPC CIDRs (10.20/16, 10.30/16): the game boxes there could connect too;
   the TLS auth token still gates every connection. Narrow to the media SG's subnets if wanted.
7. **The runner role** needs `s3:PutObject` on the bundle prefix in `gkoi-build-sources-…`, and the bucket's policy (if
   any) must let the box roles GET `gkoi-infra/media-box/*` + `mikaido/*/source.zip` — neither policy was read.
8. **origin-verify secrets** — values not read (by design). The P5 rotation means CloudFront's headers change in the
   window (step 4). A value outside `[A-Za-z0-9_-]{32,128}` makes the origin container refuse to start.
9. **Certs:** the new box issues `stream.gkoi.com` / `stream-euc1` / `origin-live-*` while the Lightsail boxes (retired
   2026-11-17) still
   renew theirs by DNS-01 on the same `_acme-challenge` names — a renewal colliding in the same minute fails once and
   retries (twice-daily timers). Let's Encrypt's duplicate-cert limit (5/week/name) allows ~2 box replacements a week
   per region; a third needs `acme_staging` or a wait.
10. **CloudFront live** is hand-managed (not in Terraform); its use1 origin/behaviour and the header rotation are
    manual window steps.
11. **No Global Accelerator** (plan §4 latency line) — out of scope here.
12. **Plain RTMP** (11935/21935) is published by compose but closed by the SG, as on the live box; open it per region
    only if an encoder without TLS must ingest.
