# `envs/loadtest` — the THROWAWAY capacity load test (QUICK-WINS Q14, phase 1)

How many 1080p60 streams (and HLS pulls) one prod-size media box carries, and which limit it hits first: CPU (the
spec's 70 %) or an EC2 network allowance (the ENA `*_allowance_exceeded` counters). The answer feeds the "bigger size
per region or two nodes per region" note (SPEC-PLATFORM-STREAM-QUICK-WINS-V1 §Q14).

**Ruled (operator 2026-12-05):** the SAME AWS account as prod, its OWN VPC and state key, sharing nothing with prod2's
state or network; one m7i.xlarge media box + one synthetic publisher/reader box; tags `purpose=loadtest`; destroyed
after. **Decided (orchestrator, §8):** phase 1 = bare MediaMTX pools, auth off, measuring the packager + network limit;
phase 2 (later, optional) adds the media agent with recording to a throwaway bucket.

## What gets created (`tf.sh plan`: 36 to add at the defaults with one operator CIDR; each more CIDR adds 2)

| Resource | Name / what | Why |
|---|---|---|
| VPC `10.250.0.0/24` + its default SG (emptied) | `gkoi-loadtest` | its own network — no peering, no route to any other VPC |
| Internet gateway, one public subnet (one AZ, the first offering both types), route table + association | `gkoi-loadtest-public` | apt + ECR without a NAT gateway; intra-AZ private traffic is free |
| SG `gkoi-loadtest-media` | in: per pool i (b = (i+1)·10000) tcp b+1935 / b+1936 / b+8888, udp b+8890 **from the load SG only**; tcp 22 from `operator_cidrs`. out: tcp 80/443 | the test's own ports, prod's numbering |
| SG `gkoi-loadtest-load` | in: tcp 22 from `operator_cidrs`. out: tcp 80/443 + the media ports to the media SG | |
| IAM role + instance profile `/gkoi/loadtest/gkoi-loadtest-media` | `ecr:GetAuthorizationToken` + pull of `gkoi/mediamtx` in the region — nothing else | the box pulls prod's image (no S3, no SSM, no secret) |
| Key pair `gkoi-loadtest` | the run's own ed25519 key (`~/.ssh/gkoi-loadtest`, made by tf.sh) | run.sh drives both boxes over SSH |
| EC2 `gkoi-loadtest-media` | **m7i.xlarge**, Ubuntu 24.04 (Canonical, gp3), 100 GiB gp3 encrypted, IMDSv2 | the box under test |
| EC2 `gkoi-loadtest-load` | **c7i.2xlarge**, 30 GiB gp3 | publishers + readers; bigger than the box under test so it is not the first limit |

Reads only (plan time): `gkoi/mediamtx@<digest>` in the region's ECR (an error when that digest is not there), the
Ubuntu AMI, the instance-type offerings, and the file `envs/prod2/releases/mikaido.json` (the image digest + engine
commit prod runs). **No prod2 state is read; nothing prod2 owns is referenced.** No DNS name, no public port but 22.

**Safety net:** each box schedules its own power-off `max_lifetime_hours` (default 6) after first boot, and
`instance_initiated_shutdown_behavior = terminate` turns that into a termination (root volumes go with it). What is left
after that costs nothing (VPC, SGs, key pair, role) until `destroy.sh`.

## What runs on the boxes

- **media** (user-data): docker.io + compose v2 + the ECR credential helper; prod's sysctl tuning; pulls the image.
  run.sh then pushes prod's `infra/mediamtx/pool.yml` + `pool-entrypoint.sh` **at the release's engine commit** (read
  from the local engine checkout with `git show`) and `box/media-box.sh` starts the pools exactly as prod's
  `media-bootstrap.sh compose_render` does (same image digest, same MTX_* overrides, RTMPS on :1936 — a self-signed
  certificate here) plus a stub `media-agent` (`box/stub-hook.mjs`): it allows every publish / read / api call ("auth
  off" without editing pool.yml), answers an SRT publish with the run's passphrase (the +gkoi build refuses SRT without
  one), and deletes each closed recording segment (the agent's job after its upload — no upload in phase 1). The pools
  record (`--record no` to measure without it). Not running: the agent, the media origin, WebRTC.
- **load** (user-data): ffmpeg, python3, the three clips — makeClip() of `envs/prod2/rehearsal/driver/driver.mjs` (removed 2026-12-24, see git) unchanged
  (testsrc2 1920×1080@60, x264 high 4.2 CBR, GOP 2 s, no B-frames, AAC 128k) at 6 / 9 / 12 Mb/s. A publisher is the
  driver's `publish()`: `-re -stream_loop -1 -c copy` (no encoding while live), RTMPS (default), SRT or RTMP, many in
  parallel. A reader (`box/hls-reader.py`, one process per path, a thread per reader) pulls LL-HLS like the origin does
  (the bearer read secret, the playlists every 1 s, every new full segment) and counts bytes, errors, stalls (no new
  segment for 6 s) and slow segments.
- **both:** `box/sampler.sh` — one row per second: /proc/stat, /proc/meminfo, the interface's bytes/packets and the five
  ENA allowance counters (`ethtool -S`).

## Run it (the operator / orchestrator; nothing here has been applied)

```
cd envs/loadtest
export AWS_PROFILE=<a credential that may create EC2/VPC/IAM in 127214190346>
GKOI_LOADTEST_CIDRS=<your egress>/32 ./tf.sh plan      # review: 36 to add, 0 to change, 0 to destroy
./tf.sh apply                                          # applies THAT saved plan (asks)
./run.sh                                               # waits for the first boots (~5-10 min), then the ramp
#   defaults: --steps 5,10,20,30,40 --readers-per-stream 2 --reader-steps 50,100,200,400 --kbps 6000 --proto rtmps
#             --pools 2 --record yes --settle 30 --hold 120 --cpu-limit 70
#   more:     ./run.sh --kbps 12000 --steps 5,10,15,20          ./run.sh --proto srt          ./run.sh --record no
./destroy.sh                                           # terraform destroy + "nothing tagged purpose=loadtest is left"
```

### Through the runner (this box: no AWS credential — operator ruling 2026-12-06)

`tf.sh` picks its mode: `GKOI_LOADTEST_VIA=local|runner`, unset = `local` when the env holds an AWS credential
(`AWS_PROFILE`, `AWS_ACCESS_KEY_ID`, `AWS_WEB_IDENTITY_TOKEN_FILE`, or `~/.aws` exists), else `runner`. In runner
mode Terraform runs in the `gkoi-infra-runner` CodeBuild project (role `gkoi-infra-apply`: PowerUserAccess + IAM on
`role/gkoi/*` and `instance-profile/gkoi/*`, which covers `/gkoi/loadtest/`; 120 min timeout) as `TF_STACK=loadtest`
(`tools/tf-run.sh` maps that name, and only that name, to `envs/loadtest`; every other stack stays `envs/prod2/<name>`).
`tf.sh` itself STARTS NOTHING: plan / apply / destroy build the same inputs as the local mode (the run's SSH key,
`operator_cidrs` = `GKOI_LOADTEST_CIDRS` or this box's egress /32 — `local.auto.tfvars` is git-ignored, so the runner
never sees it) and call `tools/gkoi-infra-run loadtest <action> --no-start --upload-url-file FILE` (or `--dry-run`
without a URL file). The zip + `start-build.json` (with `TF_VAR_ssh_public_key` / `TF_VAR_operator_cidrs`, and
`ALLOW_DESTROY=yes` for destroy) land in `envs/loadtest/.terraform/runner/<action>/` (git-ignored), and the
orchestrator's next steps are printed. apply / destroy zip HEAD (commit first); plan zips HEAD unless `--worktree`.

**Outputs:** a runner apply (also one with NO changes) logs one line `GKOI_LOADTEST_OUTPUTS {…}` =
`terraform output -json run`, compact. `tf.sh outputs-from-log <the build's log saved to a file>` checks it and saves it
as `.terraform/runner/outputs.json`; `tf.sh output` (and so `run.sh`) then reads that file, or pass it yourself with
`run.sh --outputs FILE` (the same JSON object; run.sh needs nothing else from Terraform). A lost log: run the apply
build again — no changes, same line.

**Destroy:** `TF_ACTION=destroy` is accepted for loadtest only and only with `ALLOW_DESTROY=yes`; the build runs
`plan -destroy`, applies that plan, and fails (exit 5) unless `terraform state list` is empty afterwards. `destroy.sh`
in runner mode prepares that build and prints the leftover queries instead of running them (exit 0 = prepared).

The orchestrator's sequence (aws-mcp; us-west-2; the gkoi-infra checkout of this branch):

```
cd envs/loadtest
GKOI_LOADTEST_VIA=runner ./tf.sh plan              # prepares .terraform/runner/plan/{source.zip,start-build.json}
#   aws-mcp get_presigned_url  PUT s3://gkoi-build-sources-127214190346/gkoi-infra/source.zip   → save the URL to $U
#   (re-run with --upload-url-file $U to upload under gkoi-infra-run's lock, or curl -fsS -X PUT -T …/source.zip "$(cat $U)")
#   aws-mcp run_script  codebuild StartBuild  params = the JSON in .terraform/runner/plan/start-build.json
#   poll BatchGetBuilds; read the CloudWatch log: "== plan summary: 36 to create, 0 to update, 0 to replace, 0 to delete"
GKOI_LOADTEST_VIA=runner ./tf.sh apply --yes --upload-url-file $U      # HEAD; a fresh presigned URL each time
#   StartBuild with .terraform/runner/apply/start-build.json; wait for SUCCEEDED; save the log text to apply.log
./tf.sh outputs-from-log apply.log                 # → .terraform/runner/outputs.json
./run.sh                                           # reads it through tf.sh output (or: --outputs .terraform/runner/outputs.json)
GKOI_LOADTEST_VIA=runner ./destroy.sh --yes --upload-url-file $U
#   StartBuild with .terraform/runner/destroy/start-build.json; the log must end
#   "== destroyed; the state of envs/loadtest lists nothing"; then run the printed purpose=loadtest queries (all empty)
```

`run.sh` needs the engine checkout holding the release commit (default `../mikaido` beside the infra checkout;
`--engine DIR`). Results go to `~/.cache/gkoi-loadtest/<run id>/` (`--out DIR`):

- `steps.csv` — one row per step: publishers, readers, the media box's CPU avg / worst second / softirq / steal, memory,
  rx/tx Mb/s + kpps, the five ENA counter deltas, the pools' container CPU + memory, ready paths, MediaMTX ERR/WAR lines,
  publishers alive, the readers' Mb/s vs expected, segments, errors, stalls, slow segments, slowest download, the load
  box's own CPU / network / ENA deltas, and the verdict;
- `NOTE.md` — the parameters, the table, the first limit hit and the highest clean step;
- `raw/` — both boxes' per-second samples, the MediaMTX warning lines, the stub hook's counters, publisher log tails.

**Verdict per step** (first match wins, and a non-ok step ends the ramp unless `--no-stop`): `GENERATOR` (the load box
reached 85 % CPU or moved an ENA counter — the step says nothing about the media box) · `LIMIT:cpu` (media CPU average ≥
`--cpu-limit`) / `LIMIT:ena-bw-out|bw-in|pps|conntrack|linklocal` · `DEGRADED:publisher-died|paths-not-ready|
readers-missing|reader-errors|reader-throughput` (< 90 % of readers × (kbps + 128) / 1000 Mb/s) · `ok`.

Phase P adds publishers up to each step and resets the readers to step × `--readers-per-stream`; phase R keeps the last
publisher count and sets the total readers to each `--reader-steps` value. Readers per stream at the pool = the origin /
CloudFront pulls, not viewers: CloudFront collapses viewers per edge, so a handful per stream is the realistic range for
phase P and phase R finds the box's own HLS egress ceiling.

## Cost (on-demand Linux, AWS Price List API 2026-12-06)

| Region | m7i.xlarge | c7i.2xlarge | gp3 130 GiB | 2 public IPv4 | **per hour** |
|---|---|---|---|---|---|
| us-west-2 (default) / us-east-1 | $0.2016 | $0.3570 | $0.0142 | $0.0100 | **≈ $0.58** |
| eu-central-1 | $0.2415 | $0.4074 | $0.0170 | $0.0100 | **≈ $0.68** |
| ap-northeast-1 | $0.2604 | $0.4494 | $0.0171 | $0.0100 | **≈ $0.74** |

Data transfer: publishers → pools and pools → readers stay inside one AZ on private addresses (free); the image pull is
same-region ECR (free); apt is inbound. Outbound internet = SSH + the results (megabytes).

**One run** (defaults): first boot ~10 min + phase P 5 × ~3 min + phase R 4 × ~3 min + setup/teardown ~5 min ≈ 45 min;
apply → destroy inside 1.5 h ≈ **$0.90** (us-west-2), 2 h ≈ $1.17. A second variant (12 Mb/s, SRT, no recording)
adds ~$0.30 each. **Worst case** (forgotten, the 6 h lifetime cap terminates both boxes): ≈ $3.50; the leftovers are free.

## Validate (offline — what was run for this commit)

```
docker run --rm -v "$PWD/../..":/w -w /w/envs/loadtest --entrypoint sh hashicorp/terraform:1.9.8 \
  -c 'terraform fmt -check -recursive && terraform init -backend=false -lockfile=readonly >/dev/null && terraform validate && terraform test'
docker run --rm -v "$PWD":/m -w /m koalaman/shellcheck:stable -x tf.sh run.sh destroy.sh box/*.sh
tests/runner-mode.sh                 # runner mode: prepare-only, the inputs, outputs-from-log → output, destroy.sh (41 checks)
../../tools/tests/tf-run/run.sh      # the runner's build step: loadtest path, destroy rules, TF_VAR_ inputs (36 checks)
../../tools/tests/infra-run/run.sh   # gkoi-infra-run: loadtest / destroy / TF_VAR_ forwarding in start-build.json (36 checks)
```

`terraform test` (tests/plan.tftest.hcl, mock provider): the sizes, prod's image digest, `purpose=loadtest`, one AZ,
ssh only from `operator_cidrs`, the pool ports open to the load SG only and numbered like prod, egress 80/443, the
terminate-on-shutdown cap, IMDSv2, the role pulls gkoi/mediamtx only; `0.0.0.0/0` and a /24 operator CIDR refused.
The box scripts were smoke-run locally against the `mikaido/mk-relay` +gkoi4 image with prod's pool.yml at the
release commit (`LOADTEST_PORT_SHIFT` / `GKOI_LT_*` are test seams for that smoke only; run.sh never sets them).

## Phase 2 (not built)

The media agent with recording UPLOADS to a throwaway bucket (needs an engine to answer the hook, or the agent's own
test mode), the media origin in front of the pools, and WebRTC. A separate step after phase 1's numbers.
