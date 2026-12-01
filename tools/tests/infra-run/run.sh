#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of gkoi-infra-run's one-run-at-a-time lock (PROD-118 lessons 10 + 14) against fake-aws: --busy answers
# from the lock file (not pgrep), a second run is refused while the lock is held and uploads nothing, a run holds the
# lock while it goes and lets it go at the end. No AWS call. Run: tools/tests/infra-run/run.sh   (exit 0 = all ok)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; T="$D/../../gkoi-infra-run"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_LOG="$W/calls.log" FAKE_TOOL="$T" GKOI_INFRA_RUN_LOCK="$W/lock/run.lock" TMPDIR="$W"
: > "$FAKE_LOG"
fails=0; n=0
expect() { # <name> <want rc> <got rc> [<want text> <got text>]
  n=$((n + 1))
  if [ "$2" != "$3" ] || { [ $# -ge 5 ] && ! grep -qF -- "$4" <<<"$5"; }; then
    fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2)${4:+, want text '$4'}"; [ $# -lt 5 ] || sed 's/^/     /' <<<"$5"
  else echo "ok   $n: $1 → rc $3"; fi
}

out="$("$T" --busy 2>&1)"; expect "--busy, nothing running" 1 $? "free" "$out"

# this shell holds the lock (as a run in progress would). Lesson 10: the old pgrep check matched its own `bash -c`;
# --busy reads only the lock, so a shell whose text names gkoi-infra-run changes nothing.
mkdir -p "$W/lock"
exec 8>>"$GKOI_INFRA_RUN_LOCK"; flock -n 8 || { echo "FAIL: cannot take the test lock"; exit 1; }
echo "pid $$: a test holder" > "$GKOI_INFRA_RUN_LOCK"
out="$(bash -c ': gkoi-infra-run; "$0" --busy' "$T" 2>&1)"; expect "--busy while held (from a bash -c naming the tool)" 0 $? "busy: pid" "$out"
out="$("$T" network plan 2>&1)"; expect "a second run while held" 1 $? "another gkoi-infra-run holds" "$out"
up="$(grep -c '^s3 cp' "$FAKE_LOG")"; expect "nothing uploaded by the refused run" 0 "$up"
out="$("$T" network plan --dry-run 2>&1)"; expect "--dry-run needs no lock" 0 $? "DRY RUN" "$out"
flock -u 8; exec 8>&-

out="$("$T" network plan 2>&1)"; expect "a run when free" 0 $? "SUCCEEDED" "$out"
up="$(grep -c '^s3 cp' "$FAKE_LOG")"; expect "the run uploaded once" 1 "$up"
during="$(sed -n 's/^busy-during-run //p' "$FAKE_LOG")"; expect "--busy answered busy during the run" 0 "$during"
out="$("$T" --busy 2>&1)"; expect "--busy after the run" 1 $? "free" "$out"

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
