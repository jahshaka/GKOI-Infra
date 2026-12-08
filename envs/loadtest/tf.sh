#!/usr/bin/env bash
# envs/loadtest/tf.sh — Terraform for the throwaway load-test env: locally in the pinned hashicorp/terraform image, or
# through the gkoi-infra-runner CodeBuild project (RUNNER mode, below).
#
#   tf.sh plan [--worktree] [--upload-url-file FILE]   LOCAL: init + plan → .terraform/loadtest.tfplan (prints it)
#   tf.sh apply [--yes] [--upload-url-file FILE]       LOCAL: apply THAT saved plan (asks first unless --yes)
#   tf.sh output            terraform output -json run (what run.sh reads); RUNNER: the saved outputs file
#   tf.sh destroy [--yes] [--upload-url-file FILE]     LOCAL: terraform destroy (asks first unless --yes) — destroy.sh
#                                                      wraps it and checks for leftovers
#   tf.sh state             terraform state list (LOCAL only)
#   tf.sh outputs-from-log LOG   save the `GKOI_LOADTEST_OUTPUTS {…}` line of a runner apply's log → the outputs file
#   tf.sh mode              print `runner` or `local`
#   (--worktree and --upload-url-file are RUNNER-mode flags; in runner mode plan / apply / destroy only PREPARE a build)
#
# MODE: GKOI_LOADTEST_VIA=local|runner; unset = `local` when the env holds an AWS credential (AWS_PROFILE,
# AWS_ACCESS_KEY_ID, AWS_WEB_IDENTITY_TOKEN_FILE, or ~/.aws exists), else `runner` (this box has none).
#
# LOCAL — credentials: the caller's AWS environment, passed into the container BY NAME (AWS_PROFILE, AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN, AWS_REGION) + ~/.aws read-only; nothing is printed. The credential needs EC2
# (VPC, SG, instances, key pair), IAM (one role + instance profile under /gkoi/loadtest/), ecr:DescribeImages on
# gkoi/mediamtx, and the state bucket / lock table — the orchestrator's read-only fallback role cannot apply.
#
# RUNNER — plan / apply / destroy build the same inputs, then tools/gkoi-infra-run loadtest <action> --no-start: the
# repo zip + start-build.json (TF_STACK=loadtest, TF_ACTION, the two TF_VAR_ inputs, ALLOW_DESTROY=yes for destroy)
# land in envs/loadtest/.terraform/runner/<action>/ (git-ignored). NOTHING is started here. With --upload-url-file FILE
# (a presigned PUT URL for s3://gkoi-build-sources-127214190346/gkoi-infra/source.zip) the zip is uploaded too; without
# it nothing leaves this box. The steps the orchestrator then runs (upload, StartBuild, read the log) are printed.
# The runner's plan and apply are two builds: apply re-plans and applies that plan in ONE build (tools/tf-run.sh).
# apply / destroy zip HEAD (commit first); plan zips HEAD too unless --worktree.
#
# Inputs (never committed):
#   the SSH key   ${GKOI_LOADTEST_KEY:-~/.ssh/gkoi-loadtest} (ed25519; made here on first use) → var.ssh_public_key
#   operator_cidrs  GKOI_LOADTEST_CIDRS="a.b.c.d/32[,…]", else (LOCAL only) envs/loadtest/local.auto.tfvars
#                   (git-ignored: the runner never sees it), else this box's egress address as seen by
#                   https://checkip.amazonaws.com (printed) as a /32
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
IMAGE="${GKOI_TF_IMAGE:-hashicorp/terraform:1.9.8}"
KEY="${GKOI_LOADTEST_KEY:-$HOME/.ssh/gkoi-loadtest}"
PLAN=.terraform/loadtest.tfplan
RUNNER_DIR="$HERE/.terraform/runner"
OUTPUTS_FILE="$RUNNER_DIR/outputs.json"
INFRA_RUN="${GKOI_INFRA_RUN:-$ROOT/tools/gkoi-infra-run}"   # test seam (tools/tests): a stand-in for the tool
BUCKET_URL="s3://gkoi-build-sources-127214190346/gkoi-infra/source.zip"
die() { echo "tf.sh: $*" >&2; exit 2; }
say() { echo "tf.sh: $*" >&2; }

[ $# -ge 1 ] || die "usage: tf.sh plan | apply [--yes] | output | destroy [--yes] | state | outputs-from-log LOG | mode"
ACTION="$1"; shift
YES=0 WORKTREE=0 URLF="" LOGF=""
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) YES=1; shift ;;
    --worktree) WORKTREE=1; shift ;;
    --upload-url-file) [ $# -ge 2 ] || die "--upload-url-file needs a FILE"; URLF="$(readlink -f "$2")"; shift 2 ;;
    *) if [ "$ACTION" = outputs-from-log ] && [ -z "$LOGF" ]; then LOGF="$1"; shift; else die "unknown argument $1"; fi ;;
  esac
done

mode() {
  case "${GKOI_LOADTEST_VIA:-}" in
    local|runner) echo "$GKOI_LOADTEST_VIA"; return ;;
    "") ;;
    *) die "GKOI_LOADTEST_VIA must be local or runner (got '$GKOI_LOADTEST_VIA')" ;;
  esac
  if [ -n "${AWS_PROFILE:-}${AWS_ACCESS_KEY_ID:-}${AWS_WEB_IDENTITY_TOKEN_FILE:-}" ] || [ -d "$HOME/.aws" ]; then
    echo local
  else
    echo runner
  fi
}
MODE="$(mode)"
if [ "$MODE" = local ]; then
  [ "$WORKTREE" = 0 ] || die "--worktree is for runner mode (a local plan always uses the working tree)"
  [ -z "$URLF" ] || die "--upload-url-file is for runner mode"
else
  [ "$WORKTREE" = 0 ] || [ "$ACTION" = plan ] || die "--worktree is for plan only (apply / destroy run committed code)"
fi

confirm() {
  [ "$YES" = 1 ] && return 0
  local ans=""; read -r -p "$1 Type yes: " ans || true   # EOF (no terminal) = not confirmed, not a bare exit 1
  [ "$ans" = yes ] || die "not confirmed"
}

tf() { # terraform … inside the container, as the caller's uid, in envs/loadtest
  local envs=(-e TF_IN_AUTOMATION=1 -e CHECKPOINT_DISABLE=1 -e HOME=/tmp/h -e AWS_PROFILE -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e AWS_SESSION_TOKEN -e AWS_REGION -e AWS_DEFAULT_REGION -e TF_VAR_ssh_public_key -e TF_VAR_operator_cidrs)
  local mounts=(-v "$ROOT":/w)
  [ -d "$HOME/.aws" ] && mounts+=(-v "$HOME/.aws":/tmp/h/.aws:ro)
  docker run --rm -i --user "$(id -u):$(id -g)" "${envs[@]}" "${mounts[@]}" -w /w/envs/loadtest "$IMAGE" "$@"
}

inputs() {
  if [ ! -f "$KEY" ]; then
    install -d -m 0700 "$(dirname "$KEY")"
    ssh-keygen -q -t ed25519 -N '' -C gkoi-loadtest -f "$KEY" || die "cannot make $KEY"
    say "made the run's SSH key $KEY (.pub goes to the key pair)"
  fi
  TF_VAR_ssh_public_key="$(cat "$KEY.pub")"; export TF_VAR_ssh_public_key
  if [ -n "${GKOI_LOADTEST_CIDRS:-}" ]; then
    TF_VAR_operator_cidrs="$(printf '%s' "$GKOI_LOADTEST_CIDRS" | awk -F, '{ printf "["; for (i = 1; i <= NF; i++) printf "%s\"%s\"", (i > 1 ? "," : ""), $i; printf "]" }')"
    export TF_VAR_operator_cidrs
    say "operator_cidrs = $TF_VAR_operator_cidrs (GKOI_LOADTEST_CIDRS)"
  elif [ "$MODE" = local ] && [ -f "$HERE/local.auto.tfvars" ] && grep -q '^ *operator_cidrs' "$HERE/local.auto.tfvars"; then
    say "operator_cidrs from local.auto.tfvars"
  else
    [ "$MODE" = local ] || [ ! -f "$HERE/local.auto.tfvars" ] || say "NOTE: local.auto.tfvars is git-ignored — the runner never sees it; using GKOI_LOADTEST_CIDRS / this box's egress"
    local ip; ip="$(curl -sf -m 10 https://checkip.amazonaws.com | tr -d '[:space:]')" || die "set GKOI_LOADTEST_CIDRS (cannot learn this box's egress address)"
    [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "checkip answered '$ip' — set GKOI_LOADTEST_CIDRS"
    # shellcheck disable=SC2089 # an HCL list in an env var: the quotes ARE the value
    TF_VAR_operator_cidrs="[\"$ip/32\"]"
    # shellcheck disable=SC2090
    export TF_VAR_operator_cidrs
    say "operator_cidrs = $TF_VAR_operator_cidrs (this box's egress, checkip.amazonaws.com)"
  fi
}

init() { tf init -input=false -lockfile=readonly >/dev/null || die "terraform init failed"; }

# RUNNER: zip + start-build.json through gkoi-infra-run --no-start (or --dry-run without a URL file), kept in
# $RUNNER_DIR/<action>/; then the orchestrator's steps.
runner_prepare() { # <action> [gkoi-infra-run flags…]
  local action="$1"; shift
  local out="$RUNNER_DIR/$action" work flags=("$@") n
  install -d "$RUNNER_DIR"
  work="$(mktemp -d "$RUNNER_DIR/work.XXXXXX")"
  if [ -n "$URLF" ]; then flags+=(--no-start --upload-url-file "$URLF"); else flags+=(--dry-run); fi
  TMPDIR="$work" "$INFRA_RUN" loadtest "$action" "${flags[@]}" >&2 || die "gkoi-infra-run loadtest $action failed (nothing started)"
  n="$(find "$work" -mindepth 2 -maxdepth 2 -name start-build.json | wc -l)"
  [ "$n" = 1 ] || die "gkoi-infra-run left $n start-build.json files in $work (want 1)"
  install -d "$out"
  find "$work" -mindepth 2 -maxdepth 2 \( -name start-build.json -o -name source.zip \) -exec mv -f {} "$out/" \;
  rm -rf "$work"
  jq -e '.projectName == "gkoi-infra-runner" and ([.environmentVariablesOverride[] | select(.name == "TF_STACK") | .value] == ["loadtest"])' \
    "$out/start-build.json" >/dev/null || die "$out/start-build.json is not a loadtest StartBuild request"
  say "prepared: $out/source.zip + $out/start-build.json — NOTHING started"
  echo "== the orchestrator's steps (aws-mcp; us-west-2) =="
  if [ -n "$URLF" ]; then
    echo "  1. (done) source.zip uploaded with the presigned PUT URL in $URLF"
  else
    echo "  1. get_presigned_url: PUT $BUCKET_URL, then from this box:"
    echo "       curl -fsS --retry 3 -X PUT -T $out/source.zip \"\$(head -n1 <url file>)\""
    echo "     (or re-run this command with --upload-url-file <url file>: it uploads under gkoi-infra-run's lock)"
  fi
  echo "  2. run_script: codebuild StartBuild with the JSON in $out/start-build.json (all of it, as the params)"
  echo "  3. poll BatchGetBuilds until it ends; read its CloudWatch log (group/stream from the build)"
  case "$action" in
    plan) echo "  4. review '== plan summary: …' (fresh env: 36 to create, 0 to update/replace/delete). Next: commit, tf.sh apply" ;;
    apply)
      echo "  4. save the log text to a file and run: envs/loadtest/tf.sh outputs-from-log <file>"
      echo "     (it keeps the 'GKOI_LOADTEST_OUTPUTS {…}' line as $OUTPUTS_FILE; run.sh reads it via tf.sh output,"
      echo "      or pass it yourself: run.sh --outputs $OUTPUTS_FILE). Lost the log? an apply with no changes prints it again." ;;
    destroy)
      echo "  4. the log must end '== destroyed; the state of envs/loadtest lists nothing' (exit 5 = something left)"
      echo "  5. the leftover checks destroy.sh prints (tag purpose=loadtest) — each must answer empty" ;;
  esac
}

if [ "$MODE" = runner ]; then
  case "$ACTION" in
    plan)
      inputs
      if [ "$WORKTREE" = 1 ]; then runner_prepare plan --worktree; else runner_prepare plan; fi ;;
    apply)
      inputs
      confirm "Prepare the runner apply of envs/loadtest at HEAD (once started it creates billable EC2 instances, ~\$0.58/h in us-west-2)?"
      runner_prepare apply --yes ;;
    destroy)
      inputs
      confirm "Prepare the runner DESTROY of everything in envs/loadtest (state key loadtest/terraform.tfstate)?"
      runner_prepare destroy --allow-destroy --yes
      if [ -f "$OUTPUTS_FILE" ]; then mv -f "$OUTPUTS_FILE" "$OUTPUTS_FILE.pre-destroy"; say "moved the outputs aside ($OUTPUTS_FILE.pre-destroy)"; fi ;;
    output)
      [ -s "$OUTPUTS_FILE" ] || die "no $OUTPUTS_FILE — after the runner apply: tf.sh outputs-from-log <the build's log saved to a file>"
      cat "$OUTPUTS_FILE" ;;
    state) die "runner mode: no state here — the destroy build's log says whether the state lists anything" ;;
    outputs-from-log | mode) ;;   # the same in both modes (below)
    *) die "unknown action $ACTION" ;;
  esac
  case "$ACTION" in outputs-from-log | mode) ;; *) exit 0 ;; esac
fi

case "$ACTION" in
  mode) echo "$MODE" ;;
  outputs-from-log)
    [ -n "$LOGF" ] && [ -r "$LOGF" ] || die "usage: tf.sh outputs-from-log <a readable log file>"
    line="$(grep -o 'GKOI_LOADTEST_OUTPUTS {.*' "$LOGF" | tail -n 1 || true)"
    [ -n "$line" ] || die "no 'GKOI_LOADTEST_OUTPUTS {…}' line in $LOGF (a loadtest APPLY build's log?)"
    json="${line#GKOI_LOADTEST_OUTPUTS }"
    printf '%s' "$json" | jq -e 'type == "object" and (.media_public_ip | type == "string") and (.load_public_ip | type == "string") and (.engine_commit | type == "string")' >/dev/null \
      || die "the GKOI_LOADTEST_OUTPUTS line in $LOGF is not the run outputs (media_public_ip, load_public_ip, engine_commit)"
    install -d "$RUNNER_DIR"
    printf '%s\n' "$json" | jq . > "$OUTPUTS_FILE.tmp" && mv -f "$OUTPUTS_FILE.tmp" "$OUTPUTS_FILE"
    say "saved $OUTPUTS_FILE (media $(jq -r .media_public_ip "$OUTPUTS_FILE"), load $(jq -r .load_public_ip "$OUTPUTS_FILE"))"
    ;;
  plan)
    inputs; init
    tf plan -input=false -lock-timeout=5m -out="$PLAN"
    say "saved $PLAN — review it, then: tf.sh apply"
    ;;
  apply)
    [ -f "$HERE/$PLAN" ] || die "no saved plan — tf.sh plan first"
    init
    tf show -no-color "$PLAN" | grep -E '^Plan:|will be (created|destroyed|replaced)|must be replaced' || true
    confirm "Apply the saved plan (creates billable EC2 instances, ~\$0.58/h in us-west-2)?"
    tf apply -input=false -lock-timeout=5m "$PLAN"
    mv "$HERE/$PLAN" "$HERE/$PLAN.applied"
    say "applied. Next: ./run.sh (the boxes need ~5-10 min for their first boot; run.sh waits)"
    ;;
  output) init; tf output -json run ;;
  state) init; tf state list ;;
  destroy)
    inputs; init
    confirm "Destroy EVERYTHING in envs/loadtest (state key loadtest/terraform.tfstate)?"
    tf destroy -input=false -lock-timeout=5m -auto-approve
    ;;
  *) die "unknown action $ACTION" ;;
esac
