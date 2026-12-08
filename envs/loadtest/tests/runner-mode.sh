#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of tf.sh / destroy.sh RUNNER mode (no AWS credential on this box → the gkoi-infra-runner build), in a
# COMMITTED throwaway copy of tf.sh + destroy.sh + tools/gkoi-infra-run with a stub layout: the mode switch, plan /
# apply / destroy PREPARE the zip + start-build.json (gkoi-infra-run --dry-run: nothing uploaded, nothing started) with
# TF_STACK=loadtest, the right TF_ACTION, ALLOW_DESTROY only for destroy and the two TF_VAR_ inputs; outputs-from-log
# → output → what run.sh reads; destroy.sh prints the leftover queries instead of failing. No AWS, no terraform, no
# network (GKOI_LOADTEST_CIDRS is set). Run: envs/loadtest/tests/runner-mode.sh   (exit 0 = all ok)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SRC="$(cd "$D/../../.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
R="$W/repo"
mkdir -p "$R/tools/lib" "$R/envs/loadtest" "$W/home"
cp "$SRC/tools/gkoi-infra-run" "$R/tools/"; cp "$SRC/tools/lib/gkoi-tools.sh" "$R/tools/lib/"
cp "$SRC/envs/loadtest/tf.sh" "$SRC/envs/loadtest/destroy.sh" "$R/envs/loadtest/"
printf 'version: 0.2\n' > "$R/buildspec.yml"
printf '.terraform/\n*.tfvars\n' > "$R/.gitignore"
touch "$R/envs/loadtest/main.tf"
if ! { git -C "$R" init -q && git -C "$R" add -A && git -C "$R" -c user.name=t -c user.email=t@example.invalid commit -qm fixture; }; then
  echo "FAIL: cannot make the fixture repo"; exit 1
fi
TF="$R/envs/loadtest/tf.sh" RUNNER="$R/envs/loadtest/.terraform/runner"
fails=0; n=0
expect() { # <name> <want rc> <got rc> [<want text> <got text>]
  n=$((n + 1))
  if [ "$2" != "$3" ] || { [ $# -ge 5 ] && ! grep -qF -- "$4" <<<"$5"; }; then
    fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2)${4:+, want text '$4'}"; [ $# -lt 5 ] || sed 's/^/     /' <<<"$5"
  else echo "ok   $n: $1 → rc $3"; fi
}
# a clean env: no AWS credential, a throwaway HOME (the run's key is made there), the operator CIDR given
run() { env -i PATH="$PATH" HOME="$W/home" GKOI_LOADTEST_CIDRS=203.0.113.7/32 "$@" </dev/null 2>&1; }
ok_if() { if "$@"; then echo 0; else echo 1; fi; }   # a condition → "0" / "1" for expect
envval() { jq -r --arg n "$2" '[.environmentVariablesOverride[] | select(.name == $n) | .value] | if length == 0 then "<unset>" else .[0] end' "$1"; }

# --- the mode -------------------------------------------------------------------------------------------------------
out="$(run "$TF" mode)"; expect "no credential → runner" 0 $? "runner" "$out"
out="$(run AWS_PROFILE=x "$TF" mode)"; expect "AWS_PROFILE set → local" 0 $? "local" "$out"
out="$(run AWS_ACCESS_KEY_ID=x "$TF" mode)"; expect "AWS_ACCESS_KEY_ID set → local" 0 $? "local" "$out"
mkdir "$W/home/.aws"; out="$(run "$TF" mode)"; expect "a .aws directory in HOME → local" 0 $? "local" "$out"; rmdir "$W/home/.aws"
out="$(run AWS_PROFILE=x GKOI_LOADTEST_VIA=runner "$TF" mode)"; expect "GKOI_LOADTEST_VIA=runner wins" 0 $? "runner" "$out"
out="$(run GKOI_LOADTEST_VIA=cloud "$TF" mode)"; expect "a bad GKOI_LOADTEST_VIA refused" 2 $? "must be local or runner" "$out"

# --- plan / apply / destroy prepare, start nothing -------------------------------------------------------------------
out="$(run "$TF" plan)"
expect "runner plan prepares" 0 $? "NOTHING started" "$out"
J="$RUNNER/plan/start-build.json"
expect "  … the run's SSH key was made" 0 "$(ok_if [ -f "$W/home/.ssh/gkoi-loadtest.pub" ])"
expect "  … source.zip kept beside it" 0 "$(ok_if [ -s "$RUNNER/plan/source.zip" ])"
expect "  … TF_STACK=loadtest" 0 $? "loadtest" "$(envval "$J" TF_STACK)"
expect "  … TF_ACTION=plan" 0 $? "plan" "$(envval "$J" TF_ACTION)"
expect "  … TF_VAR_operator_cidrs from GKOI_LOADTEST_CIDRS" 0 $? '["203.0.113.7/32"]' "$(envval "$J" TF_VAR_operator_cidrs)"
expect "  … TF_VAR_ssh_public_key = the made key" 0 $? "$(cut -d' ' -f1-2 "$W/home/.ssh/gkoi-loadtest.pub")" "$(envval "$J" TF_VAR_ssh_public_key)"
expect "  … no ALLOW_DESTROY" 0 $? "<unset>" "$(envval "$J" ALLOW_DESTROY)"
expect "  … the orchestrator's steps printed" 0 $? "codebuild StartBuild with the JSON in $J" "$out"
expect "  … the work directory is gone" 0 "$(find "$RUNNER" -maxdepth 1 -name 'work.*' | wc -l)"
expect "  … the tree is still clean (runner files are git-ignored)" 0 "$(git -C "$R" status --porcelain | wc -l)"

out="$(run "$TF" apply)"
expect "runner apply without --yes (no terminal) refused" 2 $? "not confirmed" "$out"
out="$(run "$TF" apply --yes)"
expect "runner apply --yes prepares" 0 $? "NOTHING started" "$out"
J="$RUNNER/apply/start-build.json"
expect "  … TF_ACTION=apply" 0 $? "apply" "$(envval "$J" TF_ACTION)"
expect "  … no ALLOW_DESTROY" 0 $? "<unset>" "$(envval "$J" ALLOW_DESTROY)"
expect "  … both inputs" 0 $? '["203.0.113.7/32"]' "$(envval "$J" TF_VAR_operator_cidrs)"
expect "  … says how to keep the outputs" 0 $? "tf.sh outputs-from-log" "$out"
out="$(run "$TF" apply --yes --worktree)"
expect "runner apply --worktree refused" 2 $? "--worktree is for plan only" "$out"

# --- outputs: from the apply build's log to run.sh ------------------------------------------------------------------
out="$(run "$TF" output)"
expect "runner output before any saved outputs refused" 2 $? "tf.sh outputs-from-log" "$out"
printf '[Container] 2026/12/06 bash tools/tf-run.sh\n== applied; outputs:\nrun = {...}\n' > "$W/bad.log"
out="$(run "$TF" outputs-from-log "$W/bad.log")"
expect "a log without the outputs line refused" 2 $? "no 'GKOI_LOADTEST_OUTPUTS {…}' line" "$out"
printf 'GKOI_LOADTEST_OUTPUTS {"vpc_id":"vpc-1"}\n' > "$W/wrong.log"
out="$(run "$TF" outputs-from-log "$W/wrong.log")"
expect "an outputs line that is not the run outputs refused" 2 $? "is not the run outputs" "$out"
{ printf '[Container] 2026/12/06 Running command bash tools/tf-run.sh\n== applied; outputs:\n'
  printf 'GKOI_LOADTEST_OUTPUTS {"region":"us-west-2","media_public_ip":"198.51.100.10","media_private":"10.250.0.10","load_public_ip":"198.51.100.11","pool_count":2,"engine_commit":"abc123","engine_tag":"t","mediamtx_image":"i","media_type":"m7i.xlarge","load_type":"c7i.2xlarge"}\n'
  printf '[Container] 2026/12/06 Phase complete: BUILD State: SUCCEEDED\n'; } > "$W/apply.log"
out="$(run "$TF" outputs-from-log "$W/apply.log")"
expect "outputs-from-log saves the line" 0 $? "media 198.51.100.10, load 198.51.100.11" "$out"
out="$(run "$TF" output 2>/dev/null)"
expect "runner output = the saved run outputs (what run.sh reads)" 0 $? "198.51.100.10" "$(jq -er .media_public_ip <<<"$out")"
expect "  … run.sh's fields all there" 0 "$(jq -e '.media_private and .pool_count and .engine_tag and .mediamtx_image and .region and .media_type and .load_type' <<<"$out" >/dev/null; echo $?)"
out="$(run "$TF" state)"
expect "runner state refused (the destroy build checks it)" 2 $? "runner mode: no state here" "$out"

# --- destroy --------------------------------------------------------------------------------------------------------
out="$(run "$TF" destroy --yes)"
expect "runner destroy --yes prepares" 0 $? "NOTHING started" "$out"
J="$RUNNER/destroy/start-build.json"
expect "  … TF_ACTION=destroy" 0 $? "destroy" "$(envval "$J" TF_ACTION)"
expect "  … ALLOW_DESTROY=yes" 0 $? "yes" "$(envval "$J" ALLOW_DESTROY)"
expect "  … both inputs (the destroy plan needs them)" 0 $? '["203.0.113.7/32"]' "$(envval "$J" TF_VAR_operator_cidrs)"
expect "  … the saved outputs moved aside (none left, .pre-destroy kept)" 00 "$(ok_if [ ! -e "$RUNNER/outputs.json" ])$(ok_if [ -s "$RUNNER/outputs.json.pre-destroy" ])"
out="$(run "$R/envs/loadtest/destroy.sh" --yes)"
expect "destroy.sh in runner mode prepares, does not fail" 0 $? "PREPARED, NOT destroyed" "$out"
expect "  … prints the tag queries" 0 $? "ec2 describe-instances --filters Name=tag:purpose,Values=loadtest" "$out"
expect "  … and the /gkoi/loadtest/ role query" 0 $? "iam list-roles --path-prefix /gkoi/loadtest/" "$out"
out="$(run "$R/envs/loadtest/destroy.sh")"
expect "destroy.sh without --yes (no terminal) refused" 2 $? "preparing the runner destroy FAILED" "$out"
touch "$R/envs/loadtest/dirty.tf"
out="$(run "$TF" destroy --yes)"
expect "runner destroy on a dirty tree refused (committed code only)" 2 $? "destroy needs a clean gkoi-infra tree" "$out"

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
