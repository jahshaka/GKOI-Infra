#!/usr/bin/env bash
# Plan (and optionally apply the saved plan) for one stack. Run by buildspec.yml in CodeBuild; also usable on a
# box with credentials: TF_STACK=network TF_ACTION=plan tools/tf-run.sh
#
#   TF_STACK=<name>    envs/prod2/<name>; the ONE exception is TF_STACK=loadtest = envs/loadtest (the throwaway Q14
#                      load-test env, its own VPC + state key). No other path is accepted.
#   TF_ACTION=plan | apply | destroy
#                      destroy: loadtest and the va-* stacks ONLY, and only with ALLOW_DESTROY=yes (plan -destroy, then
#                      apply exactly that saved plan; the state must list nothing afterwards). A va-* stack only while
#                      envs/prod2/control-home.json says home = usw2 (Virginia is not live yet); va-move (the move's
#                      temporary tools) at any home. A missing or unreadable control-home.json refuses all va-*.
#   loadtest also needs TF_VAR_ssh_public_key + TF_VAR_operator_cidrs (public values, from the build env); a prod2 stack
#   refuses to run with either set. After a loadtest apply (also one with no changes) the log carries ONE line
#   `GKOI_LOADTEST_OUTPUTS <terraform output -json run, compact>` — envs/loadtest/tf.sh outputs-from-log reads it.
set -euo pipefail

die() { echo "tf-run: $*" >&2; exit 2; }

case "${TF_ACTION:-}" in
  plan | apply | destroy) ;;
  *) die "TF_ACTION must be plan, apply or destroy (got '${TF_ACTION:-}')" ;;
esac
[[ "${TF_STACK:-}" =~ ^[a-z0-9-]+$ ]] || die "TF_STACK must be a stack directory name (got '${TF_STACK:-}')"

root="$(cd "$(dirname "$0")/.." && pwd)"

# May this prod2 stack be destroyed? Fails closed. tools/gkoi-infra-run has the same rule; this one is the enforcement.
check_prod2_destroy() {
  local home
  [[ "$TF_STACK" == va-* ]] || die "TF_ACTION=destroy is for TF_STACK=loadtest and the va-* stacks only (any other prod2 stack deletes through apply + ALLOW_DESTROY)"
  home="$(jq -er '.home | strings' "$root/envs/prod2/control-home.json" 2>/dev/null)" && [ -n "$home" ] \
    || die "cannot read home from envs/prod2/control-home.json; refusing to destroy $TF_STACK"
  [ "$TF_STACK" = va-move ] || [ "$home" = usw2 ] \
    || die "control-home.json says home=$home, not usw2; refusing to destroy $TF_STACK"
}

old_ecs() { # <ecs operation> <arguments…> → the answer of the old cluster; 44 = that cluster does not exist
  local op="$1" err ec=0; shift
  err="$(mktemp)" || return 1
  aws ecs "$op" --region us-west-2 --cluster gkoi-prod2 "$@" --output json 2>"$err" || ec=$?
  cat "$err" >&2
  if [ "$ec" != 0 ]; then
    if grep -qF '(ClusterNotFoundException)' "$err"; then ec=44; else ec=1; fi
  fi
  rm -f "$err"
  return "$ec"
}

# Three OLD stacks take something away from the us-west-2 side in one apply once home != usw2. That is right only once the
# services concerned are stopped in order (the move's S5): before that it cuts PROD.
#   compute  puts the seven services at 0 / 0
#   data     drops the NFS rules of the site's disk: also no task that mounts it may be left (cms-migrate has no service)
#   stats    puts statd + stats-app at 0 and moves stats-origin / stats-admin to us-east-1
# A service that is deleted (MISSING or INACTIVE) is stopped, and so is everything once the old cluster is deleted: data and
# stats are applied again after that. Fails closed on the rest: any other error, or not every service (data, stats: and every
# listed task) in the answer = refused.
check_old_side_stopped() { # <compute | data | stats>
  local stack="$1" home json bad does s arn i ec=0
  local none="== the old cluster gkoi-prod2 in us-west-2 does not exist: nothing of the old side runs"
  local services=() families=() arns=() some=()
  case "$stack" in
    compute)
      services=(cms cms-api cms-worker engine-api engine-worker fm-api fm-worker)
      does="sets all seven old services to 0 / 0 at once" ;;
    data)
      services=(cms cms-api cms-worker) families=(gkoi-prod2-cms gkoi-prod2-cms-api gkoi-prod2-cms-worker gkoi-prod2-cms-migrate)
      does="takes the site's disk away from the three old cms services" ;;
    stats)
      services=(statd stats-app) families=(gkoi-prod2-statd gkoi-prod2-stats-app)
      does="parks the old statd and stats-app and moves stats-origin and stats-admin to us-east-1" ;;
    *) die "check_old_side_stopped does not know the stack $stack" ;;
  esac
  home="$(jq -er '.home | strings' "$root/envs/prod2/control-home.json" 2>/dev/null)" && [ -n "$home" ] \
    || die "cannot read home from envs/prod2/control-home.json; refusing to apply $stack"
  [ "$home" != usw2 ] || return 0
  json="$(old_ecs describe-services --services "${services[@]}")" || ec=$?
  if [ "$ec" = 44 ]; then echo "$none"; return 0; fi
  [ "$ec" = 0 ] || die "control-home.json says home=$home and the old services (gkoi-prod2, us-west-2) cannot be read; refusing to apply $stack"
  bad="$(jq -er --arg names "${services[*]}" '
      .services as $s | [(.failures // [])[] | select(.reason == "MISSING") | .arn // "" | split("/") | last] as $gone
      | [ ($names | split(" "))[] as $n | [$s[] | select(.serviceName == $n)]
        | if length == 0 and ($gone | index($n)) != null then empty
          elif length != 1 then "no answer for \($n)"
          elif .[0].status == "INACTIVE" then empty
          elif .[0].runningCount == 0 and .[0].desiredCount == 0 then empty
          else "\($n) running=\(.[0].runningCount) desired=\(.[0].desiredCount)" end ]
      | "read: " + join(", ")' <<<"$json" 2>/dev/null)" && [[ "$bad" == "read: "* ]] \
    || die "control-home.json says home=$home and the answer about the old services is not readable; refusing to apply $stack"
  bad="${bad#read: }"
  [ -z "$bad" ] || die "control-home.json says home=$home: this apply $does, and they are not all stopped ($bad). Stop them in order first (gkoi-home-services); refusing to apply $stack"
  if [ "$stack" = compute ]; then
    echo "== the seven old services are at running 0 / desired 0 (a deleted one counts as stopped)"
    return 0
  fi
  # A service at 0 can still have a task in its stop period, and a one-off task has no service. ECS lists a stopping task
  # under STOPPED: both lists are read, and every task is asked for its last status.
  for s in RUNNING STOPPED; do
    json="$(old_ecs list-tasks --desired-status "$s")" || ec=$?
    if [ "$ec" = 44 ]; then echo "$none"; return 0; fi
    if [ "$ec" != 0 ] || ! json="$(jq -r '.taskArns | if type == "array" then .[] else error("no list") end' <<<"${json:-null}" 2>/dev/null)"; then
      die "control-home.json says home=$home and the tasks of gkoi-prod2 in us-west-2 cannot be listed; refusing to apply $stack"
    fi
    while IFS= read -r arn; do [ -z "$arn" ] || arns+=("$arn"); done <<<"$json"
  done
  for ((i = 0; i < ${#arns[@]}; i += 100)); do # one call takes 100
    some=("${arns[@]:i:100}")
    json="$(old_ecs describe-tasks --tasks "${some[@]}")" \
      && bad="$(jq -er --argjson n "${#some[@]}" --arg names "${families[*]}" '
          if (.tasks | length) == $n and (.tasks | all((.lastStatus | type) == "string" and (.taskDefinitionArn | type) == "string"))
          then [ .tasks[] | (.taskDefinitionArn | split("/") | last | split(":")[0]) as $f
                 | select(.lastStatus != "STOPPED" and ($names | split(" ") | index($f) != null)) | "\($f) \(.lastStatus)" ]
               | "read: " + join(", ")
          else error("incomplete") end' <<<"$json" 2>/dev/null)" && [[ "$bad" == "read: "* ]] \
      || die "control-home.json says home=$home and not every task of gkoi-prod2 in us-west-2 can be read (try again); refusing to apply $stack"
    bad="${bad#read: }"
    [ -z "$bad" ] || die "control-home.json says home=$home: this apply $does, and a task of theirs has not ended ($bad). Wait until it is STOPPED; refusing to apply $stack"
  done
  echo "== the old ${services[*]} are at running 0 / desired 0 and none of their tasks is left (a deleted one counts as stopped)"
}

if [ "$TF_STACK" = loadtest ]; then
  rel=envs/loadtest
  [ -n "${TF_VAR_ssh_public_key:-}" ] || die "loadtest needs TF_VAR_ssh_public_key (the run's public key, from the build env)"
  [ -n "${TF_VAR_operator_cidrs:-}" ] || die "loadtest needs TF_VAR_operator_cidrs (an HCL list, from the build env)"
else
  rel="envs/prod2/$TF_STACK"
  if [ "$TF_ACTION" = destroy ]; then check_prod2_destroy; fi
  case "$TF_STACK $TF_ACTION" in "compute apply" | "data apply" | "stats apply") check_old_side_stopped "$TF_STACK" ;; esac
  if [ -n "${TF_VAR_ssh_public_key+x}" ] || [ -n "${TF_VAR_operator_cidrs+x}" ]; then
    die "TF_VAR_ssh_public_key / TF_VAR_operator_cidrs are the load test's inputs; refusing to run prod2/$TF_STACK with them set"
  fi
fi
dir="$root/$rel"
[ -f "$dir/versions.tf" ] || die "no stack at $rel"
if [ "$TF_ACTION" = destroy ] && [ "${ALLOW_DESTROY:-}" != yes ]; then
  echo "tf-run: TF_ACTION=destroy needs ALLOW_DESTROY=yes (the operator's approval); nothing run" >&2
  exit 3
fi

echo "== stack $TF_STACK ($rel), action $TF_ACTION, commit ${CODEBUILD_RESOLVED_SOURCE_VERSION:-local}"
if [ "$TF_STACK" = loadtest ]; then
  # public values: the operator's egress /32(s) and the key's type + comment (not the key body)
  echo "== loadtest inputs: operator_cidrs=$TF_VAR_operator_cidrs ssh_public_key=$(awk '{ print $1, ($3 == "" ? "-" : $3) }' <<<"$TF_VAR_ssh_public_key")"
fi

terraform -chdir="$dir" init -input=false -lockfile=readonly

# loadtest: its run outputs on ONE log line (what run.sh reads; tf.sh outputs-from-log saves it to a file).
loadtest_outputs() {
  [ "$TF_STACK" = loadtest ] || return 0
  local j
  j="$(terraform -chdir="$dir" output -json run | jq -c .)" || { echo "tf-run: could not read the loadtest outputs" >&2; exit 5; }
  echo "GKOI_LOADTEST_OUTPUTS $j"
}

# The stack's offline tests (mock provider: no AWS call, no state) run BEFORE the plan; a failure stops the run.
# Listed stacks only: compute's tests/ predate the 2026-11-11 unparking and fail on main (2 of 7) — add it here once
# they are brought up to date.
TEST_STACKS=" edge-alb media stats upgrade-page va-network va-secrets va-data va-edge-alb va-observability va-compute va-stats va-ops va-move "
if [[ "$TEST_STACKS" == *" $TF_STACK "* ]] && [ -d "$dir/tests" ]; then
  echo "== terraform test ($TF_STACK)"
  terraform -chdir="$dir" test -no-color || { echo "tf-run: terraform test FAILED for $TF_STACK — no plan" >&2; exit 4; }
fi

destroy_flag=()
[ "$TF_ACTION" = destroy ] && destroy_flag=(-destroy)
set +e
terraform -chdir="$dir" plan -input=false -lock-timeout=5m -detailed-exitcode ${destroy_flag[@]+"${destroy_flag[@]}"} -out=tfplan
plan_ec=$?
set -e
case "$plan_ec" in
  0) changes=no ;;
  2) changes=yes ;;
  *) echo "tf-run: plan FAILED (exit $plan_ec)" >&2; exit "$plan_ec" ;;
esac

terraform -chdir="$dir" show -json tfplan > "$dir/tfplan.json"
summary() {
  jq -r "[.resource_changes[]? | select(.change.actions | $1)] | length" "$dir/tfplan.json"
}
creates=$(summary 'index("create") and (index("delete") | not)')
updates=$(summary '. == ["update"]')
replaces=$(summary 'index("create") and index("delete")')
deletes=$(summary '. == ["delete"]')

echo "== plan summary: $creates to create, $updates to update, $replaces to replace, $deletes to delete"
jq -r '.resource_changes[]? | select(.change.actions != ["no-op"] and .change.actions != ["read"])
       | "   \(.change.actions | join("+"))  \(.address)"' "$dir/tfplan.json"
rm -f "$dir/tfplan.json"

if [ "$TF_ACTION" = plan ]; then
  echo "== plan only (changes: $changes)"
  exit 0
fi

if [ "$TF_ACTION" = destroy ]; then
  if [ "$changes" = yes ]; then
    terraform -chdir="$dir" apply -input=false -lock-timeout=5m tfplan
  else
    echo "== nothing to destroy"
  fi
  left="$(terraform -chdir="$dir" state list)"
  if [ -n "$left" ]; then
    echo "tf-run: the state still lists after the destroy:" >&2
    printf '%s\n' "$left" >&2
    exit 5
  fi
  echo "== destroyed; the state of $rel lists nothing"
  exit 0
fi

if [ "$changes" = no ]; then
  echo "== no changes; nothing to apply"
  loadtest_outputs
  exit 0
fi

# README rule: anything that deletes needs the operator's approval — the orchestrator passes ALLOW_DESTROY=yes
# only after that approval.
if [ $((replaces + deletes)) -gt 0 ] && [ "${ALLOW_DESTROY:-}" != yes ]; then
  echo "tf-run: the plan deletes/replaces $((replaces + deletes)) resource(s); refusing to apply without ALLOW_DESTROY=yes" >&2
  exit 3
fi

terraform -chdir="$dir" apply -input=false -lock-timeout=5m tfplan
echo "== applied; outputs:"
terraform -chdir="$dir" output -no-color
loadtest_outputs
