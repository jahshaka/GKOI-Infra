#!/usr/bin/env bash
# fm-orphans.mjs against the file server's REAL sweep (orphans-proof.mjs), in a worker image of the file server with a
# PostgreSQL container. The image must have the sweep of the PROD pin ba5983cb: 3c5c407 does (the file differs only in
# pruneFsVersions). No such image on the box = the proof is NOT run, and says so.
# It makes and removes its own network and containers, by name, on cores 2-19.
# Run: tools/tests/move-efs/orphans-proof.sh   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SCRIPTS="$(cd "$D/../../../envs/prod2/va-move/scripts" && pwd)"
IMAGE="${FM_WORKER_IMAGE:-fm/worker:3c5c407}" PG="${PG_SERVER_IMAGE:-postgres:16-alpine}"
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then echo "orphans proof NOT run: no image $IMAGE (FM_WORKER_IMAGE=…)"; exit 0; fi
N="gkoi-orphans-proof-$$"
HOST=gkoi-prod2-pg-fm.o.us-west-2.rds.amazonaws.com
# shellcheck disable=SC2329 # run by the trap
cleanup() {
  docker rm -f -v "$N-task" "$N-pg" >/dev/null 2>&1
  docker network rm "$N" >/dev/null 2>&1
}
trap cleanup EXIT
docker network create --internal "$N" >/dev/null || exit 1
docker run -d --name "$N-pg" --cpuset-cpus=2-19 --network "$N" --network-alias "$HOST" -e POSTGRES_PASSWORD=proof -e POSTGRES_DB=filemanager "$PG" >/dev/null || exit 1
for ((i = 0; i < 60; i++)); do # over TCP: the image's first, temporary server listens on the socket only
  if docker exec "$N-pg" pg_isready -q -h 127.0.0.1; then break; fi
  sleep 1
done
[ "$i" -lt 60 ] || { echo "orphans proof: PostgreSQL does not answer" >&2; exit 1; }
timeout 180 docker run --name "$N-task" --cpuset-cpus=2-19 --network "$N" -e DB_HOST="$HOST" -e DB_NAME=filemanager -e DB_PASSWORD=proof \
  -v "$SCRIPTS":/scripts:ro -v "$D/orphans-proof.mjs":/app/orphans-proof.mjs:ro "$IMAGE" node /app/orphans-proof.mjs
rc=$?
echo "orphans proof: exit $rc"
exit "$rc"
