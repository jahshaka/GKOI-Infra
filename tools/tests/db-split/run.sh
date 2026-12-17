#!/usr/bin/env bash
# Offline test of tools/gkoi-db-split against fake-aws (fixed answers). No AWS call.
# Proves: every mode x product runs the right family (copy-<p>, stats-db-copy, valkey-keys-engine) under
# networks[<family>] (stats: networks.<bootstrap|app>); the override is MODE only (+ REACH_TARGETS / EXPECT_OPEN for
# reach) and never names a host, a secret or a command; copy, reset and keys copy-keys need --yes, trial and the
# read-only modes do not; --dry-run prints the request and starts nothing; the tool runs only the split's own families
# (a run config naming another family is refused); unknown modes / products and bad flags are refused BEFORE any AWS
# call; every log page is printed with the TIME lines; the container's exit code is the tool's.
# Run: tools/tests/db-split/run.sh   (exit 0 = all steps as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-db-split"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
reset() { rm -f "$W/request.json" "$W/calls.log"; : > "$W/calls.log"; }
LAST_OUT=""
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2" out; shift 2; n=$((n + 1))
  out="$("$T" "$@" 2>&1)"; rc=$?
  LAST_OUT="$out"
  if [ "$rc" != "$want" ] || ! grep -qF -- "$text" <<<"$out"; then
    fails=$((fails + 1)); echo "FAIL $n: $* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$out"
  else echo "ok   $n: $* -> rc $rc"; fi
}
expect_eq() { # <label> <got> <want>
  if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = $2, want $3"; fi
}
# The override sent: exactly one container, the env names allowed, no host / secret / command anywhere.
check_override() { # <container> <mode> <extra: 0 | 1 (reach) | ready>
  local names want
  expect_eq "container override" "$(jq -r '.overrides.containerOverrides | map(.name) | join(",")' "$W/request.json")" "$1"
  names="$(jq -r '[.overrides.containerOverrides[0].environment[].name] | join(",")' "$W/request.json")"
  case "$3" in 0) want=MODE ;; 1) want=MODE,REACH_TARGETS,EXPECT_OPEN ;; ready) want=MODE,READY_FRESHNESS ;; esac
  expect_eq "override env names" "$names" "$want"
  expect_eq "MODE" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "MODE") | .value' "$W/request.json")" "$2"
  if jq -e '.overrides | tostring | test("PGHOST|PGPORT|NEW_|OLD_|PASSWORD|DB_NAME|DB_ROLE|URL|COPY_TEST|secrets|command")' "$W/request.json" >/dev/null; then
    bad "the override names a host / secret / command: $(jq -c .overrides "$W/request.json")"
  else ok "no host / secret / command override"; fi
}
no_task() { if grep -q '^ecs run-task' "$W/calls.log"; then bad "a task was started"; else ok "no task started"; fi; }
no_aws_call() { if [ -s "$W/calls.log" ]; then bad "an AWS call was made: $(head -1 "$W/calls.log")"; else ok "no AWS call"; fi; }

# The revision 5 shapes: each family has its own network, the SGs name the family so a mix-up shows.
CFG_FULL='{"cluster":"gkoi-prod2","log_group":"/gkoi/prod2/ecs/db-restore",
 "copy_families":{"cms":"gkoi-prod2-db-copy-cms","engine":"gkoi-prod2-db-copy-engine","fm":"gkoi-prod2-db-copy-fm"},
 "keys_families":{"engine":"gkoi-prod2-valkey-keys-engine"},
 "homes":{"cms":"shared","engine":"shared","fm":"shared"},
 "networks":{
  "gkoi-prod2-db-copy-cms":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prod-cms"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-copy-engine":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prod-engine"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-copy-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prod-fm"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-valkey-keys-engine":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prod-engine-keys"],"assignPublicIp":"DISABLED"}}}'
export FAKE_CFG="$CFG_FULL"
STATS_CFG_FULL='{"cluster":"gkoi-prod2","family":"gkoi-prod2-stats-db-copy","log_group":"/gkoi/prod2/ecs/stats-db-bootstrap",
 "log_stream":"copy/copy/<task id>","home":"shared",
 "networks":{"bootstrap":{"subnets":["s1"],"securityGroups":["sg-stats-bootstrap"],"assignPublicIp":"DISABLED"},
  "app":{"subnets":["s1"],"securityGroups":["sg-stats-app"],"assignPublicIp":"DISABLED"}}}'
export FAKE_STATS_CFG="$STATS_CFG_FULL"
FRESH_T="ins=10,upd=2,del=0,sha=0123456789abcdef"
printf '{"cms":"shared","engine":"shared","fm":"shared","stats":"shared"}' > "$W/home.json"
export GKOI_DB_HOME_FILE="$W/home.json"
REACH=(--targets "gkoi-prod2-pg-stats.x.rds.amazonaws.com:5432 gkoi-prod2-pg.x.rds.amazonaws.com:5432" --expect-open "gkoi-prod2-pg-stats.x.rds.amazonaws.com:5432")

# 1. Happy path: every copy mode x product (db-restore's tasks); the network is networks[<family>]; every log page and
#    the TIME lines are printed.
for p in cms engine fm; do
  for m in trial copy settings verify ready reset unfence reach; do
    fam="gkoi-prod2-db-copy-$p"
    extra=(); case "$m" in copy|reset|unfence) extra=(--yes) ;; ready) extra=(--freshness "$FRESH_T") ;; reach) extra=("${REACH[@]}") ;; esac
    reset
    step 0 "OK: $m ($p) exit 0" "$m" "$p" "${extra[@]}"
    expect_eq "$m $p family" "$(jq -r .taskDefinition "$W/request.json")" "$fam"
    expect_eq "$m $p network" "$(jq -c .networkConfiguration.awsvpcConfiguration "$W/request.json")" \
      "$(jq -c --arg f "$fam" '.networks[$f]' <<<"$FAKE_CFG")"
    check_override copy "$m" "$(case "$m" in reach) echo 1 ;; ready) echo ready ;; *) echo 0 ;; esac)"
    if grep -qF -- "--log-stream-name copy-$p/copy/0123abcd" "$W/calls.log"; then ok "log stream copy-$p/copy/0123abcd"; else bad "log stream: $(grep get-log-events "$W/calls.log")"; fi
    if grep -qF "second page line" <<<"$LAST_OUT" && grep -qF "  copy: TIMES dump=1.00s total=2.00s" <<<"$LAST_OUT"; then ok "both log pages + the TIMES line printed"; else bad "log pages / times: $LAST_OUT"; fi
  done
done
# the reach inputs arrive as given
reset; step 0 "OK: reach (fm) exit 0" reach fm "${REACH[@]}"
expect_eq "REACH_TARGETS" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "REACH_TARGETS") | .value' "$W/request.json")" "${REACH[1]}"
expect_eq "EXPECT_OPEN" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "EXPECT_OPEN") | .value' "$W/request.json")" "${REACH[3]}"

# 2. keys engine: check (no --yes) and copy-keys (--yes), the keys family + its network.
for m in check copy-keys; do
  extra=(); [ "$m" = copy-keys ] && extra=(--yes)
  reset
  step 0 "OK: $m (engine) exit 0" keys engine "$m" "${extra[@]}"
  expect_eq "keys $m family" "$(jq -r .taskDefinition "$W/request.json")" gkoi-prod2-valkey-keys-engine
  expect_eq "keys $m network" "$(jq -c .networkConfiguration.awsvpcConfiguration.securityGroups "$W/request.json")" '["sg-tasks","sg-prod-engine-keys"]'
  check_override keys "$m" 0
  if grep -qF -- "--log-stream-name keys-engine/keys/0123abcd" "$W/calls.log"; then ok "log stream keys-engine/keys/0123abcd"; else bad "keys log: $(grep get-log-events "$W/calls.log")"; fi
done

# 3. stats: its own run config; bootstrap network by default, app only for reach.
for m in trial copy settings verify ready reset unfence reach; do
  extra=(); case "$m" in copy|reset|unfence) extra=(--yes) ;; ready) extra=(--freshness "$FRESH_T") ;; reach) extra=("${REACH[@]}") ;; esac
  reset
  step 0 "OK: $m (stats) exit 0" "$m" stats "${extra[@]}"
  expect_eq "$m stats family" "$(jq -r .taskDefinition "$W/request.json")" gkoi-prod2-stats-db-copy
  expect_eq "$m stats network" "$(jq -c .networkConfiguration.awsvpcConfiguration.securityGroups "$W/request.json")" '["sg-stats-bootstrap"]'
  check_override copy "$m" "$(case "$m" in reach) echo 1 ;; ready) echo ready ;; *) echo 0 ;; esac)"
  if grep -qF -- "--log-group-name /gkoi/prod2/ecs/stats-db-bootstrap --log-stream-name copy/copy/0123abcd" "$W/calls.log"; then ok "stats log stream"; else bad "stats log: $(grep get-log-events "$W/calls.log")"; fi
done
reset; step 0 "OK: reach (stats) exit 0" reach stats --network app "${REACH[@]}"
expect_eq "reach stats --network app" "$(jq -c .networkConfiguration.awsvpcConfiguration.securityGroups "$W/request.json")" '["sg-stats-app"]'
if grep -q 'db-restore/run-config' "$W/calls.log"; then bad "stats read the db-restore run config"; else ok "stats reads only its own run config"; fi

# 4. --dry-run: the request is printed, nothing is started (only the run config is read).
reset; step 0 '"taskDefinition": "gkoi-prod2-db-copy-engine"' copy engine --yes --dry-run
no_task
if grep -qF '"name": "MODE"' <<<"$LAST_OUT" && grep -qF '"value": "copy"' <<<"$LAST_OUT"; then ok "dry run prints the MODE override"; else bad "dry run output: $LAST_OUT"; fi
reset; step 0 '"taskDefinition": "gkoi-prod2-valkey-keys-engine"' keys engine check --dry-run
no_task
reset; step 0 "DRY RUN: stats: trial" trial stats --dry-run
no_task

# 5. --yes: copy, reset and copy-keys refuse without it (before any AWS call); trial and the read-only modes never
#    need it (steps 1-3).
for a in "copy fm" "copy stats" "reset engine" "reset stats" "fence fm" "unfence cms" "keys engine copy-keys"; do
  reset
  # shellcheck disable=SC2086 # the words split into mode + product (+ keys mode)
  step 1 "add --yes to run it" $a
  no_aws_call
done
reset; step 1 "add --yes to run it" copy cms --dry-run
no_aws_call

# 6. Refusals, all before any AWS call.
refuse() { # <text> <args…>
  local text="$1"; shift; reset; step "${RC:-1}" "$text" "$@"; no_aws_call
}
refuse "unknown mode 'prune'" prune fm --yes
refuse "unknown mode 'flush'" flush engine --yes
refuse "unknown mode 'fingerprint-old'" fingerprint-old fm
refuse "unknown mode 'TRIAL'" TRIAL fm
refuse "unknown product 'trial'" verify trial
refuse "unknown product 'all'" trial all
refuse "unknown product 'shared'" reset shared --yes
refuse "keys is for the engine only" keys fm check
refuse "keys is for the engine only" keys stats check
refuse "unknown keys mode 'flush'" keys engine flush --yes
refuse "keys needs a mode" keys engine
refuse "unknown argument --pghost" verify fm --pghost h
refuse "unknown argument PGHOST_NEW=x" reset fm --yes PGHOST_NEW=x
refuse "unknown argument --mode" verify fm --mode reset
refuse "reach needs --targets and --expect-open" reach fm
refuse "reach needs --targets and --expect-open" reach fm --targets "h:5432"
refuse "--targets must be host:port" reach fm --targets "h" --expect-open ""
refuse "--targets must be host:port" reach fm --targets 'h:5432;id' --expect-open ""
refuse "--expect-open names x:1, which is not in --targets" reach fm --targets "h:5432" --expect-open "x:1"
refuse "--targets / --expect-open are for reach only" verify fm --targets "h:5432"
refuse "--network is for stats only" verify fm --network app
refuse "--network app is for reach only" verify stats --network app
refuse "--network is bootstrap or app" verify stats --network other
refuse "ready needs --freshness" ready fm
refuse "ready needs --freshness" ready fm --freshness "ins=1,upd=2"
refuse "ready needs --freshness" ready fm --freshness 'ins=1,upd=2,del=3,sha=0123456789abcdef;x'
refuse "--freshness is for ready only" verify fm --freshness "$FRESH_T"
RC=2 refuse "gkoi-db-split trial" fm

# 7. reach with every target expected BLOCKED is allowed (--expect-open "").
reset; step 0 "OK: reach (cms) exit 0" reach cms --targets "h:5432" --expect-open ""
expect_eq "EXPECT_OPEN empty" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "EXPECT_OPEN") | .value' "$W/request.json")" ""

# 8. The run config lacks the product (its store not yet in the data stack) or its network: stop, start nothing.
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","copy_families":{"fm":"gkoi-prod2-db-copy-fm"},"keys_families":{},
 "networks":{"gkoi-prod2-db-copy-other":{"subnets":["s1"],"securityGroups":["sg-tasks"]}}}'
reset; step 1 "has no copy task for cms" verify cms
no_task
reset; step 1 "has no keys task for engine" keys engine check
no_task
reset; step 1 "has no network 'gkoi-prod2-db-copy-fm'" verify fm
no_task
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","copy_families":{"fm":"gkoi-prod2-db-copy-fm"},
 "networks":{"gkoi-prod2-db-copy-fm":{"subnets":["s1"],"securityGroups":[]}}}'
reset; step 1 "lacks its subnets / securityGroups" verify fm
no_task
# the old snapshot-era / Lightsail families are never run, whatever the run config says
export FAKE_CFG='{"cluster":"gkoi-prod2","log_group":"g","copy_families":{"fm":"gkoi-prod2-db-restore-fm","cms":"gkoi-prod2-db-copy-fm"},
 "networks":{"gkoi-prod2-db-restore-fm":{"subnets":["s1"],"securityGroups":["sg-tasks"]},"gkoi-prod2-db-copy-fm":{"subnets":["s1"],"securityGroups":["sg-tasks"]}}}'
reset; step 1 "which this tool never runs" reset fm --yes
no_task
reset; step 1 "the run config maps copy cms to 'gkoi-prod2-db-copy-fm': refusing" reset cms --yes
no_task
unset FAKE_STATS_CFG
reset; step 1 "cannot read SSM /gkoi/prod2/stats/db-copy-run-config" verify stats

# 9. The container's exit code is the tool's (copy.sh 9 = not parked, 11 = verify differs; valkey-keys 5).
export FAKE_CFG="$CFG_FULL"
reset; FAKE_EXIT=9 step 9 "copy (fm) did not succeed (copy exit 9)" copy fm --yes
reset; FAKE_EXIT=11 step 11 "verify (engine) did not succeed (copy exit 11)" verify engine
reset; FAKE_EXIT=5 step 5 "copy-keys (engine) did not succeed (keys exit 5)" keys engine copy-keys --yes


# 10. Audit M3: the SWITCHED fact. The home in this checkout (db-home.json) and the applied one (the run config) must
#     both be "shared" for trial / copy / settings / ready / reset, both "own" for fence; verify, reach, unfence and
#     keys run in either. Refusals start no task.
export FAKE_CFG="$CFG_FULL"
own_file() { printf '{"cms":"shared","engine":"shared","fm":"%s","stats":"%s"}' "$1" "$1" > "$W/home.json"; }
own_cfg() { jq -c --arg h "$1" '.homes.fm = $h' <<<"$CFG_FULL"; }
own_stats_cfg() { jq -c --arg h "$1" '.home = $h' <<<"$STATS_CFG_FULL"; }
# (a) switched everywhere: the write modes are refused, verify / reach / fence / unfence run
own_file own; FAKE_CFG="$(own_cfg own)"; FAKE_STATS_CFG="$(own_stats_cfg own)"; export FAKE_CFG FAKE_STATS_CFG
for a in "trial fm" "copy fm --yes" "settings fm" "reset fm --yes" "trial stats" "copy stats --yes" "reset stats --yes"; do
  reset
  # shellcheck disable=SC2086 # the words split into mode + product (+ flags)
  step 1 "is switched or switching (db-home.json: own, applied: own)" $a
  no_task
done
reset; step 1 "is switched or switching" ready fm --freshness "$FRESH_T"
no_task
reset; step 0 "OK: verify (fm) exit 0" verify fm
reset; step 0 "OK: fence (fm) exit 0" fence fm --yes
expect_eq "fence MODE" "$(jq -r '.overrides.containerOverrides[0].environment[0].value' "$W/request.json")" fence
reset; step 0 "OK: fence (stats) exit 0" fence stats --yes
reset; step 0 "OK: unfence (fm) exit 0" unfence fm --yes
reset; step 0 "OK: reach (fm) exit 0" reach fm "${REACH[@]}"
# the other products are untouched by fm's flip
reset; step 0 "OK: copy (cms) exit 0" copy cms --yes
# (b) not switched: fence is refused
own_file shared; export FAKE_CFG="$CFG_FULL" FAKE_STATS_CFG="$STATS_CFG_FULL"
reset; step 1 "fence: fm is not switched (db-home.json: shared, applied: shared)" fence fm --yes
no_task
reset; step 1 "fence: stats is not switched" fence stats --yes
no_task
# (c) the checkout flipped, db-restore not yet applied (applied: shared): every write mode AND fence refused; verify warns
own_file own; FAKE_CFG="$(own_cfg shared)"; export FAKE_CFG
reset; step 1 "(db-home.json: own, applied: shared)" copy fm --yes
no_task
reset; step 1 "(db-home.json: own, applied: shared)" reset fm --yes
no_task
reset; step 1 "fence: fm is not switched (db-home.json: own, applied: shared)" fence fm --yes
no_task
reset; step 0 "WARNING: db-home.json says own but the applied task says shared" verify fm
# (d) the reverse (applied own, checkout shared: a rollback not yet applied): writes refused
own_file shared; FAKE_CFG="$(own_cfg own)"; export FAKE_CFG
reset; step 1 "(db-home.json: shared, applied: own)" trial fm
no_task
# (e) a run config without homes (a stack not applied with this build): refused, no task
own_file shared; FAKE_CFG="$(jq -c 'del(.homes)' <<<"$CFG_FULL")"; export FAKE_CFG
reset; step 1 "has no home for fm" verify fm
no_task
# (f) no readable home file: refused before any AWS call
export GKOI_DB_HOME_FILE="$W/missing.json"
reset; step 1 "cannot read fm's home" verify fm
no_aws_call
export GKOI_DB_HOME_FILE="$W/home.json"; own_file shared; export FAKE_CFG="$CFG_FULL"
# (g) ready sends READY_FRESHNESS as given
reset; step 0 "OK: ready (engine) exit 0" ready engine --freshness "$FRESH_T"
expect_eq "READY_FRESHNESS" "$(jq -r '.overrides.containerOverrides[0].environment[] | select(.name == "READY_FRESHNESS") | .value' "$W/request.json")" "$FRESH_T"
# (h) the FRESHNESS a verify printed is repeated by the tool (the fake log has none: nothing printed)
reset; step 0 "OK: verify (cms) exit 0" verify cms
if grep -q "freshness (give it to" <<<"$LAST_OUT"; then bad "a freshness line without a FRESHNESS in the log"; else ok "no FRESHNESS in the log: none repeated"; fi
echo "$((n - fails)) of $n steps as expected"
[ "$fails" = 0 ]
