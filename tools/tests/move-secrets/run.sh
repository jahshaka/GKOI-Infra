#!/usr/bin/env bash
# Offline test of tools/gkoi-move-secrets and of the script its tasks run (envs/prod2/va-secrets/scripts/copy-secrets.sh)
# against fake-aws. No AWS call, no Docker. The same script under the REAL AWS CLI: real-cli.sh beside this file.
# Run: tools/tests/move-secrets/run.sh   (exit 0 = all steps as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"; T="$REPO/tools/gkoi-move-secrets"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir "$W/bin"; ln -s "$D/fake-aws" "$W/bin/aws"
export GKOI_AWS="$D/fake-aws" FAKE_STATE="$W/state.json" GKOI_POLL_SECONDS=0 GKOI_CONTROL_HOME_FILE="$W/home.json"
fx() { python3 -I "$D/fixture.py" "$@"; }
fresh() { fx init "$FAKE_STATE" "$REPO" "$W/bin"; echo '{"home":"usw2"}' >"$W/home.json"; }
change() { fx set "$FAKE_STATE" "$1"; }
fails=0 n=0
step() { # <expected rc> <expected text> <expected facts | -> <args…>
  local rc want="$1" text="$2" facts="$3" out got leaked; shift 3; n=$((n + 1))
  out="$("$T" "$@" 2>&1)"; rc=$?; got="$(fx facts "$FAKE_STATE")"
  printf '%s\n' "$out" >"$W/out"; leaked="$(fx leaks "$FAKE_STATE" "$W/out")"
  if [ "$rc" != "$want" ] || ! grep -qF -- "$text" <<<"$out" || { [ "$facts" != - ] && [ "$got" != "$facts" ]; } || [ "$leaked" != 0 ]; then
    fails=$((fails + 1)); echo "FAIL $n: $* → rc $rc (want $want), want text '$text', facts '$got' (want '$facts'), values shown: $leaked"
    [ "$leaked" != 0 ] || sed 's/^/     /' "$W/out"
  else echo "ok   $n: $* → rc $rc; $text; $got"; fi
}
DONE="wrong=0 puts=45 puts_elsewhere=0 aws_calls=yes"
NOCALL="wrong=45 puts=0 puts_elsewhere=0 aws_calls=no"

n=$((n + 1)); if fx names "$REPO"; then echo "ok   $n: names.json = the code's lists"; else fails=$((fails + 1)); echo "FAIL $n: names"; fi

fresh
step 1 "NOT passed, group(s): cms engine fm stats edge-media game" "wrong=45 puts=0 puts_elsewhere=0 aws_calls=yes" check
step 0 "OK: copy: 50 secrets pass: 42 equal, 5 empty/empty, 3 built with the new host" "$DONE" copy --yes
step 0 "OK: check: 50 secrets pass: 42 equal, 5 empty/empty, 3 built with the new host" "$DONE" check
step 0 "gkoi/prod2/cms/COMMERCE_PAYOUT_KEY           old=empty    new=empty    empty/empty" "$DONE" check --group cms
step 0 "equal=no, host=new" "$DONE" check --group engine
step 0 "OK: copy: 50 secrets" "$DONE" copy --yes # a repeat writes nothing
change 'E["gkoi/prod2/cms/APP_API_SECRET"] = E["gkoi/prod2/cms/APP_API_SECRET"].rstrip("\n")'
step 1 "FAIL  gkoi/prod2/cms/APP_API_SECRET                old=24       new=23       equal=no" - check --group cms
step 0 "OK: copy: 10 secrets" "wrong=0 puts=46 puts_elsewhere=0 aws_calls=yes" copy --yes --group cms

# empty on both sides: only for the names in may_be_empty
fresh; change 'W["gkoi/prod2/stats/DB_PASSWORD"] = None'
step 1 "FAIL  gkoi/prod2/stats/DB_PASSWORD                 old=empty    new=empty    empty but required" - check --group stats
step 1 "FAIL  gkoi/prod2/stats/DB_PASSWORD                 old=empty    new=empty    empty but required" - copy --yes --group stats
fresh; change 'W["gkoi/prod2/engine/REDIS_URL"] = None'
step 1 "FAIL  gkoi/prod2/move/engine-old-redis-url         old=empty    new=empty    empty but required" - copy --yes --group engine
step 1 "FAIL  gkoi/prod2/engine/REDIS_URL                  old=empty    new=empty    empty but required" - check --group engine
fresh; change 'W["gkoi/prod2/edge/site-roles-door"] = None'
step 0 "ok    gkoi/prod2/edge/site-roles-door              old=empty    new=empty    empty/empty" - copy --yes --group edge-media
fresh; change 'W["gkoi/prod2/cms/SMTP_PASS"] = "SEKRET-smtp-pass"' # a listed name with a value is an ordinary one
step 1 "FAIL  gkoi/prod2/cms/SMTP_PASS                     old=16       new=empty    equal=no" - check --group cms
step 0 "ok    gkoi/prod2/cms/SMTP_PASS                     old=16       new=16       equal=yes" - copy --yes --group cms

# empty on one side only
fresh; change 'E["gkoi/prod2/game/results-key"] = "SEKRET-stray-value"; W["gkoi/prod2/game/results-key"] = None'
step 1 "FAIL  gkoi/prod2/game/results-key                  old=empty    new=18       equal=no" - check --group game
step 1 "FAIL  gkoi/prod2/game/results-key" "wrong=44 puts=1 puts_elsewhere=0 aws_calls=yes" copy --yes --group game # the stray value is left alone
fresh; change 'S["names"]["groups"]["game"].remove("gkoi/prod2/game/results-key")'
n=$((n + 1)); out="$("$T" check --group game 2>&1)"; rc=$?
if [ $rc = 1 ] && grep -qF "no single row in the log" <<<"$out"; then echo "ok   $n: a secret the task does not know fails"; else fails=$((fails + 1)); echo "FAIL $n: rc $rc: $out"; fi

# the three built URLs
fresh; change 'E["gkoi/prod2/engine/REDIS_URL"] = W["gkoi/prod2/engine/REDIS_URL"]'
step 1 "equal=yes, host=no" - check --group engine
fresh; change 'E["gkoi/prod2/cms/RATE_LIMIT_REDIS_URL"] = new_url("cms") + "/0"'
step 1 "equal=no, host=no" - check --group cms # the new host, but not the old database number
fresh; change 'E["gkoi/prod2/fm/valkey"] = None'
step 1 "code=UnexpectedShape" - copy --yes --group fm
fresh; change 'W["gkoi/prod2/fm/REDIS_URL"] += "?SEKRET=1"'
step 1 "code=UnexpectedShape" - copy --yes --group fm

# failures never show a value
fresh; change 'S["put_adds"] = "\n"'
step 1 "NOT passed" - copy --yes
fresh; change 'S["denied"] = ["gkoi/prod2/stats/DB_PASSWORD"]'
step 1 "ERR name=gkoi/prod2/stats/DB_PASSWORD op=get-us-west-2 code=AccessDeniedException" - copy --yes --group stats
fresh; change 'S["put_quotes_value"] = True'
step 1 "op=put code=LocalError" "wrong=45 puts=0 puts_elsewhere=0 aws_calls=yes" copy --yes
fresh; change 'S["extra_log"] = ["ROW " + W["gkoi/prod2/stats/DB_PASSWORD"], W["gkoi/prod2/fm/VAULT_MASTER_KEY"]]'
step 0 "2 unexpected log line(s), not shown" - copy --yes --group game

# refusals
fresh
step 1 "add --yes" "$NOCALL" copy
step 1 "unknown group" "$NOCALL" check --group nope
step 2 "gkoi-move-secrets check" "$NOCALL" move
echo '{"home":"use1"}' >"$W/home.json"
step 1 "copy REFUSED: the control plane's home is 'use1'" "$NOCALL" copy --yes
step 1 "NOT passed" - check --group game # check still runs there
fresh; echo '{"home":' >"$W/home.json"
step 1 "copy REFUSED: cannot read the home" "$NOCALL" copy --yes
echo '{}' >"$W/home.json"
step 1 "copy REFUSED: cannot read the home" "$NOCALL" copy --yes
rm "$W/home.json"
step 1 "copy REFUSED: cannot read the home" "$NOCALL" copy --yes
fresh; change 'S["run_config"]["home"] = "use1"'
step 1 "applied with a home other than usw2" "wrong=45 puts=0 puts_elsewhere=0 aws_calls=yes" copy --yes
fresh; change 'S["run_config"]["target_region"] = "us-west-2"'
step 1 "REFUSED: the run config's target is not us-east-1" - copy --yes
fresh; change 'S["run_config"]["cluster_arn"] = "arn:aws:ecs:us-west-2:1:cluster/gkoi-prod2"'
step 1 "REFUSED: the run config's target is not us-east-1" - check
fresh; change 'S["task_env"]["TARGET_REGION"] = "us-west-2"'
step 1 "REFUSED reason=target-region" "wrong=45 puts=0 puts_elsewhere=0 aws_calls=yes" copy --yes
fresh; change 'S["task_env"]["CONTROL_HOME"] = "use1"'
step 1 "REFUSED reason=home" "wrong=45 puts=0 puts_elsewhere=0 aws_calls=yes" copy --yes

echo "$((n - fails))/$n steps as expected"; [ "$fails" = 0 ]
