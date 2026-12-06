#!/usr/bin/env bash
# envs/loadtest/tf.sh — Terraform for the throwaway load-test env, in the pinned hashicorp/terraform image.
#
#   tf.sh plan              init + plan → .terraform/loadtest.tfplan (prints the plan)
#   tf.sh apply [--yes]     apply THAT saved plan (asks first unless --yes)
#   tf.sh output            terraform output -json run (what run.sh reads)
#   tf.sh destroy [--yes]   terraform destroy (asks first unless --yes) — destroy.sh wraps it and checks for leftovers
#   tf.sh state             terraform state list
#
# Credentials: the caller's AWS environment, passed into the container BY NAME (AWS_PROFILE, AWS_ACCESS_KEY_ID,
# AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN, AWS_REGION) + ~/.aws read-only; nothing is printed. The credential needs EC2
# (VPC, SG, instances, key pair), IAM (one role + instance profile under /gkoi/loadtest/), ecr:DescribeImages on
# gkoi/mediamtx, and the state bucket / lock table — the orchestrator's read-only fallback role cannot apply.
#
# Inputs (never committed):
#   the SSH key   ${GKOI_LOADTEST_KEY:-~/.ssh/gkoi-loadtest} (ed25519; made here on first use) → var.ssh_public_key
#   operator_cidrs  GKOI_LOADTEST_CIDRS="a.b.c.d/32[,…]", else envs/loadtest/local.auto.tfvars (git-ignored), else
#                   this box's egress address as seen by https://checkip.amazonaws.com (printed) as a /32
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
IMAGE="${GKOI_TF_IMAGE:-hashicorp/terraform:1.9.8}"
KEY="${GKOI_LOADTEST_KEY:-$HOME/.ssh/gkoi-loadtest}"
PLAN=.terraform/loadtest.tfplan
die() { echo "tf.sh: $*" >&2; exit 2; }
say() { echo "tf.sh: $*" >&2; }

[ $# -ge 1 ] || die "usage: tf.sh plan | apply [--yes] | output | destroy [--yes] | state"
ACTION="$1"; shift
YES=0
for a in "$@"; do case "$a" in --yes) YES=1 ;; *) die "unknown argument $a" ;; esac; done

confirm() {
  [ "$YES" = 1 ] && return 0
  local ans; read -r -p "$1 Type yes: " ans; [ "$ans" = yes ] || die "not confirmed"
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
  elif [ -f "$HERE/local.auto.tfvars" ] && grep -q '^ *operator_cidrs' "$HERE/local.auto.tfvars"; then
    say "operator_cidrs from local.auto.tfvars"
  else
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

case "$ACTION" in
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
