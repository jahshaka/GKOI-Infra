#!/usr/bin/env bash
# Offline check of envs/prod2/va-secrets/names.json against the code that looks the secrets up (names.py): every name the
# code uses is in the list, and every name in the list is used. A name dropped from the list schedules a LIVE secret for
# deletion, and no plan says which service still needs it. The cases that must fail run on a throwaway copy. No AWS call, no
# value read. Run: tools/tests/secret-names/run.sh   (exit 0 = all ok)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
export PYTHONDONTWRITEBYTECODE=1
fails=0; n=0
expect() { # <name> <want rc> <got rc> <want text> <got text>
  n=$((n + 1))
  if [ "$2" = "$3" ] && grep -qF -- "$4" <<<"$5"; then echo "ok   $n: $1 → rc $3"
  else fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2), want text '$4'"; printf '%s\n' "$5" | sed 's/^/     /'; fi
}
names() { python3 "$D/names.py" "$1" 2>&1; }
changed() { # <jq filter on names.json> → the check's output on a copy with that change
  mkdir -p "$W/envs/prod2"
  cp -r "$REPO/envs/prod2/"{va-secrets,va-compute,va-stats,va-edge-alb,media,game} "$W/envs/prod2/"
  jq "$1" "$REPO/envs/prod2/va-secrets/names.json" > "$W/envs/prod2/va-secrets/names.json" || return 9
  names "$W"
}

out="$(names "$REPO")"; expect "names.json is exactly what the code looks up" 0 $? " 0 difference(s) with the code" "$out"
out="$(changed '.groups.stats -= ["gkoi/prod2/stats/FORWARD_KEY"]')"
expect "a name dropped from names.json is refused, and named" 1 $? "gkoi/prod2/stats/FORWARD_KEY" "$out"
out="$(changed '.groups.engine -= ["gkoi/prod2/engine/RELAY_SHARED_SECRET"]')"
expect "a dropped name that another product's stack uses: that stack is named too" 1 $? "media/variables.tf looks up what names.json does not hold" "$out"
out="$(changed '.groups.cms += ["gkoi/prod2/cms/NOBODY_READS_IT"]')"
expect "a name nothing looks up is refused" 1 $? "gkoi/prod2/cms/NOBODY_READS_IT" "$out"

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
