#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of gkoi-infra-run's one-run-at-a-time lock (PROD-118 lessons 10 + 14) against fake-aws: --busy answers
# from the lock file (not pgrep), a second run is refused while the lock is held and uploads nothing, a run holds the
# lock while it goes and lets it go at the end. No AWS call. Run: tools/tests/infra-run/run.sh   (exit 0 = all ok)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-infra-run"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_LOG="$W/calls.log" FAKE_TOOL="$T" GKOI_INFRA_RUN_LOCK="$W/lock/run.lock" TMPDIR="$W"
: > "$FAKE_LOG"
fails=0; n=0
expect() { # <name> <want rc> <got rc> [<want text> <got text>]
  n=$((n + 1))
  if [ "$2" != "$3" ] || { [ $# -ge 5 ] && ! grep -qF -- "$4" <<<"$5"; }; then
    fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2)${4:+, want text '$4'}"; [ $# -lt 5 ] || sed 's/^/     /' <<<"$5"
  else echo "ok   $n: $1 → rc $3"; fi
}

out="$("$T" --busy 2>&1)"; expect "--busy, nothing running" 1 $? "free" "$out"

# this shell holds the lock (as a run in progress would). Lesson 10: the old pgrep check matched its own `bash -c`;
# --busy reads only the lock, so a shell whose text names gkoi-infra-run changes nothing.
mkdir -p "$W/lock"
exec 8>>"$GKOI_INFRA_RUN_LOCK"; flock -n 8 || { echo "FAIL: cannot take the test lock"; exit 1; }
echo "pid $$: a test holder" > "$GKOI_INFRA_RUN_LOCK"
out="$(bash -c ': gkoi-infra-run; "$0" --busy' "$T" 2>&1)"; expect "--busy while held (from a bash -c naming the tool)" 0 $? "busy: pid" "$out"
out="$("$T" network plan 2>&1)"; expect "a second run while held" 1 $? "another gkoi-infra-run holds" "$out"
up="$(grep -c '^s3 cp' "$FAKE_LOG")"; expect "nothing uploaded by the refused run" 0 "$up"
out="$("$T" network plan --dry-run 2>&1)"; expect "--dry-run needs no lock" 0 $? "DRY RUN" "$out"
flock -u 8; exec 8>&-

out="$("$T" network plan 2>&1)"; expect "a run when free" 0 $? "SUCCEEDED" "$out"
up="$(grep -c '^s3 cp' "$FAKE_LOG")"; expect "the run uploaded once" 1 "$up"
during="$(sed -n 's/^busy-during-run //p' "$FAKE_LOG")"; expect "--busy answered busy during the run" 0 "$during"
out="$("$T" --busy 2>&1)"; expect "--busy after the run" 1 $? "free" "$out"

# --- the loadtest stack, destroy, the TF_VAR_ inputs (2026-12-06) — in a COMMITTED throwaway copy of the tool + a stub
# layout, so apply / destroy (clean tree only) are testable whatever state this checkout is in. --dry-run: no AWS.
R="$W/repo"
mkdir -p "$R/tools/lib" "$R/envs/loadtest" "$R/envs/prod2/network"
cp "$T" "$R/tools/gkoi-infra-run"; cp "$D/../../lib/gkoi-tools.sh" "$R/tools/lib/"
printf 'version: 0.2\n' > "$R/buildspec.yml"
printf '.terraform/\n' > "$R/.gitignore"
touch "$R/envs/loadtest/main.tf" "$R/envs/prod2/network/main.tf"
for s in compute va-data va-compute; do mkdir -p "$R/envs/prod2/$s"; touch "$R/envs/prod2/$s/main.tf"; done
HOMEF="$R/envs/prod2/control-home.json"
printf '{"home":"usw2","idle_boot":[],"hold":[]}\n' > "$HOMEF"
if ! { git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -qm fixture; }; then
  echo "FAIL: cannot make the fixture repo"; exit 1
fi
RT="$R/tools/gkoi-infra-run"
KEYV="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGtestkeyonlyfortheplantest gkoi-loadtest"
CIDRV='["203.0.113.7/32"]'
dry() { # <args…> — a --dry-run in its own TMPDIR; sets $out, $rc and $J (the start-build.json path, if made)
  local t; t="$(mktemp -d "$W/dry.XXXXXX")"
  out="$(TMPDIR="$t" "$RT" "$@" --dry-run 2>&1)"; rc=$?
  J="$(find "$t" -name start-build.json | head -n 1)"
}
envval() { jq -r --arg n "$1" '[.environmentVariablesOverride[] | select(.name == $n) | .value] | if length == 0 then "<unset>" else .[0] end' "$J"; }

TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" dry loadtest plan
expect "loadtest plan accepted (envs/loadtest)" 0 "$rc" "TF_STACK=loadtest TF_ACTION=plan" "$out"
expect "  … TF_STACK=loadtest in start-build.json" 0 $? "loadtest" "$(envval TF_STACK)"
expect "  … TF_VAR_operator_cidrs forwarded" 0 $? "$CIDRV" "$(envval TF_VAR_operator_cidrs)"
expect "  … TF_VAR_ssh_public_key forwarded" 0 $? "$KEYV" "$(envval TF_VAR_ssh_public_key)"
expect "  … no ALLOW_DESTROY on a plan" 0 $? "<unset>" "$(envval ALLOW_DESTROY)"
dry loadtest plan
expect "loadtest plan without the inputs in the env: nothing forwarded (the runner refuses it)" 0 "$rc" "<unset>" "$(envval TF_VAR_operator_cidrs)"
TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" dry network plan
expect "a prod2 stack with the inputs set still prepares" 0 "$rc" "NOT forwarded (loadtest only)" "$out"
expect "  … TF_VAR_operator_cidrs NOT forwarded for prod2" 0 $? "<unset>" "$(envval TF_VAR_operator_cidrs)"
expect "  … TF_VAR_ssh_public_key NOT forwarded for prod2" 0 $? "<unset>" "$(envval TF_VAR_ssh_public_key)"
for bad in ../loadtest envs/loadtest ../../envs/loadtest/ prod2/network LOADTEST nosuch; do
  dry "$bad" plan
  expect "stack '$bad' refused" 1 "$rc" "no stack" "$out"
done
TF_VAR_ssh_public_key="$KEYV" TF_VAR_operator_cidrs="$CIDRV" dry loadtest destroy --allow-destroy --yes
expect "loadtest destroy --allow-destroy accepted" 0 "$rc" "TF_ACTION=destroy ALLOW_DESTROY=yes" "$out"
expect "  … TF_ACTION=destroy in start-build.json" 0 $? "destroy" "$(envval TF_ACTION)"
expect "  … ALLOW_DESTROY=yes in start-build.json" 0 $? "yes" "$(envval ALLOW_DESTROY)"
expect "  … the inputs forwarded for the destroy plan" 0 $? "$CIDRV" "$(envval TF_VAR_operator_cidrs)"
dry loadtest destroy --yes
expect "loadtest destroy without --allow-destroy refused" 1 "$rc" "destroy needs --allow-destroy" "$out"
dry network destroy --allow-destroy --yes
expect "destroy of a prod2 stack refused" 1 "$rc" "destroy is for the loadtest and va-* stacks only" "$out"
# va-* destroy goes by control-home.json's home; each content is committed, because destroy needs a clean tree
commit_home() { # <content> — or no argument: the file is removed
  if [ $# -eq 0 ]; then rm -f "$HOMEF"; else printf '%s' "$1" > "$HOMEF"; fi
  if ! { git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -qm home; }; then
    echo "FAIL: cannot commit the fixture's control-home.json"; exit 1
  fi
}
dry compute destroy --allow-destroy --yes
expect "destroy of compute refused (home=usw2 + flag)" 1 "$rc" "destroy is for the loadtest and va-* stacks only" "$out"
dry va-data destroy --yes
expect "va-data destroy without --allow-destroy refused" 1 "$rc" "destroy needs --allow-destroy" "$out"
dry va-data destroy --allow-destroy --yes
expect "va-data destroy with home=usw2 + flag accepted" 0 "$rc" "TF_STACK=va-data TF_ACTION=destroy ALLOW_DESTROY=yes" "$out"
expect "  … TF_ACTION=destroy in start-build.json" 0 $? "destroy" "$(envval TF_ACTION)"
expect "  … ALLOW_DESTROY=yes in start-build.json" 0 $? "yes" "$(envval ALLOW_DESTROY)"
commit_home '{"home":"use1"}'
dry va-data destroy --allow-destroy --yes
expect "va-data destroy with home=use1 refused" 1 "$rc" "says home=use1, not usw2; refusing to destroy va-data" "$out"
dry va-data destroy --yes
expect "va-data destroy with home=use1 refused without the flag too" 1 "$rc" "says home=use1, not usw2; refusing to destroy va-data" "$out"
dry va-compute destroy --allow-destroy --yes
expect "va-compute destroy with home=use1 refused (no va-* stack is excepted)" 1 "$rc" "says home=use1, not usw2; refusing to destroy va-compute" "$out"
dry va-gone apply --allow-destroy --yes
expect "a stack with no directory is refused" 1 "$rc" "no stack envs/prod2/va-gone" "$out"
for content in 'not json' '{"home":"usw2"} x' '{}' '{"home":""}'; do
  commit_home "$content"
  for s in va-data va-compute; do
    dry "$s" destroy --allow-destroy --yes
    expect "$s destroy refused when control-home.json is '$content'" 1 "$rc" "cannot read home from envs/prod2/control-home.json" "$out"
  done
done
commit_home
for s in va-data va-compute; do
  dry "$s" destroy --allow-destroy --yes
  expect "$s destroy refused without a control-home.json" 1 "$rc" "cannot read home from envs/prod2/control-home.json" "$out"
done
dry loadtest destroy --allow-destroy --yes --worktree
expect "destroy from the working tree refused" 1 "$rc" "runs committed code only" "$out"
dry loadtest plan --allow-destroy
expect "--allow-destroy on a plan refused" 1 "$rc" "--allow-destroy is for apply / destroy" "$out"
dry loadtest apply --yes
expect "loadtest apply accepted" 0 "$rc" "TF_ACTION=apply" "$out"
expect "  … no ALLOW_DESTROY on a plain apply" 0 $? "<unset>" "$(envval ALLOW_DESTROY)"
touch "$R/envs/loadtest/dirty.tf"
dry loadtest destroy --allow-destroy --yes
expect "destroy on a dirty tree refused" 1 "$rc" "destroy needs a clean gkoi-infra tree" "$out"
up="$(grep -c '^s3 cp' "$FAKE_LOG")"; expect "the dry runs uploaded nothing (still the one upload above)" 1 "$up"

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
