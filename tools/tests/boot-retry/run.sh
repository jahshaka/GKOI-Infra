#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329  # checks are eval'd strings; the stubs + the sourced code's globals are used indirectly
# Offline test of the boxes' first-boot robustness (2026-12-12: Singapore's / Oregon's first boots died on a mirror 503
# and a connection reset and waited for a re-run by hand).
#   part 1 (anywhere, no root): media-lib.sh's and game-lib.sh's retry / fetch / apt_install / ecr_login — a step that
#          fails twice then succeeds passes; one that always fails gives up after RETRY_ATTEMPTS with ONE clear FAILED
#          line; the log carries the label, never the command line; the ECR token never reaches the log.
#   part 2 (ONLY as root inside a throwaway container — it writes /var/log, /etc/apt, /opt; GKOI_BOOT_TEST_CONTAINER=1):
#          the rendered media + game user-data with python3 / sleep stubbed: a bootstrap failing twice is re-run and
#          passes on run 3; one that always fails gives up after 6 runs, sends BootstrapFailed and marks the box
#          Unhealthy — or, holding a certificate, sends the metric and does NOT mark it.
#   docker run --rm -e GKOI_BOOT_TEST_CONTAINER=1 -v "$PWD":/src:ro -w /src ubuntu:24.04 bash tools/tests/boot-retry/run.sh
# Run: tools/tests/boot-retry/run.sh   (exit 0 = all ok)
set -u
unset -f grep 2>/dev/null || true
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; ROOT="$D/../../.."
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $1"; [ -f "$W/out" ] && sed 's/^/       /' "$W/out"; }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; } # <name> <shell condition>

# ---- part 1: the helpers ------------------------------------------------------------------------------------------
lib_case() { # LIB → runs the helper cases against that library (sourced in a subshell each)
  local lib="$1" who
  case "$lib" in *media*) who=media ;; *) who=game ;; esac
  run() { # BODY → $W/out (stdout+stderr), $W/rc
    # shellcheck source=/dev/null
    ( GKOI_RETRY_DELAY=0; . "$lib"; set +e; APT_NET_CONF="$W/apt.conf"; eval "$1" ) > "$W/out" 2>&1
    echo $? > "$W/rc"
  }
  : > "$W/count"
  run 'flaky() { local c; c=$(( $(cat "$W/count") + 1 )); echo $c > "$W/count"; [ $c -gt 2 ]; }; retry "flaky step" flaky'
  expect "$who: fails twice then succeeds → 0" '[ "$(cat "$W/rc")" = 0 ] && [ "$(cat "$W/count")" = 3 ]'
  expect "$who: two retry warnings, no FAILED line" '[ "$(grep -c "WARNING: flaky step failed (attempt [12]/5" "$W/out")" = 2 ] && ! grep -q FAILED "$W/out"'
  run 'always() { return 7; }; retry "always step" always'
  expect "$who: always failing → 1" '[ "$(cat "$W/rc")" = 1 ]'
  expect "$who: ONE clear FAILED line naming the step, the attempts and the exit" '[ "$(grep -c FAILED "$W/out")" = 1 ] && grep -q "FAILED: always step — gave up after 5 attempts (last exit 7)" "$W/out"'
  run 'retry "read the thing" false s3cr3t-value'
  expect "$who: the log carries the label, never the arguments" '! grep -q s3cr3t "$W/out" && grep -q "read the thing" "$W/out"'
  run 'curl() { echo "curl $*" >> "$W/calls"; }; : > "$W/calls"; fetch https://example.invalid/x.deb "$W/x.deb"'
  expect "$who: fetch = curl with retries on every error + bounded times" 'grep -q -- "--retry 5 --retry-all-errors --retry-delay 5 --connect-timeout 20 --max-time 600 -o $W/x.deb https://example.invalid/x.deb" "$W/calls"'
  : > "$W/count"
  run 'dpkg() { :; }; apt-get() { echo "apt-get $*" >> "$W/calls"; case " $* " in *" install "*) local c; c=$(( $(cat "$W/count") + 1 )); echo $c > "$W/count"; [ $c -gt 1 ] ;; *) return 0 ;; esac; }; : > "$W/calls"; apt_install docker-ce'
  expect "$who: apt update+install retried as ONE step (install 503 once → second run ok)" '[ "$(cat "$W/rc")" = 0 ] && [ "$(grep -c " update " "$W/calls")" = 2 ] && [ "$(grep -c " install " "$W/calls")" = 2 ]'
  expect "$who: apt indexes must all download (--error-on=any) + Acquire::Retries" 'grep -q "update -q --error-on=any" "$W/calls" && grep -q "Acquire::Retries=5" "$W/calls"'
  expect "$who: the box-wide apt retry conf is written" 'grep -q "Acquire::Retries \"5\";" "$W/apt.conf"'
  : > "$W/count"
  run 'aws() { echo TOKEN-SHOULD-NOT-SHOW; }; docker() { cat > /dev/null; local c; c=$(( $(cat "$W/count") + 1 )); echo $c > "$W/count"; [ $c -gt 1 ]; }; ecr_login 1.dkr.ecr.x.amazonaws.com us-west-2'
  expect "$who: ECR login retried with a fresh token, the token never logged" '[ "$(cat "$W/rc")" = 0 ] && ! grep -q TOKEN "$W/out" && grep -q "ECR login to 1.dkr.ecr.x.amazonaws.com failed (attempt 1/5" "$W/out"'
  run 'echo "$AWS_RETRY_MODE $AWS_MAX_ATTEMPTS"'
  expect "$who: the AWS CLI retries in standard mode, 8 attempts" 'grep -qx "standard 8" "$W/out"'
}
lib_case "$ROOT/envs/prod2/media/box/media-lib.sh"
lib_case "$ROOT/envs/prod2/game/box/game-lib.sh"

# ---- part 2: the user-data's re-runs and its give-up (root, throwaway container only) -------------------------------
if [ "${GKOI_BOOT_TEST_CONTAINER:-}" = 1 ] && [ "$(id -u)" = 0 ]; then
  S="$W/stub"; mkdir -p "$S"
  # python3: `import boto3` ok; the bundle fetch writes a fake bootstrap that fails $FAILS times; the give-up calls are
  # recorded; the slots check answers "no slots".
  cat > "$S/python3" <<'EOF'
#!/bin/bash
if [ "$1" = -c ]; then case "$2" in *"import boto3"*) exit 0 ;; *) exit 1 ;; esac; fi
body="$(cat)"
case "$body" in
  *get_parameter*)
    printf '#!/bin/bash\nc=$(( $(cat %s/count 2>/dev/null || echo 0) + 1 )); echo $c > %s/count\necho "fake bootstrap run $c"\n[ $c -gt %s ]\n' \
      "$T" "$T" "$FAILS" > "$5/$BOOT"; echo "bundle: 1 files" ;;
  *put_metric_data*) echo metric >> "$T/calls" ;;
  *set_instance_health*) echo unhealthy >> "$T/calls" ;;
esac
exit 0
EOF
  printf '#!/bin/bash\necho "sleep $1" >> "$T/calls"\n' > "$S/sleep"
  chmod 0755 "$S/python3" "$S/sleep"
  ud_case() { # KIND FAILS CERT(0|1) → $W/rc, $T/{calls,count}, the box log in $W/out
    local kind="$1" tpl log
    export T; T="$(mktemp -d)"; export FAILS="$2" BOOT="$kind-bootstrap.sh"
    tpl="$ROOT/envs/prod2/$kind/box/user-data.sh.tftpl"; log="/var/log/gkoi-$kind-bootstrap.log"
    sed -e "s|\${region}|us-west-2|; s|\${config_param}|/gkoi/prod2/$kind/usw2/config|" -e 's|\$\${|${|g' "$tpl" > "$W/ud.sh"
    rm -f "$log"; rm -rf /etc/letsencrypt; : > "$T/calls"
    if [ "$3" = 1 ]; then mkdir -p /etc/letsencrypt/live/x; : > /etc/letsencrypt/live/x/cert.pem; fi
    PATH="$S:$PATH" bash "$W/ud.sh"; echo $? > "$W/rc"
    cp "$log" "$W/out"
  }
  for kind in media game; do
    K="$(tr '[:lower:]' '[:upper:]' <<< "$kind")"
    ud_case "$kind" 2 0
    expect "$kind user-data: fails twice → re-run → ok on run 3 (exit 0)" '[ "$(cat "$W/rc")" = 0 ] && grep -q "bootstrap ok (run 3/6)" "$W/out" && [ "$(cat "$T/count")" = 3 ]'
    expect "$kind user-data: backoff 60 s then 120 s; no metric, no health call" '[ "$(grep -c sleep "$T/calls")" = 2 ] && grep -qx "sleep 60" "$T/calls" && grep -qx "sleep 120" "$T/calls" && ! grep -q -e metric -e unhealthy "$T/calls"'
    ud_case "$kind" 99 0
    expect "$kind user-data: always failing → 6 runs, exit 1, ONE loud line" '[ "$(cat "$W/rc")" = 1 ] && [ "$(cat "$T/count")" = 6 ] && [ "$(grep -c "GKOI $K BOOTSTRAP FAILED after 6 runs (gkoi-prod2-$kind-usw2)" "$W/out")" = 1 ]'
    expect "$kind user-data: backoff 60 120 240 480 900" '[ "$(grep sleep "$T/calls" | tr "\n" " ")" = "sleep 60 sleep 120 sleep 240 sleep 480 sleep 900 " ]'
    expect "$kind user-data: no certificate → BootstrapFailed sent + marked Unhealthy" 'grep -qx metric "$T/calls" && grep -qx unhealthy "$T/calls" && grep -q "marked Unhealthy" "$W/out"'
    ud_case "$kind" 99 1
    expect "$kind user-data: holding a certificate → metric, NOT marked Unhealthy" '[ "$(cat "$W/rc")" = 1 ] && grep -qx metric "$T/calls" && ! grep -q unhealthy "$T/calls" && grep -q "NOT replaced" "$W/out"'
  done
else
  echo "skip part 2 (user-data): run as root in a throwaway container with GKOI_BOOT_TEST_CONTAINER=1 (header)"
fi

echo "---- $n checks, $fails failed"
[ "$fails" -eq 0 ]
