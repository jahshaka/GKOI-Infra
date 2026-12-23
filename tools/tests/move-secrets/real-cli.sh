#!/usr/bin/env bash
# The copy task's script under the REAL AWS CLI, in the image the task uses (amazon/aws-cli:2.22.35 = gkoi/ci-aws-cli),
# against a small Secrets Manager stand-in on 127.0.0.1: proves the byte-exact method, which fake-aws only imitates
# (the CLI's own JSON, encoding, file:// and error text). No AWS call: the endpoint is local, the keys are made up.
# Needs Docker; about 2.5 minutes (one CLI start per call), so run.sh does not call it.
# Run: tools/tests/move-secrets/real-cli.sh   (exit 0 = as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
IMAGE="${AWS_CLI_IMAGE:-amazon/aws-cli:2.22.35}"
W="$(mktemp -d)"; SERVER=""
trap '[ -z "$SERVER" ] || kill "$SERVER"; rm -rf "$W"' EXIT
export FAKE_STATE="$W/state.json"
python3 -I "$D/fixture.py" init "$FAKE_STATE" "$REPO" /nowhere
python3 -I "$D/fake-endpoint.py" "$FAKE_STATE" "$W/port" 2>"$W/server.log" & SERVER=$!
for _ in $(seq 50); do [ -s "$W/port" ] && break; sleep 0.1; done
[ -s "$W/port" ] || { echo "FAIL: the stand-in did not start"; cat "$W/server.log"; exit 1; }

fails=0
task() { # <mode> <group> <expected rc>
  local rows rc leaked
  rows="$(jq -r --arg g "$2" '. as $d | .groups[$g] as $n | [($n[] | if $d.built[.] then "built|\(.)|\($d.built[.])"
      elif IN($d.may_be_empty[]) then "optional|\(.)|\(.)" else "copy|\(.)|\(.)" end),
    ($d.temporary | to_entries[] | select(.value as $s | $n | index($s)) | "copy|\(.key)|\(.value)")] | join(" ")' "$REPO/envs/prod2/va-secrets/names.json")"
  timeout 300 docker run --rm --network host --cpuset-cpus=2-19 --entrypoint /bin/sh \
    -e AWS_ACCESS_KEY_ID=fake -e AWS_SECRET_ACCESS_KEY=fake -e AWS_ENDPOINT_URL="http://127.0.0.1:$(cat "$W/port")" \
    -e TARGET_REGION=us-east-1 -e CONTROL_HOME=usw2 -e MODE="$1" -e ROWS="$rows" \
    "$IMAGE" -c "$(cat "$REPO/envs/prod2/va-secrets/scripts/copy-secrets.sh")" >"$W/out" 2>&1
  rc=$?
  leaked="$(python3 -I "$D/fixture.py" leaks "$FAKE_STATE" "$W/out")"
  if [ "$rc" = "$3" ] && [ "$leaked" = 0 ]; then echo "ok   $1 $2 → rc $rc; $(tail -n 1 "$W/out")"
  else fails=$((fails + 1)); echo "FAIL $1 $2 → rc $rc (want $3), values shown: $leaked"; [ "$leaked" != 0 ] || cat "$W/out"; fi
}
task check game 1
for g in cms engine fm stats edge-media game; do task copy "$g" 0; done
task check cms 0
facts="$(python3 -I "$D/fixture.py" facts "$FAKE_STATE")"
[ "$facts" = "wrong=0 puts=45 puts_elsewhere=0 aws_calls=yes" ] || { fails=$((fails + 1)); echo "FAIL: the store after the copy: $facts"; }
echo "real CLI: $facts; $fails failure(s)"; [ "$fails" = 0 ]
