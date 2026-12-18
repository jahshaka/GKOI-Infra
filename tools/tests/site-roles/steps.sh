#!/usr/bin/env bash
# The site roles' steps loop (GKOIBuilder SPEC-SITE-ROLES-V1; docs/runbooks/SITE-ROLES-PROD-SWITCH.md): for EACH step's
# envs/prod2/site-roles.json content (A1 done, A3, A4, C, D0, D, E) a throwaway copy of this tree gets that file and the
# offline suites run in it — edge-alb and compute read the file (their tests pin the switches and must pass whatever the
# committed step is; one run per stack reads the file itself), observability does not read it (run once).
# Heavy-ish (Docker, ~15 terraform test runs): cores 2–31. Run: tools/tests/site-roles/steps.sh [step …]
# Exit 0 only when every suite of every step passes.
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
IMAGE="${TF_IMAGE:-hashicorp/terraform:1.9.8}"
CACHE="${TF_PLUGIN_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/gkoi/tf-plugin-cache}"
mkdir -p "$CACHE"
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
(cd "$REPO" && git ls-files -co --exclude-standard | tar -cf - -T -) | tar -x -C "$W"

step_json() { # <step> → the file's switches
  case "$1" in
    A1) echo '{"door":false,"api_paths":false,"split":false,"frontend_role":"all","worker":{"min":1,"max":1},"cms_size":{"cpu":1024,"memory":2048}}' ;;
    A3) echo '{"door":true,"api_paths":false,"split":false,"frontend_role":"all","worker":{"min":1,"max":1},"cms_size":{"cpu":1024,"memory":2048}}' ;;
    A4) echo '{"door":true,"api_paths":false,"split":true,"frontend_role":"all","worker":{"min":1,"max":1},"cms_size":{"cpu":1024,"memory":2048}}' ;;
    C)  echo '{"door":true,"api_paths":true,"split":true,"frontend_role":"all","worker":{"min":1,"max":1},"cms_size":{"cpu":1024,"memory":2048}}' ;;
    D0) echo '{"door":true,"api_paths":true,"split":true,"frontend_role":"all","worker":{"min":2,"max":2},"cms_size":{"cpu":1024,"memory":2048}}' ;;
    D)  echo '{"door":true,"api_paths":true,"split":true,"frontend_role":"frontend","worker":{"min":2,"max":2},"cms_size":{"cpu":2048,"memory":4096}}' ;;
    E)  echo '{"door":false,"api_paths":true,"split":true,"frontend_role":"frontend","worker":{"min":1,"max":1},"cms_size":{"cpu":2048,"memory":4096}}' ;;
    *) return 1 ;;
  esac
}
suite() { # <stack> → "<summary line>", rc of terraform test
  mkdir -p "$W/.tfdata/$1"
  docker run --rm --cpuset-cpus=2-31 --user "$(id -u):$(id -g)" --entrypoint sh \
    -e TF_DATA_DIR="/w/.tfdata/$1" -e TF_PLUGIN_CACHE_DIR=/cache -e HOME=/w/.tfdata \
    -v "$W":/w -v "$CACHE":/cache -w "/w/envs/prod2/$1" "$IMAGE" \
    -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test' > "$W/.log" 2>&1
  local rc=$?
  sed 's/\x1b\[[0-9;]*m//g' "$W/.log" | grep -E '^(Success|Failure)!' | tail -1
  [ $rc = 0 ] || sed 's/\x1b\[[0-9;]*m//g' "$W/.log" | grep -E '^\s+run ".*(fail|error)|Error:' | head -8 | sed 's/^/      /'
  return $rc
}

[ $# -gt 0 ] || set -- A1 A3 A4 C D0 D E
fails=0
for st in "$@"; do
  step_json "$st" | jq -S --arg s "$st" '{_comment: ("steps.sh: step " + $s)} + .' > "$W/envs/prod2/site-roles.json" || { echo "unknown step $st"; exit 2; }
  for stack in edge-alb compute; do
    out="$(suite "$stack")"; rc=$?
    printf '%-3s %-9s rc=%s %s\n' "$st" "$stack" "$rc" "$out"
    [ $rc = 0 ] || fails=$((fails + 1))
  done
done
out="$(suite observability)"; rc=$?
printf '%-3s %-9s rc=%s %s\n' "-" observability "$rc" "$out"
[ $rc = 0 ] || fails=$((fails + 1))
echo "steps loop: $fails failing suite(s)"
[ "$fails" = 0 ]
