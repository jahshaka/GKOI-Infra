# tools/: releases and Terraform runs from the dev box (PLAN-AWS-MIGRATION-PROD2-V1 §C14)

**PROD's control plane runs in us-east-1 since 2026-12-23** (SPEC-PROD-MOVE-TO-VIRGINIA-V3). `envs/prod2/control-home.json`
says so: `{"home":"use1","idle_boot":[],"hold":[]}`. The step-by-step release is the workspace's `docs/runbooks/RELEASE.md`.

| Stack | State |
|---|---|
| `va-compute` | website, engine api, file server. **Every release applies this one** |
| `va-edge-alb` | the public + internal load balancers: applied when hosts or the site's api paths change |
| `va-network` `va-data` `va-secrets` `va-stats` `va-observability` `va-ops` `va-move` | live in us-east-1, not part of a normal release (`va-move` = the move's one-off tasks) |
| `media` `game` | unchanged by the move: the boxes of the five regions. `game` keeps its state, secrets and home registry in us-west-2 |
| `compute` `edge-alb` `data` `network` `stats` `observability` `ops` | **the stopped Oregon side: never applied for a release.** Kept until the operator says delete |

CodeBuild, the build bucket and every Terraform state stay in us-west-2, whatever the home is (`lib/gkoi-tools.sh`:
`GKOI_BUILD_REGION` / `GKOI_HOME_REGION`).

**Two checkouts.** Pins are built and committed in `gkoi-infra-main`, which sits on a branch: push with
`git push origin HEAD:main`. Applies run from the clean worktree `gkoi-infra-va` (detached), brought up to date first:
`git -C ../gkoi-infra-va fetch origin && git -C ../gkoi-infra-va checkout --detach origin/main`. `gkoi-infra-run` sends the HEAD of
the checkout it is started from, so a stale worktree applies old pins. The War Room kit runs `game` from `gkoi-infra-main`.

| Tool | What |
|---|---|
| `gkoi-tag <repo> (--gate-log F \| --yes) [--push]` | cut `gkoi-YYYY.MM.DD-N` (UTC, next free N) on the repo's current commit after its gate passed |
| `gkoi-release <repo> <tag> [--dry-run] …` | zip the tag from the local checkout → S3 → CodeBuild gate + build + push → `envs/prod2/releases/<repo>.json`; aisolver-www also writes one pin per service (`roles`: frontend / api / worker) and takes `--only frontend` (a PAGE-ONLY release, the only partial one; refused on a migration, an `infra/roles/` change, a view the api / worker code reaches (`tools/lib/site-views-reached.py`) or any other non-page file — `tools/lib/site-roles.sh`); va-compute's preflight enforces the pin rule on the file |
| `gkoi-infra-run <stack> plan\|apply\|destroy …` (destroy: `loadtest`, and `va-*` with limits, below) | zip this repo → S3 → the `gkoi-infra-runner` CodeBuild project → stream its log |
| `gkoi-rehearsal [--only K,K] [--seconds N] [--parallel] [--config F] [--dry-run]` | the private go-live rehearsal: the one-off ECS task `gkoi-prod2-rehearsal-driver` (stack `rehearsal`) — every media region: session, 60 s RTMPS publish, live + LL-HLS via the origin and the engine, recording + thumbnails + MP4 in the scratch bucket; follows the log, exits with the driver's PASS/FAIL code. **Not moved to us-east-1:** the tool and its stack still use us-west-2, the stopped side, so do not use it until that is changed |
| `gkoi-media-move status\|drain\|undrain\|roll [--only KEY[,KEY]]` | the five media boxes over SSM: what each holds; stop / allow new stream-key streams; take the applied `media` config (containers recreated, drain cleared). **For a release always `--only <one region>`** (without it: all five at once), idle only, after a drain and five minutes for DNS (the tool does not wait). A busy box refuses, and the tool cannot override that. A drain does not stop app / browser go-lives; `status` does not see a stream key in standby (ask the engine database). `roll` needs the old `engine-api` in us-west-2 readable at 0 tasks: **it will refuse once the Oregon side is deleted**. Exit 0 = every box asked for did it (`status`: and is idle). Offline test: `tools/tests/media-move/run.sh` |
| `gkoi-home-services stop\|start\|status --home usw2\|use1 [<service>…]` | the nine control-plane services by direct calls: ordered stop / start with checks that only one side ever runs. `status` is read-only (`--home both`); `stop` on the live side needs `--yes --stop-live-side` and takes PROD down. Not a release step |
| `gkoi-move-check idle\|pre\|post` | read-only: does the control plane in us-east-1 answer as it must. `post` asks the real names through DNS and CloudFront and compares the builds with the committed pins |
| `gkoi-move-db` `gkoi-move-efs` `gkoi-move-secrets` `gkoi-move-dns` | the move's one-time tools (databases + Valkey keys, disks, secrets, the nine DNS names). The move is done: **do not run their changing commands**; most refuse by the markers in SSM `/gkoi/prod2/move/state`. `gkoi-move-db state` prints those markers |
| `gkoi-origin-header check\|set\|stage\|push\|promote\|abort\|repair\|remove\|wait [--dry-run]` | the `X-Origin-Verify` origin header of the hand-managed CloudFront distributions www / cdn / labs and the secret `gkoi/prod2/edge/site-origin` behind it (va-edge-alb's site-origin lock; where the tool's own messages say "edge-alb apply", it is `va-edge-alb` now — the root README has the order of the roll-out and of a rotation); never prints the value; refuses every step that would 403 the site. Offline test: `tools/tests/origin-header/run.sh` |
| `site-roles-door-check put-secret\|door [--value-file F \| --from-secret]\|paths` | the site's API service on PROD (SPEC-SITE-ROLES-V1 §6 (3)): `put-secret` fills the load balancer's door secret (never printed); `door` runs the read-only app / game / webhook checks through the private door straight to the ALB; `paths` the same through `www.gkoi.com` after the switch; a pass / fail table, exit 0 only when all pass. Runbook `docs/runbooks/SITE-ROLES-PROD-SWITCH.md` |
| `site-roles-worker-check before-d\|after-d [--db]` | the site's worker before / after the leader moves to it (read only); **after every website release: `after-d --db`**. The service rolled out, every task HEALTHY, booted as a worker, the timers armed by nobody (before) / exactly one task (after); `--db` reads `cms_instances` through the workspace's prod-psql. Exit 0 only when all pass |
| `site-roles-rollout-check [<service> …]` | after EVERY `va-compute` apply (read only): each named service runs its family's newest registered task definition — `wait_for_steady_state` does not notice a circuit-breaker rollback (runbook "Why the rollout check"). Default `cms-worker cms-api cms`; file server: `fm-api fm-worker`; engine: `engine-api engine-worker`. Red while old tasks drain: repeat for ~3 minutes |
| `site-roles-paths-check check [<ref>]\|update <ref> [--site DIR]` | the site's generated api path list vendored at `envs/prod2/edge-alb/site-roles/` (the ALB rules are generated from it): `check` fails when it differs from a site checkout / commit, `update` re-vendors and records the commit. **It knows only the old stack's copy.** The live rules come from `envs/prod2/va-edge-alb/site-roles/`: after `update`, copy `service-paths.json` and `source.json` there, commit both folders, then plan + apply `va-edge-alb` (its test demands equal bytes). Offline test (with `gkoi-release --only`): `tools/tests/site-roles/run.sh` |
| `gkoi-upgrade-page on [--message TEXT]\|off\|status [--dry-run]` | the "down for maintenance" switch of www + labs: writes the CloudFront KeyValueStore `gkoi-upgrade` (stack `upgrade-page`; its README has the morning step that attaches the function) — `on` keeps an existing start time, `off` clears it; one `update-keys` with If-Match. Offline test: `tools/tests/upgrade-page/run.sh` |
| `gkoi-one-ingest-dns-swap <ingest.json>` | PRINTS (runs nothing) the DNS swap of the automatic ingest name `stream.gkoi.com` from the media stack's `terraform output -json ingest`: the checks, the ONE Route 53 change batch (DELETE the plain A + CREATE the four latency records with their calculated health checks), the `terraform state rm` / `import` lines, the rollback batch — `envs/prod2/media/README.md` "The one ingest address + SRT (1.1.8)" |
| `gkoi-lint-buildspecs` | check `buildspecs/*.yml` (YAML, the shared block identical, bash -n, shellcheck) |
| `lib/gkoi-tools.sh` | shared by the above |

Each tool prints its full usage with `-h`. AWS access is `~/.local/bin/gkoi-aws` (IAM Roles Anywhere → role
`/gkoi/gkoi-orchestrator`, fresh 1-hour credentials per call, the AWS CLI in Docker with only the current directory
mounted). The tools run every AWS call from their own temp work directory for that reason. Needs on the box: git, jq,
python3, zip/unzip, curl, Docker.

## A release, end to end

```
# 1. the repo's gate is green on the commit to release (its own recipe), main is pushed
gkoi-tag mikaido --gate-log /path/to/gate.log          # → gkoi-2026.11.11-1 (annotated, local); add --push to publish it
git -C ../mikaido push origin refs/tags/gkoi-2026.11.11-1

# 2. rehearse, then release
gkoi-release mikaido gkoi-2026.11.11-1 --dry-run        # tag → commit on main, zip, sha256, the StartBuild request
gkoi-release mikaido gkoi-2026.11.11-1                   # upload, start gkoi-build-mikaido, wait, record the digests

# 3. at this product's own step in the window: commit envs/prod2/releases/mikaido.json (the pinned digests), alone
git add envs/prod2/releases/mikaido.json && git commit && git push origin HEAD:main
git -C ../gkoi-infra-va fetch origin && git -C ../gkoi-infra-va checkout --detach origin/main

# 4. from ../gkoi-infra-va: plan, read every line, apply, prove
tools/gkoi-infra-run va-compute plan
tools/gkoi-infra-run va-compute apply --allow-destroy --yes     # a release REPLACES task definitions, hence the flag
tools/site-roles-rollout-check engine-api engine-worker
```

**One pin per commit.** The pins are `envs/prod2/releases/{filemanager,aisolver-www,mikaido,warroom-game}.json`. A committed pin
goes live with the next `va-compute` apply, whatever that apply was for (`warroom-game`: the `game` stack; mikaido's media
images: the `media` stack, then `gkoi-media-move roll`). Order in a combined release (agreed 2026-12-24): file server, website,
engine api, media boxes, checks, apps, game last.

**Migrations.** The website migrates itself at task start. The engine and the file server do not: before their apply, run
`gkoi-prod2-<fm|engine>-migrate` once from a hand-registered copy that carries the new image (RELEASE.md §5.3).

What `gkoi-release` checks before anything leaves the box: the tag exists LOCALLY and its commit is reachable from
`main`, `origin/main` or a `hotfix/*` branch; the zip carries that commit; `<repo>/<tag>/images.json` does not exist
yet (a tag is released once). Then, in CodeBuild (buildspecs/README.md): the sha256 + commit again, no ECR tag exists,
the FULL gate, the images, the push, `images.json`. A red gate pushes nothing; the tool prints the failing phases and
the last 120 log lines and records nothing.

S3 layout (`s3://gkoi-build-sources-127214190346/`): `<repo>/<tag>/source.zip`, `<repo>/<tag>/images.json`,
`warroom-game/<tag>/inputs.tar`, `gkoi-infra/source.zip`, and `<repo>/ci/minio-<release>.tar.gz` (mikaido,
filemanager). That last one is the gate's MinIO image: no public registry serves it any more. On the first release of
each repo, gkoi-release `docker save`s the dev box's copy, checks it against the buildspec's `MINIO_CONFIG_DIGEST` and
uploads it (`--ci-upload-url-file` in presigned mode).

**Hotfix:** branch `hotfix/gkoi-…` from the release tag, fix, gate, `gkoi-tag` on the hotfix commit (it is on a
`hotfix/` branch, so it qualifies), release, merge back to `main`.

**Through the AWS MCP instead of gkoi-aws:** have the MCP make a presigned PUT URL for `<repo>/<tag>/source.zip`, save it
to a file, then `gkoi-release <repo> <tag> --upload-url-file url.txt --no-start`. It uploads with curl and leaves
`start-build.json` (the exact StartBuild parameters) in its work directory for the MCP to start; download
`images.json` the same way and copy it to `envs/prod2/releases/<repo>.json` — for aisolver-www NOT a plain copy: `. tools/lib/site-roles.sh; site_roles_pins envs/prod2/releases/aisolver-www.json images.json all` (or the one role) writes the file with its per-service pins.

## The War Room image

`gkoi-release warroom-game <war room tag> [--ref <GKOIBuilder_AI commit, default main>] [--inbox DIR]`

- The source is `git archive` of `ops/warroom-game` at that commit. `pins/<tag>.sha256` must be COMMITTED there, so the
  tag was built + pinned on the dev box first (`warroom-game.sh build`).
- The game server tarball + licences + `matchd.dev.json` (inbox `<game version>/`) and the helpers (inbox
  `<tag>/` for a `-hN` tag) are checked against that pin ON THE BOX, then packed with their `.sha256` sidecars into a
  deterministic `inputs.tar` (`server/…`, `helpers/…`, the pin's own paths), uploaded as
  `warroom-game/<tag>/inputs.tar`, its sha256 passed as `INPUTS_SHA256`.
- CodeBuild re-checks the tar's sha256, that it holds EXACTLY the pinned files, and every pin; then it runs the repo's
  own `warroom-game.sh build <tag> --from inputs/server --helpers inputs/helpers` (prod's env file for the runtime uid)
  and pushes `gkoi/warroom-game:<tag>`.

## Terraform: gkoi-infra-run

```
tools/gkoi-infra-run registry plan                       # HEAD of this repo
tools/gkoi-infra-run registry plan --worktree            # the working tree, before committing (plan only)
tools/gkoi-infra-run registry apply                      # clean tree only; asks for the stack name (or --yes)
tools/gkoi-infra-run va-compute apply --allow-destroy --yes    # ALLOW_DESTROY=yes: the runner refuses deletes without it
```

With home = `use1` the runner refuses an apply of the old `compute`, `data` and `stats` unless their old services are stopped
(`tools/tf-run.sh`). They ARE stopped, so that guard does not stop you today, and it does not cover `edge-alb`: check the
stack name yourself. `destroy` of a `va-*` stack is refused while home = `use1`, except `va-move`.

It zips the repo (`git archive HEAD`, or `--worktree`: tracked + untracked minus `.gitignore`, so `.terraform/` and
state never go), uploads it to `gkoi-infra/source.zip`, starts `gkoi-infra-runner` with `TF_STACK`, `TF_ACTION`
(+ `ALLOW_DESTROY`, `SOURCE_SHA256`, `SOURCE_COMMIT`) and streams the build's log until it ends. The runner uses the
repo's own root `buildspec.yml` from the zip (no override). One run at a time: the source key is shared — a lock
file on this box (`~/.cache/gkoi/gkoi-infra-run.lock`, flock) refuses a second run; ask `gkoi-infra-run --busy`
(exit 0 = busy, 1 = free), never `pgrep -f` (it matches its own `bash -c`). Offline test: `tools/tests/infra-run/run.sh`.
`--dry-run`, `--no-start` and `--upload-url-file` work as in gkoi-release.

The stack `loadtest` is the one name outside `envs/prod2/`: it means `envs/loadtest` (the throwaway Q14 load test).
`destroy` is accepted for it (with `--allow-destroy`, committed code, like apply), and for it only `TF_VAR_ssh_public_key` /
`TF_VAR_operator_cidrs` from the caller's env go into start-build.json (never for a prod2 stack; the runner's
`tools/tf-run.sh` refuses a prod2 stack with either set). `envs/loadtest/tf.sh` drives this in its runner mode (its
README). Offline test of the build step itself: `tools/tests/tf-run/run.sh` (fake terraform).

## Databases

Each product has its own stores (SPEC-PROD-NO-CROSSOVER-V1), in us-east-1 since 2026-12-23 (stack `va-data`; the buckets stayed
in us-west-2). The old databases in us-west-2 are fenced and frozen. The move's tools are still here (`gkoi-move-*`, above).
Two earlier database moves were one-time jobs and their tools are gone: the 2026-11 Lightsail → RDS move (`gkoi-db-dump`, `gkoi-db-restore`, retired 2026-11-17)
and the 2026-12-17 split onto the product stores (`gkoi-db-split`, its copy / key-carry tasks, `envs/prod2/db-home.json`
and `iam/gkoi-orchestrator-db-split.json`, retired 2026-12-18 together with the old shared `gkoi-prod2-pg` /
`gkoi-prod2-valkey`: `docs/runbooks/RETIRE-OLD-SHARED-STORES.md`, which also outlines a restore from their final
snapshots). SQL on a product's database: the workspace's `scripts/session-tools/prod-psql.sh` (task from stack `va-ops`). It reads us-east-1
by default since 2026-12-24; `PROD_PSQL_REGION` overrides it.
