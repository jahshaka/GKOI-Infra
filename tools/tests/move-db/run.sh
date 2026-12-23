#!/usr/bin/env bash
# Tests of tools/gkoi-move-db. First offline against fake-aws: the task and network of every step, the override (MODE and
# its inputs only), the marker's way through the steps, every refusal, the exit codes. Then local-proof.sh: the task's
# scripts against real PostgreSQL 16 and Valkey containers (Docker; skipped with --no-docker, which says so).
# Run: tools/tests/move-db/run.sh [--no-docker]   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-move-db"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0 GKOI_MOVE_LOCK="$W/lock"
fails=0; n=0
TOKEN="ins=10,upd=2,del=0,sha=0123456789abcdef"

ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>

config() { # <applied home>
  jq -n --arg h "$1" '
    ["cms","engine","fm","stats"] as $all | ["cms","engine","fm"] as $vk
    | { home: $h, target_region: "us-east-1", cluster_arn: "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2",
        log_group: "/gkoi/prod2/ecs/move-db", subnets: ["s1","s2"],
        security_groups: ($all | map({(.): ("sg-" + .)}) | add),
        families: { copy: ($all | map({(.): ("gkoi-prod2-move-db-" + .)}) | add), keys: ($vk | map({(.): ("gkoi-prod2-move-valkey-" + .)}) | add) },
        hosts: { old: ($all | map({(.): ("old-" + . + ":5432")}) | add), new: ($all | map({(.): ("new-" + . + ":5432")}) | add) } }'
}
world() { # <markers JSON> [<applied home>] [<jq filter on the run config>]
  rm -f "$W/request.json"; : >"$W/calls.log"; : >"$W/marks.log"
  config "${2:-usw2}" | jq -c "${3:-.}" >"$W/cfg.json"
  jq -n --arg s "$1" --rawfile c "$W/cfg.json" '{"/gkoi/prod2/move/state": $s, "/gkoi/prod2/move/db-run-config": $c}' >"$W/ssm.json"
}
OUT=""
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2"; shift 2
  OUT="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$* -> rc $rc"
  else bad "$* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$OUT"; fi
}
marker() { jq -r --arg k "$1" '.["/gkoi/prod2/move/state"] | fromjson | .[$k] // "-"' "$W/ssm.json"; }
marks() { paste -sd' ' "$W/marks.log"; }
request() { jq -r "$1" "$W/request.json"; }
no_task() { if grep -q '^ecs run-task' "$W/calls.log"; then bad "a task was started"; else ok "no task started"; fi; }
no_call() { if [ -s "$W/calls.log" ]; then bad "an AWS call was made: $(head -1 "$W/calls.log")"; else ok "no AWS call"; fi; }
no_write() { if grep -q 'put-parameter' "$W/calls.log"; then bad "a marker was written"; else ok "no marker written"; fi; }
right_task() { # <copy|keys> <product> <MODE> <env names>
  local fam="gkoi-prod2-move-db-$2" stream="db-$2/copy/0123abcd"
  [ "$1" = copy ] || { fam="gkoi-prod2-move-valkey-$2"; stream="valkey-$2/keys/0123abcd"; }
  eq "request" "$(request '[.taskDefinition, .cluster, (.count | tostring), (.networkConfiguration.awsvpcConfiguration | (.subnets | join("+")), (.securityGroups | join("+")), .assignPublicIp), (.overrides | keys | join("+")), (.overrides.containerOverrides | map(.name) | join("+")), (.overrides.containerOverrides[0] | keys | join("+")), (.overrides.containerOverrides[0].environment | map(.name) | join("+")), .overrides.containerOverrides[0].environment[0].value] | join(" ")')" \
    "$fam arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2 1 s1+s2 sg-$2 DISABLED containerOverrides $1 environment+name $4 $3"
  if grep -qF -- "--log-group-name /gkoi/prod2/ecs/move-db --log-stream-name $stream " "$W/calls.log"; then ok "log stream $stream"; else bad "log stream: $(grep get-log "$W/calls.log")"; fi
}

echo "--- the switch's five steps, each product: task, override, marker"
export FAKE_LOG="copy: FRESHNESS $TOKEN"
for p in cms engine fm stats; do
  world '{"efs.cms":"final","boxes":0}'
  step 0 "OK: copy ($p) exit 0" copy "$p" --yes
  right_task copy "$p" copy MODE
  if grep -qF "second page line" <<<"$OUT" && grep -qF "TIMES dump=1.00s" <<<"$OUT"; then ok "every log page printed"; else bad "log pages: $OUT"; fi
  if grep -qF "| same" <<<"$OUT"; then bad "an equal row is printed"; else ok "equal rows only counted"; fi
  step 0 "OK: settings" settings "$p"; right_task copy "$p" settings MODE
  step 0 "OK: verify" verify "$p"; right_task copy "$p" verify MODE
  eq "the verify's token" "$(marker "db.$p.freshness")" "$TOKEN"
  step 0 "OK: ready" ready "$p"; right_task copy "$p" ready MODE+READY_FRESHNESS
  eq "READY_FRESHNESS" "$(request '.overrides.containerOverrides[0].environment[1].value')" "$TOKEN"
  step 0 "OK: fence" fence "$p" --yes; right_task copy "$p" fence MODE+READY_FRESHNESS
  eq "markers written" "$(marks)" "db.$p=copying db.$p=copied db.$p=verified db.$p=ready db.$p=final"
  eq "the other tools' markers" "$(marker efs.cms) $(marker boxes)" "final 0"
done

echo "--- final locks the new side; BACK opens it"
for a in "trial fm" "trial-keep fm" "copy fm --yes" "settings fm" "verify fm" "ready fm" "reset fm --yes" "flush-new fm --yes"; do
  world '{"db.fm":"final"}'
  # shellcheck disable=SC2086 # the words split into command + product (+ flags)
  step 1 "db.fm is final" $a
  no_task; no_write
done
world '{"db.engine":"final"}'; step 1 "db.engine is final" create-empty engine; no_task
world "{\"db.fm\":\"final\",\"db.fm.freshness\":\"$TOKEN\"}"
step 0 "OK: fence" fence fm --yes
step 0 "OK: unfence" unfence fm --yes; right_task copy fm unfence MODE
eq "unfenced, token gone" "$(marker db.fm) $(marker db.fm.freshness)" "unfenced -"
step 1 "reset first" copy fm --yes
step 0 "OK: reset" reset fm --yes
eq "after the reset" "$(marker db.fm)" none
step 0 "OK: copy" copy fm --yes
world '{"db.fm":"final"}'; FAKE_EXIT=3 step 3 "unfence (fm) did not succeed" unfence fm --yes
eq "a failed unfence is never final" "$(marker db.fm)" unfenced
world '{"db.fm":"final","boxes":1}'; step 1 "past the point of no return" unfence fm --yes; no_task; no_write
world '{"boxes":5}'; step 1 "past the point of no return" keys engine copy-keys --yes; no_task

echo "--- the order is enforced"
for s in none copying copied verified ready failed trial-kept empty unfenced; do
  world "{\"db.cms\":\"$s\",\"db.cms.freshness\":\"$TOKEN\"}"
  case "$s" in ready) ;; *) step 1 "a green ready comes first" fence cms --yes; no_task; no_write ;; esac
  case "$s" in verified|ready) ;; *) step 1 "a green verify comes first" ready cms; no_task ;; esac
  case "$s" in copied|verified|ready) ;; *) step 1 "copy first" settings cms; no_task ;; esac
  case "$s" in copied|verified|ready|unfenced) ;; *) step 1 "copy first" verify cms; no_task ;; esac
  case "$s" in none|failed) ;; *) step 1 "reset first" copy cms --yes; step 1 "reset first" trial cms; no_task; no_write ;; esac
done
world '{"db.cms":"ready"}'; step 1 "holds no verify token" fence cms --yes; no_task

echo "--- a red step takes the marker back"
world '{}'; FAKE_EXIT=9 step 9 "copy (fm) did not succeed (copy exit 9)" copy fm --yes; eq "after a red copy" "$(marker db.fm)" failed
world '{"db.fm":"verified"}'; FAKE_EXIT=11 step 11 "verify (fm) did not succeed" verify fm; eq "after a red verify" "$(marker db.fm)" copied
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"; FAKE_EXIT=14 step 14 "ready (fm) did not succeed" ready fm; eq "after a red ready" "$(marker db.fm) $(marker db.fm.freshness)" "copied -"
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"; FAKE_EXIT=14 step 14 "fence (fm) did not succeed" fence fm --yes; eq "a write since the ready" "$(marker db.fm)" copied
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"; FAKE_EXIT=16 step 16 "fence (fm) did not succeed" fence fm --yes; eq "someone else on the old side" "$(marker db.fm)" ready
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"; step 0 "OK: settings" settings fm; eq "settings ask for a new verify" "$(marker db.fm) $(marker db.fm.freshness)" "copied -"
world '{}'; FAKE_EXIT=none step 1 "did not succeed (copy exit none)" copy fm --yes; eq "a task that never ran" "$(marker db.fm)" failed
world '{}'; FAKE_RUN=empty step 1 "run-task started nothing" copy fm --yes; eq "nothing started: as before" "$(marker db.fm)" none
world '{"db.fm":"copied"}'; FAKE_LOG="" step 1 "FRESHNESS line is not in the log" verify fm; eq "no token, no verified" "$(marker db.fm)" copied

echo "--- a fence that was cut off: the way the task names (unfence, verify, ready, fence) is open"
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"
FAKE_EXIT=14 step 14 "did not succeed" fence fm --yes
step 0 "OK: unfence" unfence fm --yes
step 0 "OK: verify" verify fm
step 0 "OK: ready" ready fm
step 0 "OK: fence" fence fm --yes
eq "markers written" "$(marks)" "db.fm=copied db.fm=unfenced db.fm=verified db.fm=ready db.fm=final"

echo "--- one task per product; a lost answer"
for a in "copy fm --yes" "verify fm" "unfence fm --yes" "keys engine check" "flush-new cms --yes"; do
  world '{"db.fm":"none"}'; case "$a" in verify*) world '{"db.fm":"copied"}' ;; esac
  # shellcheck disable=SC2086 # the words split into command + product (+ flags)
  FAKE_LIST=busy step 1 "is running: arn:aws:ecs" $a
  no_task; no_write
done
world '{}'; FAKE_LIST=error step 1 "cannot tell whether a task" copy fm --yes; no_task; no_write
world '{}'; FAKE_RUN=lost-once step 0 "OK: copy" copy fm --yes; eq "asked again" "$(grep -c '^ecs run-task' "$W/calls.log")" 2
eq "client token" "$(request '(.clientToken | length > 10) and .clientToken == .startedBy')" true
world '{}'; FAKE_RUN=lost step 0 "OK: copy" copy fm --yes; eq "the lost task was found and followed" "$(marker db.fm)" copied
world '{}'; FAKE_RUN=lost-gone step 1 "a task MAY have started" copy fm --yes; eq "unknown: not the old marker" "$(marker db.fm)" copying
world '{"db.fm":"trial-kept"}'; FAKE_RUN=lost-gone step 1 "a task MAY have started" reset fm --yes; eq "unknown after a reset" "$(marker db.fm)" resetting
world "{\"db.fm\":\"ready\",\"db.fm.freshness\":\"$TOKEN\"}"; FAKE_RUN=empty step 1 "started nothing" settings fm
eq "nothing started: marker and token as before" "$(marker db.fm) $(marker db.fm.freshness)" "ready $TOKEN"
world '{"db.fm":"copied"}'; FAKE_EXIT=18 step 18 "held the lock" verify fm; eq "the loser of a race leaves the marker" "$(marker db.fm)" copied
world '{}'; FAKE_EXIT=18 step 18 "held the lock" copy fm --yes; eq "the loser of a race does not say failed" "$(marker db.fm)" copying
world '{}'; FAKE_EXIT=17 step 17 "did not succeed" trial fm; eq "a lock on the old side" "$(marker db.fm)" failed

echo "--- the logs"
world '{}'; step 0 "OK: 2 log streams" logs "$W/saved/logs"; no_task
eq "saved" "$(cd "$W/saved/logs" && grep -c 'second page line' ./* | paste -sd' ')" "./db-fm_copy_0123abcd.log:1 ./valkey-fm_keys_4567.log:1"
step 1 "exists" logs "$W/saved/logs"
step 0 "before va-move is destroyed" state

echo "--- rehearsal, idle boot, reset, reach, keys"
world '{}'; step 0 "OK: trial" trial engine; right_task copy engine trial MODE; eq "trial" "$(marks)" "db.engine=copying db.engine=none"
for p in cms fm stats; do world '{}'; step 0 "OK: trial-keep" trial-keep "$p"; right_task copy "$p" trial-keep MODE; eq "trial-keep" "$(marker "db.$p")" trial-kept; done
world '{}'; step 0 "OK: create-empty" create-empty engine; right_task copy engine create-empty MODE; eq "create-empty" "$(marker db.engine)" empty
world '{"db.cms":"trial-kept"}'; step 0 "OK: reset" reset cms --yes; right_task copy cms reset MODE; eq "reset" "$(marks)" "db.cms=resetting db.cms=none"
world '{"db.cms":"trial-kept"}'; FAKE_EXIT=13 step 13 "reset (cms) did not succeed" reset cms --yes; eq "a red reset" "$(marker db.cms)" resetting
world '{}'; step 0 "OK: reach" reach fm; right_task copy fm reach MODE+REACH_TARGETS+EXPECT_OPEN; no_write
eq "reach targets" "$(request '.overrides.containerOverrides[0].environment[1].value')" "old-cms:5432 old-engine:5432 old-fm:5432 old-stats:5432 new-cms:5432 new-engine:5432 new-fm:5432 new-stats:5432"
eq "reach expects" "$(request '.overrides.containerOverrides[0].environment[2].value')" "old-cms:5432 old-engine:5432 old-fm:5432 old-stats:5432 new-fm:5432"
world '{}'; step 0 "OK: reach" reach fm --targets "h:1 i:2" --expect-open "i:2"
eq "reach as given" "$(request '.overrides.containerOverrides[0].environment | map(.value) | join("|")')" "reach|h:1 i:2|i:2"
for m in check copy-keys; do world '{}'; step 0 "OK: $m" keys engine "$m" --yes; right_task keys engine "$m" MODE; no_write; done
for p in cms engine fm; do world '{}'; step 0 "OK: flush-new" flush-new "$p" --yes; right_task keys "$p" flush-new MODE; done
world '{"db.cms":"copied"}'; step 0 '"db.cms": "copied"' state; no_task

echo "--- once va-move is applied with use1, nothing writes to the new side"
for a in "trial fm" "copy fm --yes" "reset fm --yes" "unfence fm --yes" "flush-new fm --yes" "keys engine copy-keys --yes"; do
  world '{}' use1
  # shellcheck disable=SC2086 # the words split into command + product (+ flags)
  step 1 "applied with home 'use1'" $a
  no_task; no_write
done
world '{}' use1; step 0 "OK: reach" reach fm

echo "--- --dry-run starts nothing and writes nothing"
world '{}'; step 0 '"taskDefinition": "gkoi-prod2-move-db-engine"' copy engine --yes --dry-run; no_task; no_write

echo "--- refused before any AWS call"
refuse() { local text="$1"; shift; world '{}'; step "${RC:-1}" "$text" "$@"; no_call; }
for a in "copy fm" "fence fm" "unfence fm" "reset fm" "flush-new fm" "keys engine copy-keys"; do
  # shellcheck disable=SC2086 # the words split into command + product (+ keys mode)
  refuse "add --yes to run it" $a
done
refuse "unknown command 'prune'" prune fm --yes
refuse "unknown command 'check'" check engine
refuse "unknown product 'all'" copy all --yes
refuse "keys is for the engine only" keys fm check
refuse "unknown keys mode 'flush'" keys engine flush --yes
refuse "create-empty is for the engine only" create-empty cms
refuse "trial-keep is not for the engine" trial-keep engine
refuse "stats has no Valkey" flush-new stats --yes
refuse "unknown argument PGHOST_NEW=x" reset fm --yes PGHOST_NEW=x
refuse "are for reach only" verify fm --targets "h:1"
refuse "together" reach fm --targets "h:1"
refuse "--targets must be host:port" reach fm --targets 'h:1;id' --expect-open ""
refuse "--expect-open names x:1" reach fm --targets "h:1" --expect-open "x:1"
RC=2 refuse "gkoi-move-db trial" copy

echo "--- a run config that points elsewhere"
world '{}' usw2 '.target_region = "us-west-2"'; step 1 "REFUSED: the run config's target is not us-east-1" copy fm --yes; no_task
world '{}' usw2 '.cluster_arn = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2"'; step 1 "REFUSED: the run config's target" copy fm --yes; no_task
world '{}' usw2 '.families.copy.fm = "gkoi-prod2-move-db-cms"'; step 1 "REFUSED: the run config names 'gkoi-prod2-move-db-cms'" copy fm --yes; no_task
world '{}' usw2 'del(.security_groups.fm)'; step 1 "lacks its subnets / security group" copy fm --yes; no_task
world 'not json'; step 1 "is not a JSON object" copy fm --yes; no_task

echo "--- four products at once do not lose each other's marker"
world '{}'
for p in cms engine fm stats; do "$T" copy "$p" --yes >"$W/par.$p" 2>&1 & done
wait
eq "all four markers" "$(marker db.cms) $(marker db.engine) $(marker db.fm) $(marker db.stats)" "copied copied copied copied"

echo "$((n - fails)) of $n fake-aws steps as expected"
[ "$fails" = 0 ] || exit 1
if [ "${1:-}" = --no-docker ]; then echo "local proof NOT run (--no-docker)"; exit 0; fi
bash "$D/local-proof.sh"
