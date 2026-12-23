#!/usr/bin/env bash
# Tests of tools/gkoi-move-efs and of va-move's two probe scripts. First the tool, offline against fake-aws: when a run is
# allowed, the destination guard, the marker's way (only its own keys), an execution with errors. Then, in Docker
# (skipped with --no-docker, which says so): the row rules of fm-orphans.mjs (orphans.test.mjs), and orphans-proof.sh.
# Run: tools/tests/move-efs/run.sh [--no-docker]   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
SCRIPTS="$REPO/envs/prod2/va-move/scripts"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0 GKOI_MOVE_LOCK="$W/lock"
# The tool in a tree of its own: control-home.json is part of what is tested.
mkdir -p "$W/repo/tools/lib" "$W/repo/envs/prod2"
cp "$REPO/tools/gkoi-move-efs" "$W/repo/tools/"; cp "$REPO/tools/lib/gkoi-tools.sh" "$W/repo/tools/lib/"
T="$W/repo/tools/gkoi-move-efs"
fails=0; n=0

ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>

LIVE='{"us-west-2":{"cms":[1,1,0],"cms-api":[1,1,0],"cms-worker":[1,1,0],"statd":[1,1,0]},"us-east-1":{}}'
STOPPED='{"us-west-2":{"cms":[0,0,0],"cms-api":[0,0,0],"cms-worker":[0,0,0],"statd":[0,0,0]},"us-east-1":{"cms":[0,0,0],"cms-api":[0,0,0],"cms-worker":[0,0,0],"statd":[0,0,0]}}'
GOOD='{"FilesTransferred":7,"EstimatedFilesToTransfer":7,"FilesDeleted":2,"EstimatedFilesToDelete":2,"FilesVerified":7,"BytesTransferred":4096,"BytesWritten":4096,"Result":{"PrepareDuration":1000,"PrepareStatus":"SUCCESS","TransferDuration":2500,"TransferStatus":"SUCCESS","VerifyDuration":500,"VerifyStatus":"SUCCESS","TotalDuration":4000}}'
world() { # <markers JSON> <home in control-home.json> <services JSON> [<jq filter on the run config>]
  : >"$W/calls.log"; : >"$W/marks.log"; echo '{}' >"$W/tasks.json"
  echo "{\"home\":\"$2\"}" >"$W/repo/envs/prod2/control-home.json"
  echo "$3" >"$W/services.json"; echo "$GOOD" >"$W/result.json"; echo '["LAUNCHING","TRANSFERRING","SUCCESS"]' >"$W/polls.json"
  jq -nc '{home: "usw2", log_group: "/gkoi/prod2/ecs/move-efs", disks: (["cms","stats"] | map({(.): {
      task_arn: ("arn:aws:datasync:us-east-1:127214190346:task/task-" + .), source_location: ("arn:aws:datasync:us-west-2:127214190346:location/loc-s" + .),
      source_disk: "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-old", destination_location: ("arn:aws:datasync:us-east-1:127214190346:location/loc-d" + .),
      destination_disk: "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-new"}}) | add)}' | jq -c "${4:-.}" >"$W/cfg.json"
  jq -n --arg s "$1" --rawfile c "$W/cfg.json" '{"/gkoi/prod2/move/state": $s, "/gkoi/prod2/move/efs-run-config": $c}' >"$W/ssm.json"
}
OUT=""
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2"; shift 2
  OUT="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$* -> rc $rc"
  else bad "$* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$OUT"; fi
}
marker() { jq -r --arg k "$1" '.["/gkoi/prod2/move/state"] | fromjson | .[$k] // "-"' "$W/ssm.json"; }
values() { grep -E "^efs\.$1=" "$W/marks.log" | cut -d= -f2 | paste -sd' '; } # the disk's marker, in order
nothing() { # no copy started, no marker written
  if grep -qE '^datasync start|put-parameter' "$W/calls.log"; then bad "something was started or written: $(cat "$W/calls.log")"; else ok "nothing started, no marker"; fi
}
E=arn:aws:datasync:us-east-1:127214190346:task/task-cms/execution/exec-1

echo "--- a top-up, PROD running"
for d in cms stats; do
  world '{"db.cms":"ready","db.cms.freshness":"t","efs.other":"x","boxes":0}' usw2 "$LIVE"
  step 0 "OK: $d copied without errors" run "$d"
  eq "the task" "$(grep '^datasync start' "$W/calls.log")" "datasync start-task-execution --region us-east-1 --task-arn arn:aws:datasync:us-east-1:127214190346:task/task-$d --query TaskExecutionArn --output text"
  eq "marker" "$(values "$d")" "copying copied"
  if [[ "$(marker "efs.$d.at")" =~ ^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]]; then ok "with a time"; else bad "time: $(marker "efs.$d.at")"; fi
  eq "only its own keys" "$(grep -vcE "^efs\.$d(\.at|\.execution)?=" "$W/marks.log")" 0
  eq "the others as before" "$(marker db.cms) $(marker db.cms.freshness) $(marker efs.other) $(marker boxes)" "ready t x 0"
done
for t in "files copied 7 of 7, deleted 2 of 2" "bytes sent 4096" "transfer 2.5, verify 0.5, total 4"; do
  if grep -qF "$t" <<<"$OUT"; then ok "prints '$t'"; else bad "no '$t' in: $OUT"; fi
done

echo "--- the last top-up"
world '{"efs.cms":"copied","boxes":0}' use1 "$STOPPED"
step 0 "OK: cms" run cms --final; eq "marker" "$(values cms)" "copying-final final"
step 0 "OK: cms" run cms --final; eq "a repeat at S6" "$(marker efs.cms)" final
world '{}' use1 "$STOPPED"; step 1 "only the switch's last top-up may run" run cms; nothing
world '{}' usw2 "$STOPPED"; step 1 "--final belongs to the switch" run cms --final; nothing
world '{}' elsewhere "$STOPPED"; step 1 "no usable home" run cms; nothing
world '{}' usw2 "$LIVE"; echo 'not json' >"$W/repo/envs/prod2/control-home.json"; step 1 "no usable home" run cms; nothing
world '{}' use1 "$(jq -c '.["us-west-2"]["cms-worker"] = [0,1,0]' <<<"$STOPPED")"; step 1 "not at 0 in us-west-2: cms-worker (wanted 0, running 1" run cms --final; nothing
world '{}' use1 "$(jq -c '.["us-east-1"].cms = [1,0,0]' <<<"$STOPPED")"; step 1 "not at 0 in us-east-1: cms (wanted 1" run cms --final; nothing
world '{}' use1 "$(jq -c '.["us-east-1"].cms = [1,1,0]' <<<"$STOPPED")"; step 0 "OK: stats" run stats --final; eq "only its own writers count" "$(marker efs.stats)" final
world '{}' use1 "$(jq -c 'del(.["us-west-2"].statd)' <<<"$STOPPED")"; step 1 "no such service in us-west-2: statd" run stats --final; nothing
world '{}' use1 "[$STOPPED,$(jq -c '.["us-west-2"].cms = [1,0,1]' <<<"$STOPPED")]"; step 1 "NOT final" run cms --final
eq "a writer came back during the copy" "$(values cms)" "copying-final copied"

echo "--- a final copy needs every task that mounts the disk STOPPED, services at 0 or not"
tasks() { world '{}' use1 "$STOPPED"; echo "$1" >"$W/tasks.json"; } # <region → [[family, last status], …]>
for r in us-west-2 us-east-1; do
  for t in "cms-migrate RUNNING" "cms-migrate PENDING" "cms STOPPING" "cms-api DEACTIVATING" "cms-worker DEPROVISIONING"; do
    tasks "{\"$r\":[[\"gkoi-prod2-fm-api\",\"RUNNING\"],[\"gkoi-prod2-${t% *}\",\"${t#* }\"]]}"
    step 1 "not stopped in $r: gkoi-prod2-$t" run cms --final; nothing
  done
  tasks "{\"$r\":[[\"gkoi-prod2-statd\",\"STOPPING\"]]}"; step 1 "not stopped in $r: gkoi-prod2-statd STOPPING" run stats --final; nothing
  tasks '{}'; FAKE_LIST="$r" step 1 "cannot list the tasks in $r" run cms --final; nothing
  tasks "{\"$r\":[[\"gkoi-prod2-cms\",\"STOPPED\"]]}"; FAKE_DESCRIBE=short step 1 "cannot read every task in $r" run cms --final; nothing
done
tasks '{"us-west-2":[["gkoi-prod2-cms","STOPPED"],["gkoi-prod2-cms-migrate","STOPPED"],["gkoi-prod2-fm-api","RUNNING"],["gkoi-prod2-statd","RUNNING"]]}'
step 0 "OK: cms" run cms --final; eq "stopped ones and other products do not count" "$(marker efs.cms)" final
tasks "$(jq -nc '{"us-west-2": ([range(150) | ["gkoi-prod2-fm-worker","STOPPED"]] + [["gkoi-prod2-cms-migrate","STOPPING"]])}')"
step 1 "gkoi-prod2-cms-migrate STOPPING" run cms --final; nothing
world '{}' usw2 "$LIVE"; echo '{"us-west-2":[["gkoi-prod2-cms","RUNNING"]]}' >"$W/tasks.json"; step 0 "OK: cms" run cms

echo "--- how much a final copy may delete"
many() { # <markers> <to delete> <deleted>
  world "$1" use1 "$STOPPED"; jq -c ".EstimatedFilesToDelete = $2 | .FilesDeleted = $3" <<<"$GOOD" >"$W/result.json"
}
many '{}' 50 50; step 0 "deleted 50 of 50" run cms --final; eq "50 pass" "$(marker efs.cms)" final
many '{}' 51 0; step 1 "NOT final: 51 files to delete on the new disk, more than 50" run cms --final
eq "marker" "$(values cms) $(grep -c '^datasync cancel-task-execution --region us-east-1 --task-execution-arn '"$E" "$W/calls.log")" "copying-final held:51 1"
many '{}' 51 51; FAKE_CANCEL=refuse step 1 "the cancel was refused" run cms --final; eq "deleted all the same: still held" "$(marker efs.cms)" held:51
echo '["SUCCESS"]' >"$W/polls.json"; echo "$GOOD" >"$W/result.json"; : >"$W/calls.log"
step 1 "had 51 files to delete" run cms --final; nothing # the next run finds nothing left to delete
step 1 "had 51 files to delete" run cms --final --max-deletes 50; nothing
step 1 "efs.cms is held:51" wait cms; nothing
step 0 "OK: cms" run cms --final --max-deletes 51; eq "raised knowingly" "$(marker efs.cms)" final
many '{"efs.cms":"copying-final","efs.cms.execution":"'"$E"'"}' 200 200; echo '["SUCCESS"]' >"$W/polls.json"
step 1 "had 200 files to delete, more than 50" run cms --final; nothing # a cut-off final run is not skipped either
step 1 "NOT final: 200 files to delete" wait cms; eq "wait holds it" "$(marker efs.cms)" held:200
many '{"efs.cms":"copying-final","efs.cms.execution":"'"$E"'"}' 200 200; echo '["SUCCESS"]' >"$W/polls.json"
step 0 "OK: cms" wait cms --max-deletes 200; eq "wait, raised knowingly" "$(marker efs.cms)" final
many '{}' 200 200; step 0 "deleted 200 of 200" run cms --final --max-deletes 200; eq "raised at once" "$(marker efs.cms)" final
many '{"efs.cms":"held:51"}' 200 200; echo '{"home":"usw2"}' >"$W/repo/envs/prod2/control-home.json"
step 0 "deleted 200 of 200" run cms; eq "a top-up has no limit, and prints the count" "$(marker efs.cms)" copied
step 1 "for a final copy only" run cms --max-deletes 9
step 1 "needs a number" run cms --final --max-deletes all

echo "--- never once the new side is in use"
world '{"boxes":1}' use1 "$STOPPED"; step 1 "past the point of no return" run cms --final; nothing
world '{"boxes":5}' usw2 "$LIVE"; step 1 "past the point of no return" run cms; nothing
world '{}' use1 "$STOPPED" '.home = "use1"'; step 1 "the new disk is the LIVE one" run cms --final; nothing
world '{}' use1 "$STOPPED" '.home = "use1" | .disks = {}'; step 1 "has no cms copy task" run cms --final; nothing

echo "--- a destination outside us-east-1"
for f in destination_location destination_disk task_arn; do
  world '{}' usw2 "$LIVE" ".disks.cms.$f |= sub(\"us-east-1\"; \"us-west-2\")"; step 1 "REFUSED: the cms task does not copy us-west-2 -> us-east-1" run cms; nothing
done
world '{}' usw2 "$LIVE" '.disks.cms.source_disk |= sub("us-west-2"; "us-east-1")'; step 1 "does not copy" run cms; nothing
world '{}' usw2 "$LIVE" 'del(.disks.cms.destination_disk)'; step 1 "does not copy" run cms; nothing

echo "--- an execution with errors"
red() { # <label> <last status> <jq filter on the result> <text>
  world '{"efs.cms":"copied"}' usw2 "$LIVE"
  echo "[\"PREPARING\",\"$2\"]" >"$W/polls.json"; jq -c "$3" <<<"$GOOD" >"$W/result.json"
  step 1 "$4" run cms
  eq "$1: marker" "$(values cms) $(marker efs.cms.at)" "copying failed -"
  if grep -qF "[ERROR] Verification failed: /a/b" <<<"$OUT" && grep -qF -- "--log-stream-name task-cms-exec-1 " "$W/calls.log"; then ok "$1: its log is shown"; else bad "$1: log: $OUT"; fi
}
red "status" ERROR '.Result.ErrorCode = "OpNotSupp" | .Result.ErrorDetail = "mismatch"' "status ERROR; OpNotSupp: mismatch"
red "error code" SUCCESS '.Result.ErrorCode = "X"' "has errors: X:"
red "verify" SUCCESS '.Result.VerifyStatus = "ERROR"' "VerifyStatus ERROR"
red "short" SUCCESS '.FilesTransferred = 5' "2 of 7 files not copied"
red "not deleted" SUCCESS '.FilesDeleted = 1' "1 of 2 files not deleted"
world '{"efs.cms":"copied"}' usw2 "$LIVE"; FAKE_START=refuse step 1 "DataSync started nothing" run cms; eq "marker" "$(marker efs.cms)" failed

echo "--- a run that was cut off: wait"
world '{}' use1 "$STOPPED"; echo '["TRANSFERRING"]' >"$W/polls.json"
GKOI_POLL_MAX=2 step 1 "did not end in time" run cms --final; eq "marker" "$(marker efs.cms) $(marker efs.cms.execution)" "copying-final $E"
step 1 "still running" run cms --final
step 0 "last execution TRANSFERRING" status cms
echo '["SUCCESS"]' >"$W/polls.json"; step 0 "OK: cms" wait cms; eq "marker" "$(marker efs.cms)" final
: >"$W/calls.log"; step 0 "stays final" wait cms; nothing
: >"$W/calls.log"; step 0 "efs.cms = final 20" status cms; nothing
world '{}' usw2 "$LIVE"; step 1 "nothing to wait for" wait cms; nothing
step 0 "efs.cms = none" status cms

echo "--- refused before any AWS call"
for a in "run all" "run cms --force" "wait cms --final" "copy cms"; do
  world '{}' usw2 "$LIVE"
  # shellcheck disable=SC2086 # the words split into command + disk (+ flag)
  step 1 "unknown" $a
  if [ -s "$W/calls.log" ]; then bad "an AWS call was made"; else ok "no AWS call"; fi
done
step 2 "gkoi-move-efs run" run

echo "--- the probes only read"
WRITES='(Delete|Put|Copy|Create|Upload|Abort|Complete|Restore)[A-Za-z]*Command|\b(DELETE|UPDATE|INSERT|TRUNCATE|DROP|ALTER|CREATE)\b'
for f in fm-orphans.mjs s3-probe.mjs; do
  if grep -nE "$WRITES" "$SCRIPTS/$f"; then bad "$f holds a write"; else ok "$f holds no write"; fi
done
if grep -qE "$WRITES" <<<"new DeleteObjectCommand({"; then ok "the pattern finds one"; else bad "the pattern is blind"; fi

echo "$((n - fails)) of $n offline steps as expected"
[ "$fails" = 0 ] || exit 1
if [ "${1:-}" = --no-docker ]; then echo "Docker parts NOT run (--no-docker)"; exit 0; fi
echo "--- fm-orphans' row rules"
timeout 120 docker run --rm --name "gkoi-orphans-unit-$$" --cpuset-cpus=2-19 --network none --user "$(id -u):$(id -g)" \
  -v "$SCRIPTS":/scripts:ro -v "$D":/t:ro "${NODE_IMAGE:-node:22-bookworm-slim}" node --test --test-reporter=tap /t/orphans.test.mjs >"$W/unit.log" 2>&1; rc=$?
grep -E '^(ok|not ok|# (tests|pass|fail) )' "$W/unit.log"
if [ "$rc" != 0 ] || ! grep -qE '^# pass [1-9]' "$W/unit.log"; then cat "$W/unit.log"; exit 1; fi
bash "$D/orphans-proof.sh"
