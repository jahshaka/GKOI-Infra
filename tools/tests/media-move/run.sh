#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # checks are eval'd strings, and use the variables that look unused
# Offline test of tools/gkoi-media-move against fake-aws (no AWS call, no box): what is sent to which region, a drain that
# did not take, a box that does not answer, a busy box's refused roll, and that a failed region is named with exit 1.
# Run: tools/tests/media-move/run.sh   (exit 0 = all ok)
set -u
unset -f grep 2>/dev/null || true # a login profile may wrap grep in a function; the checks want the real one
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$D/../../.."
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
# The tool in a tree of its own: control-home.json is part of what is tested.
mkdir -p "$W/repo/tools/lib" "$W/repo/envs/prod2"
cp "$REPO/tools/gkoi-media-move" "$W/repo/tools/gkoi-media-move"; cp "$REPO/tools/lib/gkoi-tools.sh" "$W/repo/tools/lib/"
T="$W/repo/tools/gkoi-media-move" HOMEF="$W/repo/envs/prod2/control-home.json"
home() { echo "{\"home\":\"$1\",\"idle_boot\":[],\"hold\":[]}" >"$HOMEF"; }
export GKOI_AWS="$D/fake-aws" GKOI_POLL_SECONDS=0 GKOI_MEDIA_MOVE_WAIT_CALL=60 GKOI_MEDIA_MOVE_WAIT_ROLL=60
export GKOI_MOVE_LOCK="$W/move-state.lock" GKOI_MOVE_LOCK_WAIT=1
unset GKOI_HOME_REGION
OTHERS='{"db.engine":"final","db.cms":"final","db.cms.freshness":"ins=1,upd=2,del=3,sha=0123456789abcdef","db.fm":"final","db.stats":"final","efs.cms":"final","efs.stats":"final","started.engine":"2026-12-24T06:10:00Z"}' # other tools' markers
PUB=gkoi-p2-engine-api-8443 INT=gkoi-prod2-engine-api-int # the new engine-api's two target groups
REGIONS="us-west-2 eu-central-1 us-east-1 ap-northeast-1 ap-southeast-1"

fails=0; n=0
expect() { # <name> <shell condition>
  n=$((n + 1))
  if eval "$2"; then echo "ok   $n: $1"; else fails=$((fails + 1)); echo "FAIL $n: $1"; sed 's/^/       /' "$W/out"; fi
}

engine() { echo "{\"counts\":[$1,$2],\"groups\":{\"$PUB\":$3,\"$INT\":$4}}" >"$FAKE/new.json"; } # <wanted> <running> <public states> <internal states>
# Five fresh boxes, in service, open and idle. The box side: the real media-lib.sh, a docker that plays the agent.
fresh() {
  local r
  export FAKE="$W/fake.$RANDOM$RANDOM"; mkdir -p "$FAKE/bin" "$FAKE/box"
  # media-lib.sh sets its own PATH; the stub docker goes in front of it
  sed "s|^PATH=\"|PATH=\"$FAKE/bin:|; s|^STATE=.*|STATE=$FAKE/state/\$FAKE_BOX|" "$REPO/envs/prod2/media/box/media-lib.sh" >"$FAKE/box/media-lib.sh"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\necho "container: agent"; [ ! -f "$FAKE/$FAKE_BOX.unclean" ] || { echo "container: pool-0 NOT running"; exit 1; }\n' >"$FAKE/box/media-bootstrap.sh"
  chmod +x "$FAKE/box/media-bootstrap.sh"
  echo '{"portal_internal_url":"http://internal-new-1.us-east-1.elb.amazonaws.com:3000"}' >"$FAKE/next-roll.json"
  for r in $REGIONS; do
    mkdir -p "$FAKE/state/$r"
    echo '{"portal_internal_url":"http://internal-old-1.us-west-2.elb.amazonaws.com:3000"}' >"$FAKE/state/$r/last-roll.json"
  done
  echo "$OTHERS" >"$FAKE/marker"
  cat >"$FAKE/bin/docker" <<'STUB'
#!/usr/bin/env bash
# `docker ps …` → the agent's container (none when <region>.noagent exists); `docker exec C node -e JS METHOD PATH`
[ ! -f "$FAKE/$FAKE_BOX.noagent" ] || exit 0
if [ "$1" = ps ]; then echo cafe; exit 0; fi
[ "${*: -1}" = /drain ] || exit 1
case "${*: -2:1}" in
  POST) [ -f "$FAKE/$FAKE_BOX.deaf" ] || touch "$FAKE/$FAKE_BOX.draining" ;;
  DELETE) rm -f "$FAKE/$FAKE_BOX.draining" ;;
esac
d=false; [ ! -f "$FAKE/$FAKE_BOX.draining" ] || d=true
s=0; i=true; if [ -f "$FAKE/$FAKE_BOX.busy" ]; then s=1; i=false; fi
[ ! -f "$FAKE/$FAKE_BOX.booting" ] || i=false
printf '{"box":"box-%s","draining":%s,"idle":%s,"sessions":%s,"recordings":0,"builds":0}' "$FAKE_BOX" "$d" "$i" "$s"
STUB
  chmod +x "$FAKE/bin/docker"
  : >"$FAKE/sent"
  home use1
  echo '{"counts":[0,0,0],"tasks":{"arn:x/old1":"STOPPED"}}' >"$FAKE/ecs.json"
  engine 1 1 '["healthy"]' '["draining","healthy"]'
  for r in $REGIONS; do printf 'i-%s\tInService\n' "${r//-/}" >"$FAKE/$r.asg"; done
}
run() { "$T" "$@" >"$W/out" 2>&1; rc=$?; }
has() { grep -qF -- "$1" "$W/out"; }
sent_to() { cut -d' ' -f1 "$FAKE/sent" | sort | uniq | tr '\n' ' '; }
draining() { find "$FAKE" -name '*.draining' | wc -l; }
ALL="ap-northeast-1 ap-southeast-1 eu-central-1 us-east-1 us-west-2 "

# ---- the five regions are the catalogue's
fresh; run status
want="$(sed -n 's/^ *region *= *"\([a-z0-9-]*\)".*/\1/p' "$REPO/modules/regions/main.tf" | sort | tr '\n' ' ')"
expect "status asks every region of modules/regions" '[ $rc = 0 ] && [ "$want" = "$ALL" ] && [ "$(sent_to)" = "$ALL" ]'
expect "status prints each box and the summary" 'has "usw2: box-us-west-2 draining=false idle=true sessions=0" && has "5 of 5 regions ok; 5 boxes answered: 0 draining, 5 idle; NOT idle: none"'
expect "status changes nothing" '[ "$(draining)" = 0 ] && ! grep -Eq "POST|DELETE|roll\.sh|bootstrap" "$FAKE/sent"'

last() { [ "$(tail -n 1 "$W/out")" = "gkoi-media-move: $1" ]; }
expect "status: every box idle: the last line says yes, exit 0" '[ $rc = 0 ] && last "all idle: yes"'
fresh; touch "$FAKE/eu-central-1.busy"; run status
expect "status: a box with a session: its count, 'no' as the last line, exit 1, not called a failed region" '[ $rc = 1 ] && has "euc1: box-eu-central-1 draining=false idle=false sessions=1" && last "all idle: no" && ! has "FAILED"'
run status --only usw2
expect "status --only never reads as all five" '[ $rc = 0 ] && last "all idle: yes (only usw2 asked)"'
fresh; touch "$FAKE/us-east-1.booting"; run status
expect "status: a box that says not idle with every count at 0 is not idle" '[ $rc = 1 ] && last "all idle: no"'
fresh; touch "$FAKE/us-east-1.noagent"; run status
expect "status: a box that does not answer is not idle" '[ $rc = 1 ] && last "all idle: no (not every box answered)"'

# ---- drain, undrain
fresh; touch "$FAKE/eu-central-1.busy"; run drain
expect "drain sets all five" '[ $rc = 0 ] && [ "$(draining)" = 5 ] && has "5 draining, 4 idle"'
expect "a busy box is drained and named, its stream left alone" 'has "euc1: box-eu-central-1 draining=true idle=false sessions=1" && has "NOT idle: box-eu-central-1"'
expect "drain says that app and browser go-lives stay open" 'has "app and browser go-lives are NOT closed by this: only engine-api at 0 tasks"'
run undrain
expect "undrain clears all five" '[ $rc = 0 ] && [ "$(draining)" = 0 ] && has "0 draining"'
run drain --only euc1,usw2
expect "--only touches those regions only" '[ $rc = 0 ] && [ "$(draining)" = 2 ] && has "2 of 2 regions ok"'

fresh; touch "$FAKE/us-east-1.noagent"; run drain
expect "no agent on a box: drain fails and names the region, never 'idle'" '[ $rc = 1 ] && has "FAILED in: use1" && has "4 of 5 regions ok; 4 boxes answered" && [ "$(draining)" = 4 ]'
run status
expect "no agent on a box: status fails too" '[ $rc = 1 ] && has "FAILED in: use1"'
fresh; touch "$FAKE/ap-northeast-1.deaf"; run drain
expect "a drain the box did not take is a failure" '[ $rc = 1 ] && has "says draining=false" && has "FAILED in: apne1"'

# ---- which box
fresh; : >"$FAKE/ap-southeast-1.asg"; run drain
expect "a region without a box is a failure" '[ $rc = 1 ] && has "apse1: FAILED: no box in gkoi-prod2-media-apse1" && has "FAILED in: apse1"'
fresh; printf 'i-a\tInService\ni-b\tTerminating:Wait\n' >"$FAKE/us-west-2.asg"; run roll
expect "a box that is not in service stops its region before anything is sent" '[ $rc = 1 ] && has "box i-b is Terminating:Wait" && ! grep -q "^us-west-2 " "$FAKE/sent"'

# ---- roll
fresh; run drain; : >"$FAKE/sent"; run roll
expect "roll sends exactly the runbook's line to all five" '[ $rc = 0 ] && [ "$(grep -c "roll.sh" "$FAKE/sent")" = 5 ] && [ "$(grep "roll.sh" "$FAKE/sent" | cut -d" " -f2- | sort -u)" = "/opt/gkoi-media/media-bootstrap.sh apply --only config && /opt/gkoi-media/roll.sh --dns-drain-wait 0" ]'
expect "no --force in anything sent" '! grep -q -- "--force" "$FAKE/sent" && ! cat "$FAKE"/*.calls | grep -q -- "--force"'
expect "after the roll every box is open again" 'has "0 draining, 5 idle" && [ "$(draining)" = 0 ]'
expect "one box at a time in a region, dropped when not picked up within a minute" '[ "$(cat "$FAKE"/*.calls | grep "gkoi-media-move roll" | grep -c -- "--max-concurrency 1 --max-errors 0 --timeout-seconds 60")" = 5 ]'

fresh; echo 1 >"$FAKE/eu-central-1.roll"; run roll
expect "a refused roll (a busy box): exit 1, the region named, the box's words shown" '[ $rc = 1 ] && has "FAILED in: euc1" && has "roll --only euc1" && has "roll: FAILED: the box is busy"'
expect "the refused roll is not sent again, the other four are done" '[ "$(grep -c "roll.sh" "$FAKE/sent")" = 5 ] && has "4 of 5 regions ok"'
fresh; run drain; touch "$FAKE/us-east-1.keepdrain"; run roll
expect "a box still drained after its roll is a failure" '[ $rc = 1 ] && has "FAILED in: use1" && has "says draining=true"'
fresh; echo "An error occurred (InvalidInstanceId)" >"$FAKE/us-west-2.senderr"; run roll
expect "SSM does not accept the command: the region fails, with the reason" '[ $rc = 1 ] && has "InvalidInstanceId" && has "FAILED in: usw2"'
fresh; touch "$FAKE/ap-northeast-1.silent"; GKOI_MEDIA_MOVE_WAIT_ROLL=1 run roll
expect "a roll without an answer is a failure that says it may still run" '[ $rc = 1 ] && has "STILL BE RUNNING" && has "FAILED in: apne1"'
fresh; echo 1 >"$FAKE/eu-central-1.roll"; echo 3 >"$FAKE/us-west-2.roll"; run roll
expect "two failed regions are both named" '[ $rc = 1 ] && has "FAILED in: usw2 euc1"'

# ---- the marker `boxes`
marker() { jq -r '.boxes // "none"' "$FAKE/marker"; }
others_kept() { [ "$(jq -cS 'del(.boxes)' "$FAKE/marker")" = "$(jq -cS . <<<"$OTHERS")" ]; }
fresh; run status
expect "status prints the marker and writes nothing" '[ $rc = 0 ] && has "marker boxes = 0 (not set)" && [ ! -f "$FAKE/marks" ]'
rm "$FAKE/marker"; run status
expect "an unreadable marker is unknown, not 0" '[ $rc = 0 ] && has "marker boxes = unknown" && has ParameterNotFound'
fresh; run drain; run undrain
expect "drain and undrain do not touch the marker" '[ ! -f "$FAKE/marks" ]'
fresh; run roll
expect "a clean roll of five: boxes = 5, the other keys untouched" '[ $rc = 0 ] && [ "$(marker)" = 5 ] && others_kept && has "marker boxes = 5"'
expect "the marker is above 0 before the first box is rolled" '[ "$(head -n 1 "$FAKE/marks")" = "1 after 0 rolls" ]'
run status
expect "status prints 5 and the new engine" 'has "marker boxes = 5" && has "engine=us-east-1"'
fresh; echo 1 >"$FAKE/eu-central-1.roll"; run roll
expect "one region fails: boxes = 4, exit 1, the region named, the other keys untouched" '[ $rc = 1 ] && [ "$(marker)" = 4 ] && has "FAILED in: euc1" && others_kept'
rm "$FAKE/eu-central-1.roll"; run roll --only euc1
expect "that region rolled again: boxes = 5" '[ $rc = 0 ] && [ "$(marker)" = 5 ] && [ "$(grep -c "roll.sh" "$FAKE/sent")" = 6 ]'
touch "$FAKE/us-west-2.unclean"; run roll --only euc1
expect "a box whose own check is not clean is not counted, and the reason is shown" '[ "$(marker)" = 4 ] && has "usw2 is not counted" && has "pool-0 NOT running"'
fresh; for r in $REGIONS; do echo 1 >"$FAKE/$r.roll"; done; run roll
expect "every roll fails: the marker is not 0" '[ $rc = 1 ] && [ "$(marker)" = 1 ] && has "FAILED in: usw2 euc1 use1 apne1 apse1"'
fresh; cp "$FAKE/state/us-west-2/last-roll.json" "$FAKE/next-roll.json"; run roll
expect "boxes rolled onto the OLD engine are a failure, not 5" '[ $rc = 1 ] && [ "$(marker)" = 1 ] && has "onto the engine in"'
fresh; touch "$FAKE/marker.readonly"; run roll
expect "a marker that cannot be written: nothing is rolled" '[ $rc = 1 ] && ! grep -q "roll.sh" "$FAKE/sent" && has "boxes was NOT set"'
fresh; flock "$GKOI_MOVE_LOCK" sleep 4 & sleep 0.3; run roll; wait
expect "the lock held by another tool: nothing is rolled" '[ $rc = 1 ] && ! grep -q "roll.sh" "$FAKE/sent" && has "lock" && [ "$(marker)" = none ]'
fresh; cp "$FAKE/state/us-west-2/last-roll.json" "$FAKE/next-roll.json"; home usw2; run roll
expect "a roll before the switch leaves the marker alone" '[ $rc = 0 ] && [ ! -f "$FAKE/marks" ] && others_kept'

# ---- the stage guards of a roll at home = use1
refused() { [ $rc = 1 ] && [ ! -s "$FAKE/sent" ] && [ ! -f "$FAKE/marks" ] && has "roll REFUSED$1"; }
for v in '{}' '{"db.engine":"ready"}' '{"db.engine":"copying","db.cms":"final"}' '"final"' ''; do
  fresh; echo "$v" >"$FAKE/marker"; run roll
  expect "check 1 refuses, nothing sent, no marker written: markers = '$v'" 'refused " by check 1"'
done
for k in db.cms db.engine db.fm db.stats efs.cms efs.stats; do
  for v in null '"ready"' '"copying-final"'; do
    fresh; jq -c --arg k "$k" --argjson v "$v" 'if $v == null then del(.[$k]) | .[$k + ".at"] = "final" else .[$k] = $v end' <<<"$OTHERS" >"$FAKE/marker"; run roll
    expect "check 1 refuses and names $k alone when it is $v" 'refused " by check 1" && has "not '"'final'"': $k = " && [ "$(grep -o " = " "$W/out" | wc -l)" = 1 ]'
  done
done
fresh; rm "$FAKE/marker"; run roll
expect "check 1 refuses when the markers cannot be read" 'refused " by check 1" && has ParameterNotFound'
fresh; echo '{}' >"$FAKE/marker"; GKOI_HOME_REGION=us-west-2 run roll
expect "a GKOI_HOME_REGION left in the shell does not switch the checks off" 'refused " by check 1"'
for v in '{"counts":[1,1,0],"tasks":{}}' '{"counts":[0,1,0],"tasks":{}}' '{"counts":[0,0,1],"tasks":{}}' '{"counts":[1,0,0],"tasks":{}}' \
  '{"counts":[0,0,0],"tasks":{"arn:x/a":"STOPPED","arn:x/b":"RUNNING"}}' '{"counts":[0,0,0],"tasks":{"arn:x/b":"PENDING"}}' \
  '{"counts":[0,0,0],"tasks":{"arn:x/b":"STOPPED"},"lost":["arn:x/b"]}' '{"tasks":{}}'; do
  fresh; echo "$v" >"$FAKE/ecs.json"; run roll --only euc1
  expect "check 2 refuses, nothing sent, no marker written: old engine-api = $v" 'refused " by check 2"'
done
for v in describe-services list-tasks describe-tasks; do
  fresh; echo "$v" >"$FAKE/ecs.fail"; run roll
  expect "check 2 refuses when $v fails" 'refused " by check 2" && has AccessDenied'
done
for v in missing inactive; do
  fresh; echo "$v" >"$FAKE/ecs.deleted"; run roll --only euc1
  expect "check 2 passes when the old engine-api is deleted ($v)" '! refused " by check 2" && has "is deleted: gone"'
done
fresh; : >"$FAKE/ecs.nocluster"; run roll --only euc1
expect "check 2 passes when the old cluster is deleted" '! refused " by check 2" && has "does not exist any more: gone"'
fresh; echo other >"$FAKE/ecs.deleted"; run roll --only euc1
expect "check 2 refuses an empty answer that does not name our service MISSING" 'refused " by check 2"'
new_engine_is() { has "new engine: healthy $1" && [ "$(grep -c "new engine: healthy" "$W/out")" = 1 ]; }
fresh; jq -c 'del(.["started.engine"])' <<<"$OTHERS" >"$FAKE/marker"; run roll
expect "check 3 refuses without the marker started.engine" 'refused " by check 3" && has "started.engine is not set"'
while read -r why want running pub int; do
  fresh; engine "$want" "$running" "$pub" "$int"; run roll
  expect "check 3 refuses, nothing sent, no marker written: ${why//_/ } ($want $running $pub $int)" 'refused " by check 3" && has "the new engine is not healthy: " && has "${why//_/ }"'
  run status
  expect "  … status says no, and why; the boxes' answer stands" '[ $rc = 0 ] && new_engine_is "no (" && has "${why//_/ }" && last "all idle: yes"'
done <<EOF
wanted_0,_running_0 0 0 ["healthy"] ["healthy"]
wanted_1,_running_0 1 0 ["healthy"] ["healthy"]
wanted_2,_running_1 2 1 ["healthy"] ["healthy"]
wanted_1,_running_2 1 2 ["healthy"] ["healthy"]
no_healthy_target_in_the_target_group_$PUB 1 1 [] ["healthy"]
no_healthy_target_in_the_target_group_$PUB 1 1 ["unhealthy","initial"] ["healthy"]
no_healthy_target_in_the_target_group_$INT 1 1 ["healthy"] ["draining"]
cannot_read_the_health_of_the_target_group_$INT 1 1 ["healthy"] null
EOF
for k in "$PUB" "$INT"; do
  fresh; jq -c --arg k "$k" 'del(.groups[$k])' "$FAKE/new.json" >"$FAKE/n" && mv "$FAKE/n" "$FAKE/new.json"; run roll
  expect "check 3 refuses when the service is not in $k" 'refused " by check 3" && has "load balancer'"'"'s target group ${k%-8443}"'
done
fresh; echo '{"groups":{}}' >"$FAKE/new.json"; run roll
expect "check 3 refuses when there is no such service" 'refused " by check 3" && has "cannot read the service engine-api in us-east-1"'
for v in describe-services describe-target-health; do
  fresh; echo "$v" >"$FAKE/new.fail"; run roll
  expect "check 3 refuses when $v fails" 'refused " by check 3" && has AccessDenied'
  run status
  expect "  … status says no" '[ $rc = 0 ] && new_engine_is "no (cannot read"'
done
fresh; run status
expect "status: the new engine is healthy" '[ $rc = 0 ] && new_engine_is yes && last "all idle: yes"'
fresh; home usw2; run status
expect "status at home = usw2 does not ask for the new engine" '[ $rc = 0 ] && ! has "new engine" && ! grep -Eq "^(ecs|elbv2)" "$FAKE/us-east-1.calls"'
fresh; echo '{"home":"mars"}' >"$HOMEF"; run roll
expect "no usable home: refused" 'refused ": no usable"'
fresh; rm "$HOMEF"; run roll
expect "no control-home.json: refused" 'refused ": no usable"'
fresh; home usw2; cp "$FAKE/state/us-west-2/last-roll.json" "$FAKE/next-roll.json"; echo '{}' >"$FAKE/marker"; echo '{"counts":[1,1,0],"tasks":{}}' >"$FAKE/ecs.json"; run roll
expect "home = usw2: no check, the old engine runs, all five roll" '[ $rc = 0 ] && [ "$(marker)" = none ] && ! grep -q "^ecs" "$FAKE/us-west-2.calls" && has "5 of 5 regions ok"'

# ---- usage
fresh; run help
expect "the help says that draining does not close go-lives, and ends at the exit codes" 'has "DRAINING DOES NOT CLOSE GO-LIVES" && has "Exit: 0" && tail -n 1 "$W/out" | grep -q "2 = usage\.$"'
for a in "" "roll --force" "roll --drain-wait 60" "drain --only mars" "drain --only" "stop"; do
  fresh
  # shellcheck disable=SC2086  # the words are the arguments
  run $a
  expect "refused, nothing sent: '$a'" '[ $rc = 2 ] && [ ! -s "$FAKE/sent" ]'
done

echo "$((n - fails)) of $n ok"
[ "$fails" = 0 ]
