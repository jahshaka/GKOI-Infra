#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of tools/tf-run.sh (the gkoi-infra-runner's build step) against fake-terraform, in a throwaway copy of
# the repo layout: TF_STACK=loadtest means envs/loadtest and nothing else outside envs/prod2/; destroy is for loadtest
# and va-* only (va-* by control-home.json's home, failing closed) and needs ALLOW_DESTROY=yes; the load test's TF_VAR_ inputs reach terraform for loadtest and are refused for a prod2
# stack; a loadtest apply logs ONE GKOI_LOADTEST_OUTPUTS line. No AWS call, no terraform. Run: tools/tests/tf-run/run.sh
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SRC="$D/../../tf-run.sh"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/repo/tools" "$W/repo/envs/loadtest" "$W/repo/envs/prod2/network" "$W/repo/envs/prod2/loadtest-x" "$W/bin"
cp "$SRC" "$W/repo/tools/tf-run.sh"
touch "$W/repo/envs/loadtest/versions.tf" "$W/repo/envs/prod2/network/versions.tf"
for s in compute va-data va-move; do mkdir -p "$W/repo/envs/prod2/$s"; touch "$W/repo/envs/prod2/$s/versions.tf"; done
HOMEF="$W/repo/envs/prod2/control-home.json"
printf '{"home":"usw2","idle_boot":[],"hold":[]}\n' > "$HOMEF"
cp "$D/fake-terraform" "$W/bin/terraform"
cp "$D/fake-aws" "$W/bin/aws"
chmod +x "$W/bin/aws"
T="$W/repo/tools/tf-run.sh"
export PATH="$W/bin:$PATH" FAKE_LOG="$W/calls.log"
KEYV="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGtestkeyonlyfortheplantest gkoi-loadtest"
CIDRV='["203.0.113.7/32"]'
fails=0; n=0
expect() { # <name> <want rc> <got rc> [<want text> <got text>]
  n=$((n + 1))
  if [ "$2" != "$3" ] || { [ $# -ge 5 ] && ! grep -qF -- "$4" <<<"$5"; }; then
    fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2)${4:+, want text '$4'}"; [ $# -lt 5 ] || sed 's/^/     /' <<<"$5"
  else echo "ok   $n: $1 → rc $3"; fi
}
calls() { if [ -f "$FAKE_LOG" ]; then wc -l < "$FAKE_LOG" | tr -d ' '; else echo 0; fi; }
run() { # env assignments… — runs tf-run.sh with a clean env + the given vars; prints its output
  : > "$FAKE_LOG"
  env -i PATH="$PATH" FAKE_LOG="$FAKE_LOG" HOME="$W" "$@" bash "$T" 2>&1
}

# --- the stack path -------------------------------------------------------------------------------------------------
out="$(run TF_STACK=loadtest TF_ACTION=plan TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV")"
expect "loadtest plan" 0 $? "stack loadtest (envs/loadtest)" "$out"
expect "loadtest plan ran terraform in envs/loadtest" 0 "$(grep -c -v -- "-chdir=$W/repo/envs/loadtest " "$FAKE_LOG")"
expect "loadtest plan: terraform saw both TF_VAR_ inputs" 1 "$(grep -cF " plan -input=false -lock-timeout=5m -detailed-exitcode -out=tfplan | key=$KEYV cidrs=$CIDRV" "$FAKE_LOG")"
expect "loadtest plan logs the cidrs and the key's type+comment, not its body" 0 $? \
  "operator_cidrs=$CIDRV ssh_public_key=ssh-ed25519 gkoi-loadtest" "$out"
n=$((n + 1)); if grep -qF AAAAC3Nza <<<"$out"; then fails=$((fails + 1)); echo "FAIL $n: the key body is in the log"; else echo "ok   $n: the key body is not in the log"; fi
out="$(run TF_STACK=network TF_ACTION=plan)"
expect "a prod2 stack still plans (envs/prod2/network)" 0 $? "stack network (envs/prod2/network)" "$out"
expect "  … in envs/prod2/network" 0 "$(grep -c -v -- "-chdir=$W/repo/envs/prod2/network " "$FAKE_LOG")"
for bad in ../loadtest envs/loadtest loadtest/ prod2/network ../../etc LOADTEST; do
  out="$(run TF_STACK="$bad" TF_ACTION=plan TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV")"
  expect "TF_STACK=$bad refused" 2 $? "TF_STACK must be a stack directory name" "$out"
done
out="$(run TF_STACK=loadtest-x TF_ACTION=plan)"
expect "an unknown stack name is looked for under envs/prod2 only" 2 $? "no stack at envs/prod2/loadtest-x" "$out"
expect "  … no terraform call for a refused stack" 0 "$(calls)"

# --- the inputs -----------------------------------------------------------------------------------------------------
out="$(run TF_STACK=loadtest TF_ACTION=plan TF_VAR_operator_cidrs="$CIDRV")"
expect "loadtest without TF_VAR_ssh_public_key refused" 2 $? "loadtest needs TF_VAR_ssh_public_key" "$out"
out="$(run TF_STACK=loadtest TF_ACTION=plan TF_VAR_ssh_public_key="$KEYV")"
expect "loadtest without TF_VAR_operator_cidrs refused" 2 $? "loadtest needs TF_VAR_operator_cidrs" "$out"
out="$(run TF_STACK=network TF_ACTION=plan TF_VAR_operator_cidrs="$CIDRV")"
expect "a prod2 stack with TF_VAR_operator_cidrs set refused" 2 $? "refusing to run prod2/network" "$out"
out="$(run TF_STACK=network TF_ACTION=apply TF_VAR_ssh_public_key="$KEYV")"
expect "a prod2 stack with TF_VAR_ssh_public_key set refused" 2 $? "refusing to run prod2/network" "$out"
expect "  … no terraform call" 0 "$(calls)"

# --- destroy --------------------------------------------------------------------------------------------------------
out="$(run TF_STACK=network TF_ACTION=destroy ALLOW_DESTROY=yes)"
expect "destroy of a prod2 stack refused (even with ALLOW_DESTROY)" 2 $? "TF_ACTION=destroy is for TF_STACK=loadtest and the va-* stacks only" "$out"
expect "  … no terraform call" 0 "$(calls)"
out="$(run TF_STACK=compute TF_ACTION=destroy ALLOW_DESTROY=yes)"
expect "destroy of compute refused (home=usw2 + flag)" 2 $? "TF_ACTION=destroy is for TF_STACK=loadtest and the va-* stacks only" "$out"
expect "  … no terraform call" 0 "$(calls)"
out="$(run TF_STACK=va-data TF_ACTION=destroy)"
expect "va-data destroy without ALLOW_DESTROY refused" 3 $? "needs ALLOW_DESTROY=yes" "$out"
expect "  … no terraform call" 0 "$(calls)"
out="$(run TF_STACK=va-data TF_ACTION=destroy ALLOW_DESTROY=yes)"
expect "va-data destroy with home=usw2 + flag" 0 $? "== destroyed; the state of envs/prod2/va-data lists nothing" "$out"
expect "  … planned with -destroy" 1 "$(grep -c ' plan .*-destroy -out=tfplan' "$FAKE_LOG")"
expect "  … applied that saved plan" 1 "$(grep -c ' apply .* tfplan ' "$FAKE_LOG")"
printf '{"home":"use1"}\n' > "$HOMEF"
out="$(run TF_STACK=va-data TF_ACTION=destroy ALLOW_DESTROY=yes)"
expect "va-data destroy with home=use1 refused" 2 $? "says home=use1, not usw2; refusing to destroy va-data" "$out"
expect "  … no terraform call" 0 "$(calls)"
out="$(run TF_STACK=va-move TF_ACTION=destroy ALLOW_DESTROY=yes)"
expect "va-move destroy with home=use1 + flag" 0 $? "== destroyed; the state of envs/prod2/va-move lists nothing" "$out"
out="$(run TF_STACK=va-move TF_ACTION=destroy)"
expect "va-move destroy without ALLOW_DESTROY refused" 3 $? "needs ALLOW_DESTROY=yes" "$out"
for content in 'not json' '{"home":"usw2"' '{"home":"usw2"} x' '{}' '{"home":null}' '{"home":""}' '{"home":["usw2"]}' ''; do
  printf '%s' "$content" > "$HOMEF"
  for s in va-data va-move; do
    out="$(run TF_STACK="$s" TF_ACTION=destroy ALLOW_DESTROY=yes)"
    expect "$s destroy refused when control-home.json is '$content'" 2 $? "cannot read home from envs/prod2/control-home.json" "$out"
    expect "  … no terraform call" 0 "$(calls)"
  done
done
rm -f "$HOMEF"
for s in va-data va-move; do
  out="$(run TF_STACK="$s" TF_ACTION=destroy ALLOW_DESTROY=yes)"
  expect "$s destroy refused without a control-home.json" 2 $? "cannot read home from envs/prod2/control-home.json" "$out"
  expect "  … no terraform call" 0 "$(calls)"
done
out="$(run TF_STACK=loadtest TF_ACTION=destroy TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV")"
expect "loadtest destroy without ALLOW_DESTROY refused" 3 $? "needs ALLOW_DESTROY=yes" "$out"
expect "  … no terraform call" 0 "$(calls)"
out="$(run TF_STACK=loadtest TF_ACTION=destroy ALLOW_DESTROY=no TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV")"
expect "loadtest destroy with ALLOW_DESTROY=no refused" 3 $? "needs ALLOW_DESTROY=yes" "$out"
out="$(run TF_STACK=loadtest TF_ACTION=destroy ALLOW_DESTROY=yes TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" \
  FAKE_CHANGES='[{"address":"aws_vpc.this","change":{"actions":["delete"]}}]')"
expect "loadtest destroy with ALLOW_DESTROY=yes" 0 $? "== destroyed; the state of envs/loadtest lists nothing" "$out"
expect "  … planned with -destroy" 1 "$(grep -c ' plan .*-destroy -out=tfplan' "$FAKE_LOG")"
expect "  … applied that saved plan" 1 "$(grep -c ' apply .* tfplan ' "$FAKE_LOG")"
out="$(run TF_STACK=loadtest TF_ACTION=destroy ALLOW_DESTROY=yes TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" \
  FAKE_STATE=aws_vpc.this)"
expect "loadtest destroy that leaves state fails" 5 $? "the state still lists after the destroy" "$out"
out="$(run TF_STACK=network TF_ACTION=plan)"
expect "a prod2 plan has no -destroy" 0 "$(grep -c -- '-destroy' "$FAKE_LOG")"

# --- apply of the old compute stack after the switch ----------------------------------------------------------------
tfcalls() { grep -c -v '^aws ' "$FAKE_LOG"; }
awscalls() { grep -c '^aws ' "$FAKE_LOG"; }
printf '{"home":"usw2"}\n' > "$HOMEF"
out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS_EC=1)"
expect "compute apply with home=usw2" 0 $? "== applied" "$out"
expect "  … asks nothing about the services" 0 "$(awscalls)"
printf '{"home":"use1"}\n' > "$HOMEF"
out="$(run TF_STACK=compute TF_ACTION=plan FAKE_ECS_EC=1)"
expect "compute plan with home=use1 stays allowed" 0 $? "== plan only" "$out"
expect "  … asks nothing about the services" 0 "$(awscalls)"
out="$(run TF_STACK=network TF_ACTION=apply FAKE_ECS_EC=1)"
expect "another stack's apply with home=use1 is not touched" 0 $? "== applied" "$out"
out="$(run TF_STACK=compute TF_ACTION=apply)"
expect "compute apply with home=use1 and all seven at 0 / 0" 0 $? "the seven old services are at running 0 / desired 0" "$out"
expect "  … applied" 1 "$(grep -c ' apply .* tfplan ' "$FAKE_LOG")"
for s in cms cms-api cms-worker engine-api engine-worker fm-api fm-worker; do
  out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS="(.services[] | select(.serviceName == \"$s\")).runningCount = 1")"
  expect "compute apply refused while $s still runs a task" 2 $? "not all stopped ($s running=1 desired=0)" "$out"
  expect "  … no terraform call" 0 "$(tfcalls)"
done
out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS='.services[0].desiredCount = 1')"
expect "compute apply refused while one is asked to run" 2 $? "not all stopped (cms running=0 desired=1)" "$out"
expect "  … no terraform call" 0 "$(tfcalls)"
out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS='del(.services[6]) | .failures = [{"reason":"MISSING"}]')"
expect "compute apply refused when one is not in the answer" 2 $? "fm-worker not found" "$out"
out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS='del(.services[2].runningCount)')"
expect "compute apply refused when a count is missing" 2 $? "cms-worker running=null desired=0" "$out"
out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS_EC=254)"
expect "compute apply refused when the read fails" 2 $? "cannot be read; refusing to apply compute" "$out"
expect "  … no terraform call" 0 "$(tfcalls)"
for raw in '' 'not json' '{}' '{"services":null}' '[]'; do
  out="$(run TF_STACK=compute TF_ACTION=apply FAKE_ECS_RAW="$raw")"
  expect "compute apply refused when the answer is '$raw'" 2 $? "refusing to apply compute" "$out"
  expect "  … no terraform call" 0 "$(tfcalls)"
done
for content in 'not json' '{}' '{"home":null}' '{"home":""}' ''; do
  printf '%s' "$content" > "$HOMEF"
  out="$(run TF_STACK=compute TF_ACTION=apply)"
  expect "compute apply refused when control-home.json is '$content'" 2 $? "cannot read home from envs/prod2/control-home.json" "$out"
  expect "  … no terraform call" 0 "$(tfcalls)"
done
rm -f "$HOMEF"
out="$(run TF_STACK=compute TF_ACTION=apply)"
expect "compute apply refused without a control-home.json" 2 $? "cannot read home from envs/prod2/control-home.json" "$out"

# --- the offline tests before a plan --------------------------------------------------------------------------------
out="$(run TF_STACK=va-ops TF_ACTION=plan)"
expect "a listed stack whose directory does not exist yet: refused, no terraform call" 2 $? "no stack at envs/prod2/va-ops" "$out"
expect "  … no terraform call" 0 "$(calls)"
for s in va-network va-secrets va-data va-edge-alb va-observability va-compute va-stats va-ops va-move; do
  mkdir -p "$W/repo/envs/prod2/$s/tests"; touch "$W/repo/envs/prod2/$s/versions.tf"
  out="$(run TF_STACK="$s" TF_ACTION=plan)"
  expect "$s plan runs its offline tests first" 0 $? "== terraform test ($s)" "$out"
done

# --- apply: the outputs line ----------------------------------------------------------------------------------------
out="$(run TF_STACK=loadtest TF_ACTION=apply TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" \
  FAKE_CHANGES='[{"address":"aws_vpc.this","change":{"actions":["create"]}}]')"
expect "loadtest apply logs one compact outputs line" 0 $? \
  'GKOI_LOADTEST_OUTPUTS {"media_public_ip":"198.51.100.10","load_public_ip":"198.51.100.11","engine_commit":"abc123"}' "$out"
expect "  … exactly one" 1 "$(grep -c '^GKOI_LOADTEST_OUTPUTS ' <<<"$out")"
out="$(run TF_STACK=loadtest TF_ACTION=apply TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" FAKE_PLAN_EC=0)"
expect "loadtest apply with no changes still logs the outputs line" 0 $? "GKOI_LOADTEST_OUTPUTS {" "$out"
out="$(run TF_STACK=network TF_ACTION=apply FAKE_CHANGES='[{"address":"x.y","change":{"actions":["create"]}}]')"
expect "a prod2 apply logs no loadtest outputs line" 0 "$(grep -c GKOI_LOADTEST_OUTPUTS <<<"$out")"
out="$(run TF_STACK=loadtest TF_ACTION=apply TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" \
  FAKE_CHANGES='[{"address":"aws_vpc.this","change":{"actions":["delete","create"]}}]')"
expect "a loadtest apply that replaces still needs ALLOW_DESTROY" 3 $? "refusing to apply without ALLOW_DESTROY=yes" "$out"
out="$(run TF_STACK=loadtest TF_ACTION=nuke TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV")"
expect "an unknown action refused" 2 $? "TF_ACTION must be plan, apply or destroy" "$out"

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
