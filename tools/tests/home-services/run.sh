#!/usr/bin/env bash
# Offline tests of tools/gkoi-home-services against fake-aws: every refusal of a start (and that nothing was changed), the
# order of a stop, draining tasks, a worker that did not end cleanly, the normal limits out of the committed code, what "healthy" needs.
# Run: tools/tests/home-services/run.sh   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0 GKOI_POLL_MAX=12 GKOI_MOVE_LOCK="$W/state.lock" GKOI_MOVE_LOCK_WAIT=0
# The tool in a tree of its own, with the repo's real limits: control-home.json is part of what is tested.
R="$W/repo"
mkdir -p "$R/tools/lib"
cp "$REPO/tools/gkoi-home-services" "$R/tools/"; cp "$REPO/tools/lib/gkoi-tools.sh" "$R/tools/lib/"
fresh_code() {
  local f
  for f in site-roles.json va-edge-alb/variables.tf va-compute/variables.tf {,va-}stats/variables.tf va-stats/services.tf stats/stack/services.tf; do
    mkdir -p "$(dirname "$R/envs/prod2/$f")"; cp "$REPO/envs/prod2/$f" "$R/envs/prod2/$f"
  done
  # The tool still reads the usw2 side's limits from the old directories: here they hold copies of the new stacks' files.
  for f in edge-alb compute; do mkdir -p "$R/envs/prod2/$f"; cp "$REPO/envs/prod2/va-$f/variables.tf" "$R/envs/prod2/$f/"; done
}
fresh_code
T="$R/tools/gkoi-home-services"
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>

ALL=(cms cms-api cms-worker engine-api engine-worker fm-api fm-worker stats-app statd)
FINAL='{"db.cms":"final","db.cms.freshness":"t","db.engine":"final","db.fm":"final","db.stats":"final","efs.cms":"final","efs.stats":"final","boxes":5}'
S8="$(jq -c '.boxes = 0' <<<"$FINAL")"
# world <home> <markers | null> <old side: up|down|gone> <new side: up|down|gone> [<jq filter on the world>]
world() {
  : >"$W/calls.log"
  echo "{\"home\":\"$1\",\"idle_boot\":[],\"hold\":[]}" >"$R/envs/prod2/control-home.json"
  jq -n --arg m "$2" --arg old "$3" --arg new "$4" '
    def side($s): if $s == "gone" then {} else ($ARGS.positional | map({(.): (if $s == "up"
        then {desired: 1, running: 1, limits: [1, 1], tasks: {(. + "-t1"): {last: "RUNNING", exit: null, left: 1}}}
        else {desired: 0, running: 0, limits: [0, 0], tasks: {}} end)}) | add) end;
    {marker: (if $m == "null" then null else $m end), fail: [], exit: {}, unhealthy: [], sick: [], stuck: [], rollback: [], forgets: [], oneoff: {}, mute: [], halflist: [], drain: 1,
     regions: {"us-west-2": side($old), "us-east-1": side($new)}}' --args "${ALL[@]}" | jq -c "${5:-.}" >"$W/world.json"
}
OUT="" YES=(--yes --stop-live-side)
step() { # <expected rc> <expected text> <args…>; a stop also gets what YES holds
  local rc want="$1" text="$2"; shift 2
  if [ "${1:-}" = stop ]; then OUT="$("$T" "$@" "${YES[@]}" 2>&1)"; rc=$?; else OUT="$("$T" "$@" 2>&1)"; rc=$?; fi
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$* -> rc $rc, '$text'"
  else bad "$* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$OUT"; fi
}
changes() { grep -E 'register-scalable-target|update-service' "$W/calls.log"; }
nothing() { if changes >/dev/null || grep -q put-parameter "$W/calls.log"; then bad "something was changed: $(grep -E 'register-scalable-target|update-service|put-parameter' "$W/calls.log")"; else ok "nothing changed"; fi; }
refused() { step 1 "$1" "${@:2}"; nothing; }
of() { jq -r --arg r "$1" --arg s "$2" '.regions[$r][$s] | "\(.desired) \(.running) \(.limits | join("/"))"' "$W/world.json"; }

echo "--- usage"
world usw2 '{}' up down
step 2 "gkoi-home-services stop"
step 2 "gkoi-home-services stop" restart --home usw2 cms
refused "--home is required" stop cms
refused "not a side stop knows" stop --home both cms
refused "not a side start knows" start --home us-east-1 cms
refused "--yes and --stop-live-side belong to stop" start --home usw2 --yes cms
refused "unknown service 'fm-web'" stop --home usw2 cms fm-web
refused "unknown service 'cms cms-api'" stop --home usw2 "cms cms-api"
refused "name the services to stop" stop --home usw2
refused "unknown argument --force" start --home usw2 --force cms
refused "--back belongs to" stop --home usw2 --back cms
world use1 "$FINAL" down down; refused "--back belongs to" start --home use1 --back cms

echo "--- start in us-west-2: refusals"
world use1 '{}' down down; refused "home = use1: the old side does not start" start --home usw2 cms
for p in cms engine fm stats; do
  world usw2 "{\"db.$p\":\"final\"}" down down; refused "db.$p = final" start --home usw2 stats-app
  world use1 "{\"db.$p\":\"final\"}" down down; refused "db.$p = final" start --home usw2 --back stats-app
done
world usw2 '{"boxes":1}' down down; refused "past the point of no return" start --home usw2 cms
world use1 '{"boxes":1}' down down; refused "past the point of no return" start --home usw2 --back cms
world usw2 '{}' down down '.regions["us-east-1"]["fm-worker"].running = 1'; refused "us-east-1 is not off" start --home usw2 cms
world use1 '{}' down down '.regions["us-east-1"]["fm-api"].desired = 1'; refused "us-east-1 is not off" start --home usw2 --back cms
world use1 '{}' down down '.fail = ["ecs describe-services us-east-1"]'; refused "cannot read the services in us-east-1" start --home usw2 --back cms
world usw2 '{}' down down '.fail = ["ecs describe-services us-east-1"]'; refused "cannot read the services in us-east-1" start --home usw2 cms

echo "--- start in us-east-1: refusals"
world usw2 "$FINAL" down down; refused "before the switch nothing starts in us-east-1" start --home use1 cms
GKOI_HOME_REGION=us-east-1 refused "before the switch nothing starts" start --home use1 cms
for s in "${ALL[@]}"; do
  case "$s" in cms*) p=cms ;; engine*) p=engine ;; fm*) p=fm ;; *) p=stats ;; esac
  for v in ready copied unfenced; do
    world use1 "$(jq -c --arg k "db.$p" --arg v "$v" '.[$k] = $v' <<<"$FINAL")" down down
    refused "$s: db.$p = $v, not final" start --home use1 "$s"
  done
  world use1 "$(jq -c --arg k "db.$p" 'del(.[$k])' <<<"$FINAL")" down down; refused "$s: db.$p = none" start --home use1 "$s"
done
# Every service that mounts a copied disk. The disk tool's companion keys (.at, .execution) never stand in for the marker.
for m in cms:cms cms-api:cms cms-worker:cms statd:stats; do
  s="${m%:*}" k="efs.${m#*:}"
  for v in none copied copying copying-final failed; do
    world use1 "$(jq -c --arg k "$k" --arg v "$v" '(if $v == "none" then del(.[$k]) else .[$k] = $v end) | .[$k + ".at"] = "final" | .[$k + ".execution"] = "final"' <<<"$FINAL")" down down
    refused "$s: $k = $v, not final" start --home use1 "$s"
  done
done
world use1 "$(jq -c '.["efs.cms.at"] = "2026-12-24T05:20:00Z" | .["efs.cms.execution"] = "arn:x"' <<<"$FINAL")" down down; step 0 "OK: started" start --home use1 cms
for b in 0 1 4; do world use1 "$(jq -c ".boxes = $b" <<<"$FINAL")" down down; refused "boxes = $b, not 5" start --home use1 engine-worker; done
world use1 "$(jq -c 'del(.boxes)' <<<"$FINAL")" down down; refused "boxes = 0, not 5" start --home use1 engine-worker
world use1 "$S8" down down; refused "boxes = 0, not 5" start --home use1 engine-api engine-worker # one refused service stops them all
world use1 "$FINAL" down down '.regions["us-west-2"]["cms-worker"].running = 1'; refused "us-west-2 is not off" start --home use1 cms
world use1 "$FINAL" down down '.fail = ["ecs describe-services us-west-2"]'; refused "us-west-2 is not off" start --home use1 fm-worker

echo "--- the other side is off: every service of the product, its tasks and its limits, both ways"
for side in usw2 use1; do
  if [ "$side" = usw2 ]; then other=us-east-1 m='{}'; else other=us-west-2 m="$FINAL"; fi
  for pair in cms:cms-api cms-api:cms cms-worker:cms cms:cms-worker engine-api:engine-worker engine-worker:engine-api fm-api:fm-worker fm-worker:fm-api statd:stats-app stats-app:statd; do
    s="${pair%:*}" o="${pair#*:}"
    world "$side" "$m" down down ".regions[\"$other\"][\"$o\"] |= (.desired = 1 | .running = 1)"; refused "not at 0 in $other: $o" start --home "$side" "$s"
    world "$side" "$m" down down ".regions[\"$other\"][\"$o\"].tasks = {\"$o-t1\": {last: \"RUNNING\", stopping: true, exit: null, left: 9}}"
    refused "a task has not ended in $other: gkoi-prod2-$o $o-t1 is STOPPING" start --home "$side" "$s" # counts 0 and drains
    world "$side" "$m" down down ".regions[\"$other\"][\"$o\"].limits = [0, 1]"; refused "the limits in $other are not 0/0: $o 0/1" start --home "$side" "$s"
  done
  world "$side" "$m" down down ".regions[\"$other\"].cms.limits = null"; refused "are not 0/0: cms none" start --home "$side" cms
  world "$side" "$m" down down ".mute = [\"cms-api\"]"; refused "$other did not answer for every service" start --home "$side" cms
  world "$side" "$m" down down ".oneoff[\"$other\"] = {\"x\": [\"gkoi-prod2-cms-worker\", \"RUNNING\"]}"; refused "gkoi-prod2-cms-worker x is RUNNING" start --home "$side" cms # run by hand
  done3=".regions[\"$other\"].cms.tasks = {\"cms-t1\": {last: \"STOPPED\", exit: 0}}"
  world "$side" "$m" down down "$done3 | .halflist = [\"$other\"]"; refused "cannot read every task in $other" start --home "$side" cms
  world "$side" "$m" down down "$done3"; step 0 "OK: started" start --home "$side" cms # an ended task is no task
  world "$side" "$m" down down ".fail = [\"ecs list-tasks $other\"]"; refused "cannot list the tasks in $other" start --home "$side" cms
  world "$side" "$m" down down ".fail = [\"ecs describe-tasks $other\"] | $done3"; refused "cannot read every task in $other" start --home "$side" cms
  world "$side" "$m" down down ".fail = [\"application-autoscaling describe-scalable-targets $other\"]"; refused "cannot read the limits in $other" start --home "$side" cms
done
world usw2 '{}' down down '.regions["us-east-1"].statd.running = 1'; step 0 "OK: started" start --home usw2 cms # another product's API may run

echo "--- the marker lock"
world use1 "$FINAL" down down
exec 8>"$W/state.lock"; flock 8
refused "the marker lock $W/state.lock is held" start --home use1 cms
exec 8>&-
step 0 "OK: started" start --home use1 cms
lock_during() { jq -r '.lock_seen | to_entries | map("\(.key)=\(.value)") | sort | join(" ")' "$W/world.json"; }
eq "held from the markers to the last change, not while waiting" "$(lock_during)" \
  "application-autoscaling register-scalable-target=held ecs update-service=held elbv2 describe-target-health=free ssm get-parameter=held ssm put-parameter=held"

echo "--- unknown is never fine"
for side in usw2 use1; do
  for m in null 'None' '[]' '"final"' '{} {}' '{"boxes":"5"}' '{"boxes":null}' '{"boxes":6}' '{"boxes":2.5}' '{"db.cms":true}' '{"efs.cms":1}' '{"started.cms":true}'; do
    world "$side" "$m" down down; refused "the markers cannot be read" start --home "$side" cms
  done
  world "$side" "$FINAL" down down '.fail = ["ssm get-parameter"]'; refused "the markers cannot be read" start --home "$side" cms
  for f in '' '{}' 'not json' '{"home":"elsewhere"}' '{"home":null}'; do
    world "$side" "$FINAL" down down; echo "$f" >"$R/envs/prod2/control-home.json"; refused 'no usable "home"' start --home "$side" cms
  done
  world "$side" "$FINAL" down down; rm "$R/envs/prod2/control-home.json"; refused 'no usable "home"' start --home "$side" cms
done
world use1 "$FINAL" down gone; refused "no such active service in us-east-1: cms" start --home use1 cms

echo "--- the normal limits come from the code"
for side in usw2 use1; do
  va=""; [ "$side" = usw2 ] || va=va-
  world "$side" "$([ "$side" = usw2 ] && echo '{}' || echo "$FINAL")" down down
  step 0 "DRY RUN: nothing was changed" start --home "$side" --dry-run "${ALL[@]}"; nothing
  for l in "cms: normal limits 1/1 (envs/prod2/${va}edge-alb/variables.tf)" "cms-api: normal limits 1/1 (envs/prod2/${va}edge-alb/variables.tf)" \
    "engine-worker: normal limits 1/1 (envs/prod2/${va}compute/variables.tf)" "cms-worker: normal limits 1/1 (envs/prod2/site-roles.json)" \
    "statd: normal limits 1/1 (envs/prod2/${va}stats/variables.tf)"; do
    if grep -qF "$side $l" <<<"$OUT"; then ok "$side $l"; else bad "no '$side $l' in: $OUT"; fi
  done
  eq "$side: changing calls printed" "$(grep -cE '^  \$ aws (application-autoscaling register-scalable-target|ecs update-service) ' <<<"$OUT")" 18
done
if grep -qF "stats-app: normal limits 1/1 (envs/prod2/va-stats/services.tf)" <<<"$OUT"; then ok "stats-app from services.tf"; else bad "$OUT"; fi
sed -i 's/fm-worker     = { min = 1, max = 1 }/fm-worker     = { min = 2, max = 3 }/' "$R/envs/prod2/va-compute/variables.tf"
world use1 "$FINAL" down down; step 0 "fm-worker: normal limits 2/3" start --home use1 --dry-run fm-worker
sed -i 's/fm-worker     = { min = 2, max = 3 }/fm-worker     = { min = 0, max = 0 }/' "$R/envs/prod2/va-compute/variables.tf"
refused "the normal limits of fm-worker cannot be read" start --home use1 fm-worker
sed -i '/fm-worker     = {/d' "$R/envs/prod2/va-compute/variables.tf"; refused "cannot be read from the code" start --home use1 engine-worker fm-worker
fresh_code

echo "--- start"
world use1 "$S8" down down
step 0 "OK: started and healthy: engine-api fm-api cms-api cms stats-app statd" start --home use1 engine-api fm-api cms-api cms stats-app statd
eq "limits before the desired count" "$(changes | awk '{print $2}' | uniq -c | awk '{print $1 $2}' | paste -sd' ')" "6register-scalable-target 6update-service"
eq "all in us-east-1" "$(changes | grep -vc -- '--region us-east-1')" 0
for s in engine-api fm-api cms-api cms stats-app statd; do eq "$s" "$(of us-east-1 "$s")" "1 1 1/1"; done
eq "no worker" "$(of us-east-1 cms-worker) $(of us-east-1 engine-worker) $(of us-east-1 fm-worker)" "0 0 0/0 0 0 0/0 0 0 0/0"
for s in engine-worker fm-worker cms-worker; do world use1 "$FINAL" down down; step 0 "OK: started and healthy: $s" start --home use1 "$s"; done
world use1 "$FINAL" gone down; step 0 "OK: started" start --home use1 fm-api
world use1 "$FINAL" down down '.unhealthy = ["cms"]'; step 1 "0 healthy target(s) in gkoi-p2-cms" start --home use1 cms
if grep -q "stay STARTED" <<<"$OUT" && grep -q "an event" <<<"$OUT"; then ok "says it stays started, and the service's events"; else bad "$OUT"; fi
world use1 "$FINAL" down down '.sick = ["engine-worker"]'; step 1 "health UNHEALTHY" start --home use1 engine-worker
world use1 "$FINAL" down down '.rollback = ["fm-api"]'; step 1 "its rollout FAILED" start --home use1 fm-api
world use1 "$FINAL" down down '.forgets = ["fm-api"]'; step 1 "its limits do not read back as 1/1" start --home use1 fm-api
world use1 "$FINAL" down down '.fail = ["elbv2 describe-target-health"]'; step 1 "cannot read its target group" start --home use1 cms
world use1 "$FINAL" down down '.fail = ["ecs update-service"]'; step 1 "FAILED: aws ecs update-service" start --home use1 cms

echo "--- BACK: the old side"
world use1 '{"db.cms":"unfenced","db.engine":"unfenced","db.fm":"unfenced","db.stats":"unfenced","efs.cms":"final","boxes":0}' down down
refused "home = use1" start --home usw2 engine-api
step 0 "OK: started and healthy: engine-api cms-worker" start --home usw2 --back engine-api cms-worker
eq "all in us-west-2" "$(changes | grep -vc -- '--region us-west-2')" 0
world usw2 '{"db.cms":"unfenced"}' down down; step 0 "OK: started" start --home usw2 --back statd # the home commit is reverted already
world usw2 '{}' down down; step 0 "OK: started" start --home usw2 cms

echo "--- the marker started.<product>"
started() { jq -r '.marker | fromjson | with_entries(select(.key | startswith("started."))) | keys | map(ltrimstr("started.")) | join(" ")' "$W/world.json"; }
kept() { eq "the other keys" "$(jq -cS '.marker | fromjson | with_entries(select(.key | startswith("started.") | not))' "$W/world.json")" "$(jq -cS . <<<"$1")"; }
puts() { grep -c put-parameter "$W/calls.log"; }
world use1 "$S8" down down; step 0 "OK: started" start --home use1 engine-api fm-api cms-api cms stats-app statd
eq "S8 marks all four" "$(started)" "cms engine fm stats"; kept "$S8"; eq "in one write" "$(puts)" 1
eq "each an ISO time" "$(jq -r '.marker | fromjson | [to_entries[] | select(.key | startswith("started.")) | .value | test("^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$")] | all' "$W/world.json")" true
for x in "${ALL[@]}"; do
  case "$x" in cms*) p=cms ;; engine*) p=engine ;; fm*) p=fm ;; *) p=stats ;; esac
  world use1 "$FINAL" down down; step 0 "started.$p=20" start --home use1 "$x"; eq "$x marks its product only" "$(started)" "$p"
done
FIRST="$(jq -c '.["started.fm"] = "2026-12-24T06:10:00Z"' <<<"$FINAL")"
world use1 "$FIRST" down down; step 0 "OK: started" start --home use1 fm-worker
eq "the first time stays, nothing is written" "$(jq -r '.marker | fromjson | .["started.fm"]' "$W/world.json") $(puts)" "2026-12-24T06:10:00Z 0"
world use1 "$FINAL" down down; step 0 "DRY RUN" start --home use1 --dry-run cms; nothing
world use1 "$FINAL" down down '.unhealthy = ["cms"]'; step 1 "NOT HEALTHY" start --home use1 cms cms-api fm-api
eq "a call that is not healthy marks the products that are" "$(started)" fm
world use1 "$FINAL" down down '.fail = ["ecs update-service"]'; step 1 "FAILED: aws ecs update-service" start --home use1 cms; eq "a start that failed marks nothing" "$(started)" ""
world use1 "$FINAL" down down '.fail = ["ssm put-parameter"]'; step 1 "MARKER NOT set: started.cms. Without it a plan can put the live services back to 0 (and without started.engine no media box rolls). Run exactly this again: tools/gkoi-home-services start --home use1 cms" start --home use1 cms
jq -c '.fail = []' "$W/world.json" >"$W/w" && mv "$W/w" "$W/world.json"
step 0 "started.cms=20" start --home use1 cms # the same start again
BACKM='{"db.cms":"unfenced","db.engine":"unfenced","efs.cms":"final","boxes":0}'
BACKS="$(jq -c '.["started.cms"] = "t" | .["started.engine"] = "t" | .["started.fm"] = "t"' <<<"$BACKM")"
world use1 "$BACKS" down down; step 0 "OK: started" start --home usw2 --back engine-api cms-worker
eq "BACK clears the products it started" "$(started)" fm; kept "$BACKM"
world usw2 "$BACKS" down down; step 0 "OK: started" start --home usw2 fm-api # the home commit is reverted already
eq "a plain start of the old side clears too" "$(started)" "cms engine"
world use1 "$BACKS" down down '.unhealthy = ["cms"]'; step 1 "NOT HEALTHY" start --home usw2 --back cms; eq "not healthy: not cleared" "$(started)" "cms engine fm"
world use1 "$BACKM" down down; step 0 "OK: started" start --home usw2 --back cms; eq "nothing to clear: no write" "$(puts)" 0
for h in use1 usw2; do # a marker that cannot be cleared: the command to run again, and that it works
  if [ $h = use1 ]; then S=(start --home usw2 --back cms fm-api); else S=(start --home usw2 cms fm-api); fi
  world $h "$BACKS" down down '.fail = ["ssm put-parameter"]'; step 1 "MARKER NOT cleared: started.cms started.fm. While it stands the next S0 is refused (va-compute, va-stats). Run exactly this again: tools/gkoi-home-services ${S[*]}" "${S[@]}"
  if grep -qF "started and healthy: cms fm-api, but a marker was not written" <<<"$OUT" && ! grep -qF "OK: started" <<<"$OUT"; then ok "healthy, no OK"; else bad "$OUT"; fi
  jq -c '.fail = []' "$W/world.json" >"$W/w" && mv "$W/w" "$W/world.json"
  step 0 "OK: started" "${S[@]}"; eq "the same start again clears them" "$(started)" engine
done
world use1 "$BACKS" down down '.fail = ["ssm put-parameter"] | .unhealthy = ["cms"]'; step 1 "MARKER NOT cleared: started.fm." start --home usw2 --back cms fm-api
if grep -qF "NOT HEALTHY" <<<"$OUT"; then ok "both are said"; else bad "$OUT"; fi
world use1 "$BACKS" down up; step 0 "OK: stopped" stop --home use1 "${ALL[@]}"; eq "a stop leaves the markers alone" "$(puts)" 0

echo "--- stop"
world use1 '{}' up down
step 0 "OK: stopped: cms-worker fm-worker engine-worker" stop --home usw2 cms-worker fm-worker engine-worker
eq "limits 0/0 first" "$(changes | awk '{print $2}' | uniq -c | awk '{print $1 $2}' | paste -sd' ')" "3register-scalable-target 3update-service"
eq "to 0/0" "$(grep -c -- '--min-capacity 0 --max-capacity 0' "$W/calls.log")" 3
for s in cms-worker fm-worker engine-worker; do eq "$s" "$(of us-west-2 "$s")" "0 0 0/0"; done
eq "the others untouched" "$(of us-west-2 cms) $(of us-west-2 statd)" "1 1 1/1 1 1 1/1"
if grep -q "server: exit code 0" <<<"$OUT" && grep -q "Scaling activity" <<<"$OUT"; then ok "exit code and reason printed"; else bad "$OUT"; fi
step 0 "no task ended during this call" stop --home usw2 cms-worker # again: the ended task is still named
world use1 '{}' up down '.drain = 5'; step 0 "OK: stopped" stop --home usw2 cms-worker
eq "it waited for the draining task" "$(jq -r '.regions["us-west-2"]["cms-worker"].tasks["cms-worker-t1"].last' "$W/world.json")" STOPPED
world use1 '{}' up down '.stuck = ["cms-worker"]'; step 1 "NOT STOPPED in time: counts 0, but a task has not ended in us-west-2: gkoi-prod2-cms-worker cms-worker-t1 is STOPPING" stop --home usw2 cms-worker
for x in cms-worker engine-worker fm-worker; do
  for c in 1 137 143 '"none"'; do world use1 '{}' up down ".exit = {\"$x\": $c}"; step 3 "$x DID NOT END CLEANLY" stop --home usw2 "$x"; done
done
EARLIER='.regions["us-west-2"]["cms-worker"].tasks["cms-worker-t9"] = {last: "STOPPED", exit: 137, at: "2026-12-23T04:05:00+00:00"}'
world use1 '{}' up down "$EARLIER"; step 0 "earlier: task cms-worker-t9, ended 2026-12-23T04:05:00" stop --home usw2 cms-worker # an old kill is information
if grep -q "earlier:   server: exit code 137" <<<"$OUT" && grep -q "OK: stopped" <<<"$OUT"; then ok "the earlier exit code is shown"; else bad "$OUT"; fi
world use1 '{}' up down "$EARLIER | .exit = {\"cms-worker\": 1}"; step 3 "cms-worker DID NOT END CLEANLY" stop --home usw2 cms-worker
world use1 '{}' up down '.exit = {"engine-worker": 137}'; step 3 "engine-worker DID NOT END CLEANLY" stop --home usw2 cms-worker engine-worker
if grep -q "exit code 137" <<<"$OUT" && ! grep -q "OK: stopped" <<<"$OUT"; then ok "137 shown, no OK"; else bad "$OUT"; fi
world use1 '{}' up down '.exit = {"cms": 137}'; step 0 "note: cms did not end with 0" stop --home usw2 cms
world use1 '{}' up down '.forgets = ["cms"]'; step 1 "do not read back as 0/0" stop --home usw2 cms
world use1 '{}' up down '.mute = ["cms-api"]'; refused "no such active service in us-west-2: cms-api" stop --home usw2 cms cms-api
world use1 '{}' up down '.fail = ["application-autoscaling register-scalable-target"]'; step 1 "FAILED: aws application-autoscaling" stop --home usw2 cms
eq "limits failed: the count is left alone" "$(grep -c update-service "$W/calls.log")" 0
world use1 '{}' up down '.fail = ["ecs list-tasks"]'; refused "cannot list the tasks in us-west-2" stop --home usw2 cms
world use1 '{}' gone down; refused "no such active service in us-west-2: cms" stop --home usw2 cms
world use1 null up down; step 0 "OK: stopped" stop --home usw2 cms # a stop never waits for the markers
world use1 '{}' up up; step 0 "DRY RUN" stop --home use1 --stop-live-side --dry-run "${ALL[@]}"; nothing

echo "--- stop asks twice: the live side, per product, by the markers"
YES=()
world use1 '{}' up up; refused "add --yes" stop --home usw2 cms
refused "add --yes" stop --home usw2 --stop-live-side cms
for h in usw2 use1; do # what control-home.json says does not matter: with use1 this is the window from S0 to S5
  for x in "${ALL[@]}"; do
    case "$x" in cms*) k=db.cms ;; engine*) k=db.engine ;; fm*) k=db.fm ;; *) k=db.stats ;; esac
    BUT="$(jq -c --arg k "$k" '.[$k] = "ready"' <<<"$FINAL")" ONLY="{\"$k\":\"final\"}"
    world "$h" "$BUT" up up; refused "usw2 is the LIVE side of PROD for: $x." stop --home usw2 --yes "$x"
    world "$h" "$BUT" up up; step 0 "OK: stopped" stop --home use1 --yes "$x" # not final yet: an idle boot
    world "$h" "$ONLY" up up; refused "use1 is the LIVE side of PROD for: $x." stop --home use1 --yes "$x"
    world "$h" "$ONLY" up up; step 0 "OK: stopped" stop --home usw2 --yes "$x"
  done
done
world use1 '{}' up up; refused "usw2 is the LIVE side of PROD for: cms." stop --home usw2 --dry-run cms
world use1 '{"db.cms":"final"}' up up; refused "usw2 is the LIVE side of PROD for: fm-api statd." stop --home usw2 --yes cms fm-api statd # one is enough
world use1 '{"db.cms":"unfenced"}' up up; refused "usw2 is the LIVE side" stop --home usw2 --yes cms
step 0 "OK: stopped: cms-worker fm-worker engine-worker" stop --home usw2 --yes --stop-live-side cms-worker fm-worker engine-worker # S5
world use1 "$S8" down up; step 0 "OK: stopped" stop --home use1 --yes --stop-live-side "${ALL[@]}" # BACK step 1
for h in usw2 use1; do
  for m in null '[]' '{"db.cms":true}'; do
    world "$h" "$m" up up; refused "the markers cannot be read" stop --home usw2 --yes cms
    refused "the markers cannot be read" stop --home use1 --yes cms
    step 0 "OK: stopped" stop --home use1 --yes --stop-live-side cms
  done
done
world use1 '{}' up up; echo 'not json' >"$R/envs/prod2/control-home.json"; step 0 "OK: stopped" stop --home use1 --yes cms
YES=(--yes --stop-live-side)

echo "--- status"
world use1 "$FIRST" down up
step 0 "home = use1" status --home both; nothing
if grep -q "started markers: started.fm=2026-12-24T06:10:00Z$" <<<"$OUT"; then ok "status prints started.*"; else bad "no started.fm in: $OUT"; fi
world use1 "$S8" down up; step 0 "started markers: none" status --home use1 cms
world use1 null down up; step 1 "started markers: UNKNOWN" status --home use1 cms
world use1 "$FIRST" down up; step 0 "home = use1" status --home both
for l in "usw2 cms: desired 0, running 0, pending 0, stopping 0, limits 0/0, task definition gkoi-prod2-cms:3" "use1 statd: desired 1, running 1, pending 0, stopping 0, limits 1/1" \
  "would run server sha256:cdcd" "runs server sha256:abab" "db.cms=final" "boxes=5"; do
  if grep -qF "$l" <<<"$OUT"; then ok "$l"; else bad "no '$l' in: $OUT"; fi
done
eq "nine per side" "$(grep -cE '^(usw2|use1) [a-z-]+: desired' <<<"$OUT")" 18
world usw2 '{}' up gone; step 0 "use1 cms: no such service" status --home both cms
world usw2 null up down; step 1 "markers: UNKNOWN" status --home usw2 cms
world usw2 '{}' up down '.fail = ["ecs describe-services us-east-1"]'; step 1 "use1: UNKNOWN" status --home both
world usw2 '{}' up down '.fail = ["application-autoscaling describe-scalable-targets"]'; step 1 "limits unknown" status --home usw2 cms

world usw2 '{}' up down '.oneoff = {"us-east-1": {"a": ["gkoi-prod2-move-db-cms", "RUNNING"], "b": ["gkoi-prod2-move-db-cms", "RUNNING"], "c": ["gkoi-prod2-ops-psql-fm", "PENDING"]}}'
step 0 "use1 one-off tasks: gkoi-prod2-move-db-cms RUNNING x2, gkoi-prod2-ops-psql-fm PENDING x1" status --home both cms
if grep -qx "usw2 one-off tasks: none" <<<"$OUT"; then ok "a service's own tasks are not one-off"; else bad "$OUT"; fi
world usw2 '{}' up down '.oneoff = {"us-west-2": ({"s": ["gkoi-prod2-move-efs", "DEPROVISIONING"]} + ([range(150) | {("d\(.)"): ["gkoi-prod2-cms-migrate", "STOPPED"]}] | add))}'
step 0 "usw2 one-off tasks: gkoi-prod2-move-efs DEPROVISIONING x1" status --home usw2 cms # a stopping one counts, 150 ended ones do not
if grep -q cms-migrate <<<"$OUT"; then bad "an ended task is listed"; else ok "ended tasks are not listed"; fi
world usw2 '{}' up down '.fail = ["ecs list-tasks"]'; step 1 "usw2 one-off tasks: UNKNOWN" status --home usw2 cms

echo "$((n - fails)) of $n ok"
[ "$fails" = 0 ]
