#!/usr/bin/env bash
# Offline test of tools/gkoi-db-restore against fake-aws (fixed answers): the RunTask request carries the family's OWN
# network from the run config's networks (SPEC-PROD-NO-CROSSOVER-V1 B5b), a pre-B5b config (no networks key) still
# works until B8, and a config with networks but none for the family stops with a clear message. No AWS call.
# Run: tools/tests/db-restore/run.sh   (exit 0 = all steps as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-db-restore"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0
KEY=fm/20261211T000000Z/filemanager.dump
fails=0; n=0
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2" out; shift 2; n=$((n + 1))
  out="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" != "$want" ] || ! grep -qF -- "$text" <<<"$out"; then
    fails=$((fails + 1)); echo "FAIL $n: $* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$out"
  else echo "ok   $n: $* -> rc $rc"; fi
}
sent() { jq -c '.networkConfiguration.awsvpcConfiguration' "$W/request.json"; }
expect_sent() { # <expected awsvpcConfiguration>
  n=$((n + 1)); local got; got="$(sent)"
  if [ "$got" = "$1" ]; then echo "ok   $n: sent $got"; else fails=$((fails + 1)); echo "FAIL $n: sent $got, want $1"; fi
}

# B5b shape: one network per family; the fm restore family keeps the shared SG, a prune family has its product SG.
export FAKE_CFG='{"cluster":"gkoi-prod2","bucket":"b","log_group":"/gkoi/prod2/ecs/db-restore",
 "families":{"cms":"gkoi-prod2-db-restore-cms","engine":"gkoi-prod2-db-restore-engine","fm":"gkoi-prod2-db-restore-fm"},
 "prune_families":{"fm":"gkoi-prod2-db-prune-fm"},"flush_families":{"fm":"gkoi-prod2-valkey-flush-fm"},
 "networks":{"gkoi-prod2-db-restore-cms":{"subnets":["s1","s2"],"securityGroups":["sg-tasks"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-restore-engine":{"subnets":["s1","s2"],"securityGroups":["sg-tasks"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-restore-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-fm-only-for-this-test"],"assignPublicIp":"DISABLED"},
  "gkoi-prod2-db-prune-fm":{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-prod-fm"],"assignPublicIp":"DISABLED"}}}'
step 0 '"sg-fm-only-for-this-test"' fm "$KEY" --dry-run
step 0 "RESTORE_OK (fm)" fm "$KEY"
expect_sent '{"subnets":["s1","s2"],"securityGroups":["sg-tasks","sg-fm-only-for-this-test"],"assignPublicIp":"DISABLED"}'

# networks present but none for this family: stop, start nothing.
export FAKE_CFG='{"cluster":"gkoi-prod2","bucket":"b","log_group":"g","families":{"fm":"gkoi-prod2-db-restore-fm"},
 "networks":{"gkoi-prod2-db-prune-fm":{"subnets":["s1"],"securityGroups":["sg-tasks","sg-prod-fm"]}}}'
rm -f "$W/request.json"
step 1 "the run config has no network for gkoi-prod2-db-restore-fm (is envs/prod2/db-restore applied with B5b?)" fm "$KEY"
n=$((n + 1)); if [ -e "$W/request.json" ]; then fails=$((fails + 1)); echo "FAIL $n: a task was started"; else echo "ok   $n: no task started"; fi

# a network without security groups: stop.
export FAKE_CFG='{"cluster":"gkoi-prod2","bucket":"b","log_group":"g","families":{"fm":"gkoi-prod2-db-restore-fm"},
 "networks":{"gkoi-prod2-db-restore-fm":{"subnets":["s1"],"securityGroups":[]}}}'
step 1 "lacks its subnets / securityGroups" fm "$KEY" --dry-run

# the pre-B5b shape (no networks key): the single top-level pair, until B8.
export FAKE_CFG='{"cluster":"gkoi-prod2","bucket":"b","log_group":"g","families":{"fm":"gkoi-prod2-db-restore-fm"},
 "subnets":["s1","s2"],"securityGroups":["sg-tasks"]}'
step 0 "RESTORE_OK (fm)" fm "$KEY"
expect_sent '{"subnets":["s1","s2"],"securityGroups":["sg-tasks"],"assignPublicIp":"DISABLED"}'

echo "$((n - fails)) of $n steps as expected"
[ "$fails" = 0 ]
