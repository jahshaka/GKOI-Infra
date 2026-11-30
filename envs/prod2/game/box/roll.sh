#!/bin/bash
# roll.sh — roll a GKOI prod2 game box to what its SSM config now names, IN PLACE, over SSM (no new instance).
#
#   roll.sh [--dry-run] [-h|--help]
#
# A War Room release = tools/gkoi-release warroom-game <tag> → commit envs/prod2/releases/warroom-game.json → apply the
# game stack (it rewrites /gkoi/prod2/game/<key>/config: the image digest + tag, the tool zip) → run this on the box.
# Refresh the bundle FIRST, in the same command: a running bash keeps reading the roll.sh it started with, so without
# it the first roll after a bundle change still runs the box's OLD roll.sh:
#
#   aws ssm send-command --region <r> --document-name AWS-RunShellScript \
#     --targets Key=tag:aws:autoscaling:groupName,Values=gkoi-prod2-game-<key> \
#     --parameters 'commands=["/opt/gkoi-game/game-bootstrap.sh apply --only config,tool && /opt/gkoi-game/roll.sh"]' \
#     --timeout-seconds 9000
#
# The same for a NAME switch (serve_live_names flipped) and a rotated secret. The order (the old server keeps serving
# until step 3):
#   1. game-bootstrap.sh apply --only config,tool: the new config + bundle + tool (sha256-checked);
#   2. while the old server still serves: the NEW image pulled from ECR and its labels checked (phase image), and the
#      tool's one-time phases packages,ssm (apt only for a missing package, the certbot / SSM agent checks). A failed
#      pull stops the roll HERE — nothing was drained, the old server runs on untouched;
#   3. game-bootstrap.sh apply (every phase is idempotent): the env file + matchd.json re-rendered — a change on a
#      running stack DRAINS it first (`warroom-game.sh drain`: new matches refused, live ones finish, up to
#      WARROOM_DRAIN_TIMEOUT = 7500 s); the tool's phases tool,sysctl,firewall,certs only (step 2 did the rest; a new
#      cert lineage when the names changed, the stale one deleted); the image already on the box; then the tool's own
#      `deploy <tag>` (drain → the version fields → up → /v1/version + the gateway checked) or `up`;
#   4. game-bootstrap.sh check.
# If step 2's packages,ssm fails it is only warned about: step 3 then runs the tool's full phase list (as before).
# A failed roll leaves the stack as the tool left it: `warroom-game.sh status`, and `rollback` (the previous tag's
# image stays on the box).
# --dry-run: the config + tool refresh only, then what the render would change and which tag would be deployed.
set -euo pipefail
export HOME="${HOME:-/root}"; cd /
GKOI_GAME_WHO=roll
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=game-lib.sh
. "$HERE/game-lib.sh"

usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"; }
dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) dry=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "usage: roll.sh [--dry-run] [-h|--help]" >&2; exit 2 ;;
  esac
done
[ "$(id -u)" -eq 0 ] || die "run as root (SSM runs as root)"

say "== roll $(date -u +%FT%TZ): refreshing the config, the bundle and the tool"
"$BOX/game-bootstrap.sh" apply --only config,tool
if [ $dry -eq 1 ]; then
  GKOI_GAME_DRY=1 "$BOX/game-bootstrap.sh" apply --only render
  say "dry run: running '$(running_tag)', the config names $(cfg .image.tag) (${CFG}), serving $(cfg .matchd_host) + $(cfg .gateway_host)"
  exit 0
fi

say "== roll: the new image + the one-time phases while '$(running_tag)' still serves"
"$BOX/game-bootstrap.sh" apply --only image || die "the image $(cfg .image.tag) is not on the box — roll STOPPED before any drain ('$(running_tag)' still serves)"
if GKOI_GAME_WARROOM_PHASES=packages,ssm "$BOX/game-bootstrap.sh" apply --only warroom; then
  export GKOI_GAME_WARROOM_PHASES=tool,sysctl,firewall,certs
else
  warn "the tool's packages,ssm failed before the render — the apply below runs its full phase list"
fi

"$BOX/game-bootstrap.sh" apply
"$BOX/game-bootstrap.sh" check || die "rolled, but the check is not clean (above)"
say "== rolled: $(cfg .image.tag) serving $(cfg .matchd_host) + $(cfg .gateway_host)"
