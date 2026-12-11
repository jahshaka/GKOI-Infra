#!/usr/bin/env bash
# Offline test of tools/gkoi-db-split against fake-aws (fixed answers). No AWS call.
# Proves: every mode x product runs the right family under networks[<family>] (stats: networks.<bootstrap|app>); the
# override is MODE only (+ REACH_TARGETS / EXPECT_OPEN for reach) and never names PGHOST or anything else; prune and
# flush need --yes, the read-only modes do not; unknown modes / products and bad flags are refused BEFORE any AWS call;
# the container's exit code is the tool's.
# Run: tools/tests/db-split/run.sh   (exit 0 = all steps as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-db-split"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
reset() { rm -f "$W/request.json" "$W/calls.log"; : > "$W/calls.log"; }
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2" out; shift 2; n=$((n + 1))
  out="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" != "$want" ] || ! grep -qF -- "$text" <<<"$out"; then
    fails=$((fails + 1)); echo "FAIL $n: $* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$out"
  else echo "ok   $n: $* -> rc $rc"; fi
}
expect_eq() { # <label> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = $2, want $3"; fi
}
# The override sent: exactly one container, the env names allowed, no PGHOST / NEW / OLD / secret name anywhere.
check_override() { # <container> <mode> <reach 0|1>
  local names want
  expect_eq "container override" "$(jq -r '.overrides.containerOverrides | map(.name) | join(",")' "$W/request.json")" "$1"
  names="$(jq -r '[.overrides.containerOverrides[0].environment[].name] | join(",")' "$W/request.json")"
  want=MODE; [ "$3" = 0 ] || want=MODE,REACH_TARGETS,EXPECT_OPEN
  expect_eq "override env names" "$names" "$want"
  expect_eq "MODE" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "MODE") | .value' "$W/request.json")" "$2"
  if jq -e '.overrides | tostring | test("PGHOST|PGPORT|NEW_|OLD_|PASSWORD|KEEP_|URL|secrets|command")' "$W/request.json" >/dev/null; then
    bad "the override names a host / secret / command: $(jq -c .overrides "$W/request.json")"
  else ok "no PGHOST / secret / command override"; fi
}
no_task() { if [ -e "$W/request.json" ]; then bad "a task was started"; else ok "no task started"; fi; }
no_aws_call() { if [ -s "$W/calls.log" ]; then bad "an AWS call was made: $(head -1 "$W/calls.log")"; else ok "no AWS call"; fi; }

# The B5b / B6 shapes: each family has its own network, the SGs name the family so a mix-up shows.
export FAKE_CFG='{"cluster":"gkoi-prod2","bucket":"b","log_group":"/gkoi/prod2/ecs/db-restore",
 "families":{"fm":"gkoi-prod2-db-restore-fm"},
 "prune_families":{"cms":"gkoi-prod2-db-prune-cms","engine":"gkoi-prod2-db-prune-engine","fm":"gkoi-prod2-db-prune-fm","trial":"gkoi-prod2-db-prune-trial"},
 "flush_families":{"cms":"gkoi-prod2-valkey-flush-cms","engine":"gkoi-prod2-valkey-flush-engine","fm":"gkoi-prod2-valkey-flush-fm","trial":"gkoi-prod2-valkey-flush-trial"},
 "networks":{
  "gkoi-prod2-db-restore-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-prune-cms":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prune-cms"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-prune-engine":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prune-engine"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-prune-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prune-fm"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-prune-trial":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prune-trial"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-valkey-flush-cms":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-flush-cms"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-valkey-flush-engine":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-flush-engine"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-valkey-flush-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-flush-fm"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-valkey-flush-trial":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-flush-trial"],"assignPublicIp":"DISABLED"}}}'
export FAKE_STATS_CFG='{"cluster":"gkoi-prod2","family":"gkoi-prod2-stats-db-prune","log_group":"/gkoi/prod2/ecs/stats-db-bootstrap",
 "log_stream":"prune/prune/<task id>",
 "networks":{"bootstrap":{"subnets":["s1"],"securityGroups":["sg-stats-bootstrap"],"assignPublicIp":"DISABLED"},
  "app":{"subnets":["s1"],"securityGroups":["sg-stats-app"],"assignPublicIp":"DISABLED"}}}'
REACH=(--targets "gkoi-prod2-pg-stats.x.rds.amazonaws.com:5432 gkoi-prod2-pg.x.rds.amazonaws.com:5432" --expect-open "gkoi-prod2-pg-stats.x.rds.amazonaws.com:5432")

# 1. Happy path: every mode x product (db-restore's tasks); the network is networks[<family>].
for p in cms engine fm trial; do
  for m in fingerprint-old fingerprint-new prune login-check reach check-old check-new flush; do
    case "$m" in check-*|flush) kind=flush fam="gkoi-prod2-valkey-flush-$p" ;; *) kind=prune fam="gkoi-prod2-db-prune-$p" ;; esac
    extra=(); case "$m" in prune|flush) extra=(--yes) ;; reach) extra=("${REACH[@]}") ;; esac
    reset
    step 0 "OK: $m ($p) exit 0" "$m" "$p" "${extra[@]}"
    expect_eq "$m $p family" "$(jq -r .taskDefinition "$W/request.json")" "$fam"
    expect_eq "$m $p network" "$(jq -c .networkConfiguration.awsvpcConfiguration "$W/request.json")" \
      "$(jq -c --arg f "$fam" '.networks[$f]' <<<"$FAKE_CFG")"
    check_override "$kind" "$m" "$([ "$m" = reach ] && echo 1 || echo 0)"
    if grep -qF -- "--log-stream-name $kind-$p/$kind/0123abcd" "$W/calls.log"; then ok "log stream $kind-$p/$kind/0123abcd"; else bad "log stream: $(grep get-log-events "$W/calls.log")"; fi
  done
done
# the reach inputs arrive as given
reset; step 0 "OK: reach (fm) exit 0" reach fm "${REACH[@]}"
expect_eq "REACH_TARGETS" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "REACH_TARGETS") | .value' "$W/request.json")" "${REACH[1]}"
expect_eq "EXPECT_OPEN" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "EXPECT_OPEN") | .value' "$W/request.json")" "${REACH[3]}"

# 2. stats: its own run config; bootstrap network by default, app only for reach.
for m in fingerprint-old fingerprint-new prune login-check reach; do
  extra=(); case "$m" in prune) extra=(--yes) ;; reach) extra=("${REACH[@]}") ;; esac
  reset
  step 0 "OK: $m (stats) exit 0" "$m" stats "${extra[@]}"
  expect_eq "$m stats family" "$(jq -r .taskDefinition "$W/request.json")" gkoi-prod2-stats-db-prune
  expect_eq "$m stats network" "$(jq -c .networkConfiguration.awsvpcConfiguration.securityGroups "$W/request.json")" '["sg-stats-bootstrap"]'
  check_override prune "$m" "$([ "$m" = reach ] && echo 1 || echo 0)"
  if grep -qF -- "--log-group-name /gkoi/prod2/ecs/stats-db-bootstrap --log-stream-name prune/prune/0123abcd" "$W/calls.log"; then ok "stats log stream"; else bad "stats log: $(grep get-log-events "$W/calls.log")"; fi
done
reset; step 0 "OK: reach (stats) exit 0" reach stats --network app "${REACH[@]}"
expect_eq "reach stats --network app" "$(jq -c .networkConfiguration.awsvpcConfiguration.securityGroups "$W/request.json")" '["sg-stats-app"]'
if grep -q 'db-restore/run-config' "$W/calls.log"; then bad "stats read the db-restore run config"; else ok "stats reads only its own run config"; fi

# 3. --yes: prune and flush refuse without it (before any AWS call); read-only modes never need it (step 1).
for a in "prune fm" "prune stats" "flush engine" "flush trial"; do
  reset
  # shellcheck disable=SC2086 # the pair splits into mode + product
  step 1 "add --yes to run it" $a
  no_aws_call
done

# 4. Refusals, all before any AWS call.
refuse() { # <text> <args…>
  local text="$1"; shift; reset; step "${RC:-1}" "$text" "$@"; no_aws_call
}
refuse "unknown mode 'drop'" drop fm
refuse "unknown mode 'PRUNE'" PRUNE fm --yes
refuse "unknown product 'stat'" fingerprint-old stat
refuse "unknown product 'rehearsal'" prune rehearsal --yes
refuse "unknown product 'all'" check-old all
refuse "stats has no Valkey" check-old stats
refuse "stats has no Valkey" flush stats --yes
refuse "unknown argument --pghost" fingerprint-new fm --pghost h
refuse "unknown argument PGHOST_NEW=x" prune fm --yes PGHOST_NEW=x
refuse "reach needs --targets and --expect-open" reach fm
refuse "reach needs --targets and --expect-open" reach fm --targets "h:5432"
refuse "--targets must be host:port" reach fm --targets "h" --expect-open ""
refuse "--targets must be host:port" reach fm --targets 'h:5432;id' --expect-open ""
refuse "--expect-open names x:1, which is not in --targets" reach fm --targets "h:5432" --expect-open "x:1"
refuse "--targets / --expect-open are for reach only" fingerprint-old fm --targets "h:5432"
refuse "--network is for stats only" fingerprint-old fm --network app
refuse "--network app is for reach only" prune stats --yes --network app
refuse "--network is bootstrap or app" fingerprint-old stats --network other
RC=2 refuse "gkoi-db-split <mode> <product>" fm

# 5. reach with every target expected BLOCKED is allowed (--expect-open "").
reset; step 0 "OK: reach (cms) exit 0" reach cms --targets "h:5432" --expect-open ""
expect_eq "EXPECT_OPEN empty" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "EXPECT_OPEN") | .value' "$W/request.json")" ""

# 6. The run config lacks the product (its store not yet in the data stack) or its network: stop, start nothing.
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","prune_families":{"fm":"gkoi-prod2-db-prune-fm"},"flush_families":{},
 "networks":{"gkoi-prod2-db-prune-other":{"subnets":["s1"],"securityGroups":["sg-tasks"]}}}'
reset; step 1 "has no prune task for cms" fingerprint-old cms
no_task
reset; step 1 "has no flush task for fm" check-old fm
no_task
reset; step 1 "has no network 'gkoi-prod2-db-prune-fm'" fingerprint-old fm
no_task
# the legacy top-level pair is NOT a fallback for this tool (rule 10)
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","prune_families":{"fm":"gkoi-prod2-db-prune-fm"},"subnets":["s1"],"securityGroups":["sg-tasks"]}'
reset; step 1 "has no network 'gkoi-prod2-db-prune-fm'" fingerprint-old fm
no_task
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","prune_families":{"fm":"gkoi-prod2-db-prune-fm"},
 "networks":{"gkoi-prod2-db-prune-fm":{"subnets":["s1"],"securityGroups":[]}}}'
reset; step 1 "lacks its subnets / securityGroups" fingerprint-old fm
unset FAKE_STATS_CFG
reset; step 1 "cannot read SSM /gkoi/prod2/stats/db-prune-run-config" fingerprint-old stats

# 7. The container's exit code is the tool's (prune.sh 5 = identity check failed; valkey-flush 4).
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","prune_families":{"fm":"gkoi-prod2-db-prune-fm"},"flush_families":{"fm":"gkoi-prod2-valkey-flush-fm"},
 "networks":{"gkoi-prod2-db-prune-fm":{"subnets":["s1"],"securityGroups":["sg-tasks","sg-prune-fm"]},"gkoi-prod2-valkey-flush-fm":{"subnets":["s1"],"securityGroups":["sg-tasks","sg-flush-fm"]}}}'
reset; FAKE_EXIT=5 step 5 "prune (fm) did not succeed (prune exit 5)" prune fm --yes
reset; FAKE_EXIT=4 step 4 "flush (fm) did not succeed (flush exit 4)" flush fm --yes

echo "$((n - fails)) of $n steps as expected"
[ "$fails" = 0 ]
