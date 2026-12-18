# tools/: releases and Terraform runs from the dev box (PLAN-AWS-MIGRATION-PROD2-V1 §C14)

| Tool | What |
|---|---|
| `gkoi-tag <repo> (--gate-log F \| --yes) [--push]` | cut `gkoi-YYYY.MM.DD-N` (UTC, next free N) on the repo's current commit after its gate passed |
| `gkoi-release <repo> <tag> [--dry-run] …` | zip the tag from the local checkout → S3 → CodeBuild gate + build + push → `envs/prod2/releases/<repo>.json`; aisolver-www also writes one pin per service (`roles`: frontend / api / worker) and takes `--only frontend` (a PAGE-ONLY release, the only partial one; refused on a migration, an `infra/roles/` change, a view the api / worker code reaches (`tools/lib/site-views-reached.py`) or any other non-page file — `tools/lib/site-roles.sh`); compute's preflight enforces the pin rule on the file |
| `gkoi-infra-run <stack> plan\|apply\|destroy …` (destroy: `loadtest` only) | zip this repo → S3 → the `gkoi-infra-runner` CodeBuild project → stream its log |
| `gkoi-db-dump <cms\|engine\|fm> [--check] [--no-upload]` | **RETIRED 2026-11-17 with the Lightsail servers (refuses to run without an explicit `GKOI_DB_DUMP_HOST`).** Was: read-only `pg_dump -Fc --no-owner --no-acl` inside the prod box's postgres container → here (0600, sha256) → `s3://gkoi-prod2-db-transit-127214190346/<app>/<stamp>/<db>.dump` |
| `gkoi-db-split <trial\|copy\|settings\|verify\|ready\|reset\|fence\|unfence\|reach> <cms\|engine\|fm\|stats> [--yes] [--freshness T] [--dry-run] [--network bootstrap\|app] [--targets … --expect-open …]` · `gkoi-db-split keys engine <check\|copy-keys> [--yes]` | the no-crossover split's one-off tasks (SPEC-PROD-NO-CROSSOVER-V1 revision 5): `gkoi-prod2-db-copy-<p>` / `gkoi-prod2-stats-db-copy` (the product's own database, shared instance → its own, verified table by table) and `gkoi-prod2-valkey-keys-engine` (the two engine keys). Overrides MODE only (+ reach's targets, ready's freshness); network from `networks[family]`; copy, reset, fence, unfence and copy-keys need `--yes`; refuses the write modes once a product is switched (`envs/prod2/db-home.json` and the applied run config); `--dry-run` prints the RunTask request; prints every log page, the phase times and the FRESHNESS token; exits with the container's code. Offline test: `tools/tests/db-split/run.sh` |
| `gkoi-rehearsal [--only K,K] [--seconds N] [--parallel] [--config F] [--dry-run]` | the private go-live rehearsal: the one-off ECS task `gkoi-prod2-rehearsal-driver` (stack `rehearsal`) — every media region: session, 60 s RTMPS publish, live + LL-HLS via the origin and the engine, recording + thumbnails + MP4 in the scratch bucket; follows the log, exits with the driver's PASS/FAIL code |
| `gkoi-origin-header check\|set\|stage\|push\|promote\|abort\|repair\|remove\|wait [--dry-run]` | the `X-Origin-Verify` origin header of the hand-managed CloudFront distributions www / cdn / labs and the secret `gkoi/prod2/edge/site-origin` behind it (edge-alb's site-origin lock — the root README has the order of the roll-out and of a rotation); never prints the value; refuses every step that would 403 the site. Offline test: `tools/tests/origin-header/run.sh` |
| `site-roles-door-check put-secret\|door [--value-file F \| --from-secret]\|paths` | the site's API service on PROD (SPEC-SITE-ROLES-V1 §6 (3)): `put-secret` fills edge-alb's door secret (never printed); `door` runs the read-only app / game / webhook checks through the private door straight to the ALB; `paths` the same through `www.gkoi.com` after the switch; a pass / fail table, exit 0 only when all pass. Runbook `docs/runbooks/SITE-ROLES-PROD-SWITCH.md` |
| `site-roles-worker-check before-d\|after-d [--db]` | the site's worker before / after the leader moves to it (read only): the service rolled out, every task HEALTHY, booted as a worker, the timers armed by nobody (before) / exactly one task (after); `--db` reads `cms_instances` through the workspace's prod-psql. Exit 0 only when all pass |
| `site-roles-rollout-check [<service> …]` | after EVERY compute apply (read only): each site service runs its family's newest registered task definition — `wait_for_steady_state` does not notice a circuit-breaker rollback (runbook "Why the rollout check") |
| `site-roles-paths-check check [<ref>]\|update <ref> [--site DIR]` | the site's generated api path list vendored at `envs/prod2/edge-alb/site-roles/` (the ALB rules are generated from it): `check` fails when it differs from a site checkout / commit, `update` re-vendors and records the commit. Offline test (with `gkoi-release --only`): `tools/tests/site-roles/run.sh` |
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

# 3. commit envs/prod2/releases/mikaido.json (the pinned digests); the ECS deploy uses those digests
```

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
tools/gkoi-infra-run data apply --allow-destroy --yes    # ALLOW_DESTROY=yes: the runner refuses deletes without it
```

It zips the repo (`git archive HEAD`, or `--worktree`: tracked + untracked minus `.gitignore`, so `.terraform/` and
state never go), uploads it to `gkoi-infra/source.zip`, starts `gkoi-infra-runner` with `TF_STACK`, `TF_ACTION`
(+ `ALLOW_DESTROY`, `SOURCE_SHA256`, `SOURCE_COMMIT`) and streams the build's log until it ends. The runner uses the
repo's own root `buildspec.yml` from the zip (no override). One run at a time: the source key is shared — a lock
file on this box (`~/.cache/gkoi/gkoi-infra-run.lock`, flock) refuses a second run; ask `gkoi-infra-run --busy`
(exit 0 = busy, 1 = free), never `pgrep -f` (it matches its own `bash -c`). Offline test: `tools/tests/infra-run/run.sh`.
`--dry-run`, `--no-start` and `--upload-url-file` work as in gkoi-release.

The stack `loadtest` is the one name outside `envs/prod2/`: it means `envs/loadtest` (the throwaway Q14 load test). For
it only, `destroy` is accepted (with `--allow-destroy`, committed code, like apply) and `TF_VAR_ssh_public_key` /
`TF_VAR_operator_cidrs` from the caller's env go into start-build.json (never for a prod2 stack; the runner's
`tools/tf-run.sh` refuses a prod2 stack with either set). `envs/loadtest/tf.sh` drives this in its runner mode (its
README). Offline test of the build step itself: `tools/tests/tf-run/run.sh` (fake terraform).

## Databases: the no-crossover split (`gkoi-db-split`, stack `envs/prod2/db-restore`)

> **HISTORY.** The 2026-11 Lightsail → RDS move (P1–P4, done 2026-11-11) used `gkoi-db-dump` (RETIRED 2026-11-17 with
> the Lightsail servers; it refuses its default hosts) and the since-REMOVED `gkoi-db-restore` + `gkoi-prod2-db-restore-<app>`
> tasks (they wrote to the SHARED instance as its master with `--drop-first`). The transit bucket is kept (its removal is
> a separate decision).

The method (R5.2): the product stores are created EMPTY (data stack, `products.*.create = true`); the copy task dumps ONE
product's own database from the shared instance AS ITS APP ROLE (read-only sessions; the task holds no shared master)
and restores it into the product's own instance as that instance's RDS-managed master (`restore.sh`: the role with the
SAME password, the database with the OLD collation, `pg_restore` WITH the grants in one transaction, the ownership proof,
the app's sign-in). `envs/prod2/db-home.json` is the ONE switch: compute, stats (the app only — its bootstrap never leaves
the shared instance), ops and the copy task's `DB_HOME` all read it.

"Parked" is checked IN the database (the task sees every session of every role on the OLD database), which is stronger
than an ECS task count: a forgotten psql, migrator or worker stops a copy too.

```
tools/gkoi-db-split trial fm                     # Stage B, site up: copy -> settings -> verify -> times -> reset
# Stage C, one part (C1: cms + fm + stats together; C2: the engine alone, nobody live):
#   park the product (compute parked_services / stats app_parked; the maintenance page for C1), then:
tools/gkoi-db-split copy fm --yes                # refused (exit 9) while ANY session is on the OLD db, or a write lands meanwhile
tools/gkoi-db-split settings fm                  # role / database settings + PUBLIC's CONNECT, OLD -> NEW, attributes compared
tools/gkoi-db-split verify fm                    # every table: exact count + checksum; sequences, LOs, grants, owners -> FRESHNESS T
tools/gkoi-db-split keys engine copy-keys --yes  # C2 only (then write gkoi/prod2/engine/REDIS_URL = the engine store's url + /0)
tools/gkoi-db-split ready fm --freshness T       # THE GATE: still equal, no write since that verify, no session on OLD or NEW
#   flip fm to "own" in envs/prod2/db-home.json, then apply IN THIS ORDER:
#     db-restore  (the copy task's DB_HOME = own: copy / trial / settings / ready / reset are refused from now on)
#     compute     (still parked: the app's host = its own instance)
#     stats       (C1: the stats app's URL)
#     ops         (its plan REFUSES until compute is applied with the flip: the psql host = the new home; output homes)
#   unpark, run the part's checks, then:
tools/gkoi-db-split fence fm --yes               # the OLD database refuses the app role; a straggler fails loudly
tools/gkoi-db-split unfence fm --yes             # the rollback of fence (with db-home.json flipped back + the same applies)
```

Exit codes are the task's (`envs/prod2/db-restore/scripts/copy.sh`, `valkey-keys.sh` list them). The policy the
orchestrator needs is `iam/gkoi-orchestrator-db-split.json` only (stats included), attached for the build + switch only
(`iam/README.md`).
