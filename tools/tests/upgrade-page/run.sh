#!/usr/bin/env bash
# Offline test of tools/gkoi-upgrade-page against fake-aws (the store's keys in a temp file): on / off / status, the
# kept start time, the message rules, the dry run, a concurrent write and a missing store. No AWS call.
# Run: tools/tests/upgrade-page/run.sh   (exit 0 = all steps as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-upgrade-page"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_STATE="$W/state.json"
printf '{"version": 1, "keys": {"mode": "off"}}' >"$FAKE_STATE"
keys() { python3 -I -c 'import json,sys; k=json.load(open(sys.argv[1]))["keys"]; print(" ".join("%s=%s" % (n, k[n]) for n in sorted(k)))' "$FAKE_STATE"; }
fails=0; n=0
step() { # <expected rc> <expected text> <expected keys after | -> <args…>
  local rc want="$1" text="$2" kx="$3" out got; shift 3; n=$((n + 1))
  out="$("$T" "$@" 2>&1)"; rc=$?; got="$(keys)"
  if [ "$rc" != "$want" ] || ! grep -qF -- "$text" <<<"$out" || { [ "$kx" != - ] && [ "$got" != "$kx" ]; }; then
    fails=$((fails + 1)); echo "FAIL $n: $* → rc $rc (want $want), want text '$text', keys '$got' (want '$kx')"; sed 's/^/     /' <<<"$out"
  else echo "ok   $n: $* → rc $rc; $got"; fi
}
export GKOI_UPGRADE_NOW=2026-12-01T03:00:00Z
step 0 "mode:        off"            "mode=off"                                                  status
step 0 "dry run: nothing written"    "mode=off"                                                  on --dry-run
step 0 "done: mode=on"               "mode=on started_at=2026-12-01T03:00:00Z"                   on
export GKOI_UPGRADE_NOW=2026-12-01T04:00:00Z
step 0 "the clock keeps that start"  "message=New avatars mode=on started_at=2026-12-01T03:00:00Z" on --message "New avatars"
step 0 "the clock keeps that start"  "message=New avatars mode=on started_at=2026-12-01T03:00:00Z" on
step 0 "message:     New avatars"    -                                                           status
step 0 "done: mode=on"               "mode=on started_at=2026-12-01T03:00:00Z"                   on --message ""
step 0 "done: mode=off"              "mode=off"                                                  off
step 0 "done: mode=off"              "mode=off"                                                  off
step 0 "done: mode=on"               "message=x mode=on started_at=2026-12-01T04:00:00Z"         on --message x
step 0 "done: mode=off"              "mode=off"                                                  off
# a message left from an earlier stop (written by hand) is dropped by the next `on`
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["keys"]["message"]="old"; json.dump(d,open(p,"w"))' "$FAKE_STATE"
step 0 "done: mode=on"               "mode=on started_at=2026-12-01T04:00:00Z"                   on
# a garbage start time while on is replaced, not kept
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["keys"]["started_at"]="yesterday"; json.dump(d,open(p,"w"))' "$FAKE_STATE"
step 0 "done: mode=on"               "mode=on started_at=2026-12-01T04:00:00Z"                   on
FAKE_RACE=1 step 1 "the write was refused" "mode=on started_at=2026-12-01T04:00:00Z"             off
step 1 "at most 200"                 -                                                           on --message "$(printf 'x%.0s' $(seq 201))"
step 1 "unknown command"         -                                                           bogus
step 1 "--message is for on"         -                                                           off --message x
python3 -I -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["exists"]=False; json.dump(d,open(p,"w"))' "$FAKE_STATE"
step 1 "cannot find the KeyValueStore" -                                                         status
echo "$((n - fails)) of $n steps as expected"
[ "$fails" = 0 ]
