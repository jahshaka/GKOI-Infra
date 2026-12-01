#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of envs/prod2/game/box/roll.sh's ORDER (LABS-GAME-AB-SCOUT-2026-11-30 option A): the new image is pulled
# and the tool's one-time phases run BEFORE the apply that renders / drains, a failed pull stops the roll with no
# drain, a failed packages,ssm falls back to the full phase list. roll.sh runs from a temp copy beside a fake
# game-lib.sh and a fake game-bootstrap.sh that logs every call. Run: tools/tests/game-roll/run.sh   (exit 0 = all ok)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SRC="$D/../../../envs/prod2/game/box"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/box" "$W/bin"
cp "$SRC/roll.sh" "$W/box/roll.sh"
# game-lib.sh stand-in: the real helpers roll.sh uses, the box paths pointed at the temp dir
cat > "$W/box/game-lib.sh" <<EOF
# shellcheck shell=bash
BOX="$W/box"; CFG="$W/config.json"
WARNINGS=0
say()  { printf '%s: %s\n' "\${GKOI_GAME_WHO:-gkoi-game}" "\$*"; }
warn() { printf '%s: WARNING: %s\n' "\${GKOI_GAME_WHO:-gkoi-game}" "\$*" >&2; WARNINGS=\$((WARNINGS + 1)); }
die()  { printf '%s: FAILED: %s\n' "\${GKOI_GAME_WHO:-gkoi-game}" "\$*" >&2; exit 1; }
cfg() { echo "cfg\$1"; }
running_tag() { echo old-tag; }
EOF
# game-bootstrap.sh stand-in: one log line per call (args + the warroom phase override), fails where told
cat > "$W/box/game-bootstrap.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s | WARROOM_PHASES=%s\n' "$*" "${GKOI_GAME_WARROOM_PHASES:-}" >> "$FAKE_LOG"
case "$*" in
  "apply --only image") [ -z "${FAIL_IMAGE:-}" ] || exit 1 ;;
  "apply --only warroom") [ -z "${FAIL_PREP:-}" ] || exit 1 ;;
esac
exit 0
EOF
chmod +x "$W/box/game-bootstrap.sh"
printf '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }; exec /usr/bin/id "$@"\n' > "$W/bin/id"; chmod +x "$W/bin/id"
export FAKE_LOG="$W/calls.log" PATH="$W/bin:$PATH"

fails=0; n=0
check() { # <name> <want rc> <got rc> <want log> <got log>
  n=$((n + 1))
  if [ "$2" != "$3" ] || [ "$4" != "$5" ]; then
    fails=$((fails + 1)); echo "FAIL $n: $1 → rc $3 (want $2)"; echo "     want:"; sed 's/^/       /' <<<"$4"; echo "     got:"; sed 's/^/       /' <<<"$5"
  else echo "ok   $n: $1 → rc $3"; fi
}
roll() { : > "$FAKE_LOG"; "$W/box/roll.sh" "$@" > "$W/out" 2>&1; }

roll; rc=$?
check "a roll: pull + one-time phases first, then the apply with the rest" 0 $rc "apply --only config,tool | WARROOM_PHASES=
apply --only image | WARROOM_PHASES=
apply --only warroom | WARROOM_PHASES=packages,ssm
apply | WARROOM_PHASES=tool,sysctl,firewall,certs
check | WARROOM_PHASES=tool,sysctl,firewall,certs" "$(cat "$FAKE_LOG")"

FAIL_IMAGE=1 roll; rc=$?
check "a failed pull: stopped before the apply (no render, no drain)" 1 $rc "apply --only config,tool | WARROOM_PHASES=
apply --only image | WARROOM_PHASES=" "$(cat "$FAKE_LOG")"
n=$((n + 1)); if grep -q 'roll STOPPED before any drain' "$W/out"; then echo "ok   $n: the failed pull says so"; else fails=$((fails + 1)); echo "FAIL $n: no 'roll STOPPED' line"; cat "$W/out"; fi

FAIL_PREP=1 roll; rc=$?
check "a failed packages,ssm: the apply runs the tool's full phase list" 0 $rc "apply --only config,tool | WARROOM_PHASES=
apply --only image | WARROOM_PHASES=
apply --only warroom | WARROOM_PHASES=packages,ssm
apply | WARROOM_PHASES=
check | WARROOM_PHASES=" "$(cat "$FAKE_LOG")"

roll --dry-run; rc=$?
check "--dry-run: config + tool, then the render dry run only" 0 $rc "apply --only config,tool | WARROOM_PHASES=
apply --only render | WARROOM_PHASES=" "$(cat "$FAKE_LOG")"

roll --help; rc=$?
check "--help: exit 0, nothing run" 0 $rc "" "$(cat "$FAKE_LOG")"
n=$((n + 1)); if grep -q '^  roll.sh \[--dry-run\]' "$W/out" && ! grep -q 'set -euo' "$W/out"; then echo "ok   $n: --help prints the header only"; else fails=$((fails + 1)); echo "FAIL $n: --help output"; cat "$W/out"; fi

[ $fails -eq 0 ] && echo "all $n ok" || echo "$fails of $n FAILED"
[ $fails -eq 0 ]
