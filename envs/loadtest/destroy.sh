#!/usr/bin/env bash
# envs/loadtest/destroy.sh — tear the load-test env down and PROVE nothing is left.
#
#   destroy.sh [--yes] [--region R] [--upload-url-file FILE]
#
# LOCAL mode (tf.sh mode = local: an AWS credential in the env):
#   1. tf.sh destroy (every resource of state key loadtest/terraform.tfstate)
#   2. tf.sh state — the state must list nothing
#   3. with an `aws` CLI on PATH (the caller's credentials): no instance (other than terminated), VPC, security group,
#      key pair, EBS volume or Elastic IP tagged purpose=loadtest is left in the region, and no /gkoi/loadtest/ role.
#      Without the CLI the commands are printed for the operator to run.
#   Exit 0 = gone and checked; 1 = something is left (named); 2 = the destroy itself failed.
# RUNNER mode (no credential here): tf.sh destroy PREPARES the runner's destroy build (zip + start-build.json,
#   ALLOW_DESTROY=yes; uploaded only with --upload-url-file) and prints the orchestrator's steps; the build itself checks
#   that the state lists nothing (tools/tf-run.sh, exit 5 otherwise). This script then prints the leftover checks the
#   orchestrator runs AFTER that build (aws-mcp run_script; each must answer empty). Nothing is destroyed or checked
#   here: exit 0 = prepared, 2 = the preparation failed.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
YES=() REGION=us-west-2 URLF=()
while [ $# -gt 0 ]; do
  case "$1" in
    --yes) YES=(--yes); shift ;;
    --region) REGION="$2"; shift 2 ;;
    --upload-url-file) URLF=(--upload-url-file "$2"); shift 2 ;;
    *) echo "destroy.sh: unknown argument $1" >&2; exit 2 ;;
  esac
done
MODE="$("$HERE/tf.sh" mode)" || { echo "destroy.sh: tf.sh mode failed" >&2; exit 2; }

checks=(
  "ec2 describe-instances --filters Name=tag:purpose,Values=loadtest Name=instance-state-name,Values=pending,running,stopping,stopped,shutting-down --query Reservations[].Instances[].InstanceId --output text"
  "ec2 describe-vpcs --filters Name=tag:purpose,Values=loadtest --query Vpcs[].VpcId --output text"
  "ec2 describe-security-groups --filters Name=tag:purpose,Values=loadtest --query SecurityGroups[].GroupId --output text"
  "ec2 describe-key-pairs --filters Name=key-name,Values=gkoi-loadtest --query KeyPairs[].KeyName --output text"
  "ec2 describe-volumes --filters Name=tag:purpose,Values=loadtest --query Volumes[].VolumeId --output text"
  "ec2 describe-addresses --filters Name=tag:purpose,Values=loadtest --query Addresses[].PublicIp --output text"
)
print_checks() {
  for c in "${checks[@]}"; do echo "  aws --region $REGION $c"; done
  echo "  aws iam list-roles --path-prefix /gkoi/loadtest/ --query Roles[].RoleName --output text"
  echo "  aws iam list-instance-profiles --path-prefix /gkoi/loadtest/ --query InstanceProfiles[].InstanceProfileName --output text"
}

if [ "$MODE" = runner ]; then
  if [ ${#URLF[@]} -gt 0 ]; then
    "$HERE/tf.sh" destroy "${YES[@]}" "${URLF[@]}" || { echo "destroy.sh: preparing the runner destroy FAILED — nothing started" >&2; exit 2; }
  else
    "$HERE/tf.sh" destroy "${YES[@]}" || { echo "destroy.sh: preparing the runner destroy FAILED — nothing started" >&2; exit 2; }
  fi
  echo "destroy.sh: RUNNER mode — PREPARED, NOT destroyed. After the destroy build SUCCEEDS, run these read-only"
  echo "  queries (aws-mcp run_script, the same API calls; each must answer empty):"
  print_checks
  exit 0
fi

"$HERE/tf.sh" destroy "${YES[@]}" || { echo "destroy.sh: terraform destroy FAILED — nothing is proven gone" >&2; exit 2; }

left="$("$HERE/tf.sh" state 2>/dev/null || true)"
if [ -n "$left" ]; then echo "destroy.sh: the state still lists:"; echo "$left"; exit 1; fi
echo "destroy.sh: state empty"

if ! command -v aws >/dev/null 2>&1; then
  echo "destroy.sh: no aws CLI here — run these (each must print nothing):"
  print_checks
  exit 0
fi
bad=0
for c in "${checks[@]}"; do
  # shellcheck disable=SC2086 # the check is a word list on purpose
  out="$(aws --region "$REGION" $c)" || { echo "destroy.sh: could not run: aws $c"; bad=1; continue; }
  if [ -n "$(printf '%s' "$out" | tr -d '[:space:]')" ]; then echo "destroy.sh: LEFT: $out  ($c)"; bad=1; fi
done
out="$(aws iam list-roles --path-prefix /gkoi/loadtest/ --query 'Roles[].RoleName' --output text)" || { echo "destroy.sh: could not list roles"; bad=1; }
if [ -n "$(printf '%s' "${out:-}" | tr -d '[:space:]')" ]; then echo "destroy.sh: LEFT role(s): $out"; bad=1; fi
[ "$bad" = 0 ] && echo "destroy.sh: nothing tagged purpose=loadtest is left in $REGION"
exit "$bad"
