#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329  # checks are eval'd strings; the stubs + the sourced code's globals are used indirectly
# Offline test of SPEC-MEDIA-AUTOSCALING-AWS-V1 I3 (envs/prod2/media/box): the warm-aware boot — a box entering the warm
# pool pulls but never starts its containers and completes the launch hook `ready` once; resume (the boot out of the warm
# pool) starts them and completes CONTINUE on `check` 0 / ABANDON on `check` 1; a cold launch completes after its apply;
# a box already in service never completes again; no free address slot while the launch is pending = a wait with
# heartbeats (not a failure); the agent's autoscaling env; and WITHOUT config .autoscale, today's behaviour.
# The real media-lib.sh + media-bootstrap.sh are SOURCED from a temp copy; IMDS, the AWS CLI, docker / compose, systemctl
# and the heavy phases (packages, sysctl, docker, cloudwatch, certs, env) are shell stubs (no network, no AWS, no root).
# Run: tools/tests/media-autoscale/run.sh   (exit 0 = all ok). BOX_SRC=<dir> tests another copy of box/ (seen-failing).
set -u
unset -f grep 2>/dev/null || true # a login profile may wrap grep in a function; the checks want the real one
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SRC="${BOX_SRC:-$D/../../../envs/prod2/media/box}"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/box"
cp "$SRC/media-lib.sh" "$SRC/media-bootstrap.sh" "$W/box/"

fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $1"; [ -f "$W/out" ] && sed 's/^/       /' "$W/out"; }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; } # <name> <shell condition>

# A fresh fake box. $1 = autoscale (1 = config .autoscale present), $2 = slots (2 or 0), $3 = IMDS target-lifecycle-state
newbox() {
  local auto="$1" slots="$2" target="$3"
  B="$W/box-$RANDOM$RANDOM"; mkdir -p "$B/state" "$B/ec2" "$B/etc" "$B/run"
  : > "$B/calls"
  printf '%s\n' "$target" > "$B/target"
  jq -n --argjson n "$slots" --argjson auto "$auto" '{
    v: 1, key: "euc1", region: "eu-central-1", label: "Frankfurt", pool_count: 2,
    stream_host: "stream-euc1.gkoi.com", origin_host: "origin-live-euc1.gkoi.com",
    cert_hosts: ["stream-euc1-p2.gkoi.com", "stream-euc1.gkoi.com"],
    eip_allocation_id: "eipalloc-1", eip_public_ip: "198.51.100.1",
    asg_name: "gkoi-prod2-media-euc1", lifecycle_hook: "drain", drain_max_minutes: 0,
    portal_internal_url: "http://internal:3000", live_origin_base: "https://live.gkoi.com",
    ecr_registry: "127214190346.dkr.ecr.eu-central-1.amazonaws.com",
    images: { "media-agent": "r/gkoi/media-agent@sha256:aa", mediamtx: "r/gkoi/mediamtx@sha256:bb", "media-origin": "r/gkoi/ci-nginx@sha256:cc" }
  } + (if $n > 0 then {
    slots: [range(1; $n + 1) as $k | { slot: $k, allocation_id: "eipalloc-\($k)", public_ip: "198.51.100.\($k)", host: "stream-euc1-\($k).gkoi.com" }]
  } else {} end) + (if $auto == 1 then {
    autoscale: { launch_hook: "ready", asg_name: "gkoi-prod2-media-euc1",
      stream_cost: { tx_mbps: 30, cpu_pct: 0.55, mem_pct: 0.25 },
      hard_stop: { tx_mbps: 4250, cpu_pct: 85, mem_pct: 90 }, clear: { tx_mbps: 4000, cpu_pct: 80, mem_pct: 85 } }
  } else {} end)' > "$B/config.json"
  local i; for ((i = 1; i <= (slots > 0 ? slots : 1); i++)); do echo None > "$B/ec2/eipalloc-$i"; done
  : > "$B/imds_ip"
}

# Runs "$@" in a subshell with the bootstrap's functions loaded and every outside call stubbed. Output → $W/out.
onbox() {
  (
    # shellcheck source=/dev/null
    . "$W/box/media-bootstrap.sh"
    set +e
    CFG="$B/config.json"; STATE="$B/state"; SLOT_FILE="$STATE/slot"; TOOL="$W/box"; ETC="$W/etc"; RUN="$B/run"
    COMPOSE_FILE="$RUN/compose.yml"; RESUME_UNIT="$B/gkoi-media-resume.service"
    WARM_READY="$STATE/warm-ready"; IN_SERVICE_MARK="$STATE/in-service"
    GKOI_MEDIA_EIP_POLL=0; GKOI_MEDIA_SLOT_WAIT=0
    instance_id() { echo i-0new; }
    own_region() { echo eu-central-1; }
    private_ip() { echo 10.20.1.5; }
    public_ip() { cat "$B/imds_ip"; }
    primary_if() { echo ens5; }
    imds() { case "$1" in meta-data/autoscaling/target-lifecycle-state) cat "$B/target" ;; *) return 1 ;; esac; }
    need_root() { :; }
    install_if_changed() { if [ -e "$2" ] && cmp -s "$1" "$2"; then return 1; fi; mkdir -p "$(dirname "$2")"; cp "$1" "$2"; }
    for p in packages config sysctl docker cloudwatch certs env lifecycle; do eval "phase_$p() { echo \"phase $p\" >> \"\$B/calls\"; }"; done
    # FLIP_IN_SERVICE=1: the ASG takes the box out of the pool while it is still initialising (after its compose phase)
    if [ -n "${FLIP_IN_SERVICE:-}" ]; then phase_lifecycle() { echo "phase lifecycle" >> "$B/calls"; echo InService > "$B/target"; }; fi
    do_check() { echo "check" >> "$B/calls"; exit "${CHECK_RC:-0}"; }
    systemctl() { echo "systemctl $*" >> "$B/calls"; [ "$1" != is-enabled ]; } # nothing is enabled yet
    box_idle() { return 0; }
    box_report() { echo '{"idle":true}'; }
    container_of() { grep -q "^compose up" "$B/calls" && echo c1; } # a container exists once compose up ran
    compose() { echo "compose $*" >> "$B/calls"; case "$1" in config) echo media-agent ;; esac; return 0; }
    docker() {
      echo "docker $*" >> "$B/calls"
      case "$1" in inspect) echo healthy ;; esac
      return 0
    }
    sleep() { # the slot wait: FREE_AFTER=<n> frees slot 2 at the n-th wait
      echo "sleep $*" >> "$B/calls"
      local c; c=$(grep -c '^sleep' "$B/calls")
      if [ -n "${FREE_AFTER:-}" ] && [ "$c" -ge "$FREE_AFTER" ]; then echo None > "$B/ec2/eipalloc-2"; fi
      return 0
    }
    aws() {
      echo "aws $*" >> "$B/calls"
      case "$1 $2" in
        "ec2 describe-addresses")
          local a; a="$(sed -n 's/.*--allocation-ids \([^ ]*\).*/\1/p' <<< "$*")"; cat "$B/ec2/$a" ;;
        "ec2 associate-address")
          local a; a="$(sed -n 's/.*--allocation-id \([^ ]*\).*/\1/p' <<< "$*")"
          grep -q -- '--allow-reassociation' <<< "$*" || [ "$(cat "$B/ec2/$a")" = None ] || return 254
          instance_id > "$B/ec2/$a"; jq -r --arg a "$a" '(.slots // [])[] | select(.allocation_id == $a) | .public_ip' "$CFG" > "$B/imds_ip"
          [ -s "$B/imds_ip" ] || jq -r .eip_public_ip "$CFG" > "$B/imds_ip" ;;
        "ecr get-login-password") echo token ;;
        "autoscaling complete-lifecycle-action" | "autoscaling record-lifecycle-action-heartbeat") return 0 ;;
        *) return 1 ;;
      esac
    }
    "$@"
  ) > "$W/out" 2>&1
}

completes() { grep -c "^aws autoscaling complete-lifecycle-action .*--lifecycle-hook-name ready --instance-id i-0new --lifecycle-action-result $1" "$B/calls"; }
ups() { grep -c '^compose up' "$B/calls"; }

# ---- warm init (IMDS target Warmed:Stopped) --------------------------------------------------------------------------
newbox 1 2 Warmed:Stopped
onbox run_apply "" launch; rc=$?
expect "warm init: every phase ran, images pulled, NO compose up" '[ $rc = 0 ] && [ "$(grep -c "^phase " $B/calls)" = 8 ] && grep -q "^compose pull" $B/calls && [ "$(ups)" = 0 ] && grep -q "warm box — images pulled, not started" $W/out'
expect "warm init: the box claimed a slot (it keeps it while stopped)" '[ "$(cat $B/state/slot)" = 1 ] && [ "$(cat $B/ec2/eipalloc-1)" = i-0new ]'
expect "warm init: warm-ready written, ONE CONTINUE, no check, not marked in service" '[ -e $B/state/warm-ready ] && [ "$(completes CONTINUE)" = 1 ] && [ "$(completes ABANDON)" = 0 ] && ! grep -q "^check" $B/calls && [ ! -e $B/state/in-service ]'
expect "warm init: the resume unit is written + enabled (phase resume, first)" 'grep -q "^ExecStart=$W/box/media-bootstrap.sh resume$" $B/gkoi-media-resume.service && grep -q "^systemctl enable gkoi-media-resume.service" $B/calls && [ "$(sed -n 1p $W/out | grep -c "== apply")" = 1 ] && [ "$(grep -m1 -- "^media-bootstrap: -- " $W/out)" = "media-bootstrap: -- resume" ]'

# ---- resume (the boot out of the warm pool: target InService, warm-ready) -------------------------------------------
B_WARM="$B"
echo InService > "$B/target"; : > "$B/calls"
onbox do_resume; rc=$?
expect "resume: only config,eip,certs,env,compose,lifecycle; compose up" '[ $rc = 0 ] && [ "$(grep "^phase " $B/calls | tr "\n" " ")" = "phase config phase certs phase env phase lifecycle " ] && [ "$(ups)" = 1 ]'
expect "resume: the slot is still the box's own (no EC2 association)" '! grep -q "associate-address" $B/calls'
expect "resume: check 0 → ONE CONTINUE, in-service written, warm-ready gone" '[ "$(grep -c "^check" $B/calls)" = 1 ] && [ "$(completes CONTINUE)" = 1 ] && [ "$(completes ABANDON)" = 0 ] && [ -e $B/state/in-service ] && [ ! -e $B/state/warm-ready ]'

: > "$B/calls"
onbox do_resume; rc=$?
expect "a later reboot of that box: nothing (no phase, no AWS call)" '[ $rc = 0 ] && [ ! -s $B/calls ] && grep -q "already in service" $W/out'

: > "$B/calls"
onbox run_apply "" launch; rc=$?
expect "a later full apply (roll / by hand): compose up, NO completion, no check" '[ $rc = 0 ] && [ "$(ups)" = 1 ] && [ "$(completes CONTINUE)$(completes ABANDON)" = 00 ] && ! grep -q "^check" $B/calls'

newbox 1 2 Warmed:Stopped; echo 198.51.100.2 > "$B/imds_ip"; echo i-0new > "$B/ec2/eipalloc-2"; : > "$B/state/warm-ready"
echo InService > "$B/target"
CHECK_RC=1 onbox do_resume; rc=$?
expect "resume: check 1 → ONE ABANDON, the run fails, not marked in service" '[ $rc != 0 ] && [ "$(completes ABANDON)" = 1 ] && [ "$(completes CONTINUE)" = 0 ] && [ ! -e $B/state/in-service ] && grep -q "did not pass check" $W/out'

newbox 1 2 InService
onbox do_resume; rc=$?
expect "resume without a finished warm init (stopped mid-init): the FULL apply, then CONTINUE" '[ $rc = 0 ] && [ "$(grep -c "^phase " $B/calls)" = 8 ] && [ "$(ups)" = 1 ] && [ "$(completes CONTINUE)" = 1 ]'

newbox 1 2 Warmed:Stopped
onbox do_resume; rc=$?
expect "resume while the target is still Warmed: nothing" '[ $rc = 0 ] && ! grep -q "^phase\|^compose\|^aws" $B/calls'

# ---- a warm box taken out of the pool mid-init (compose skipped `up` as Warmed, then the target turned InService) ------
newbox 1 2 Warmed:Stopped
FLIP_IN_SERVICE=1 onbox run_apply "" launch; rc=$?
expect "taken mid-init: compose + lifecycle run before check, ONE compose up, CONTINUE (not ABANDON)" '[ $rc = 0 ] && grep -q "taken mid-init" $W/out && [ "$(ups)" = 1 ] && [ "$(grep -c "^phase lifecycle" $B/calls)" = 2 ] && [ "$(grep -c "^check" $B/calls)" = 1 ] && [ "$(completes CONTINUE)" = 1 ] && [ "$(completes ABANDON)" = 0 ] && [ -e $B/state/in-service ] && [ ! -e $B/state/warm-ready ]'

newbox 1 2 InService
onbox run_apply "" launch; rc=$?
expect "a cold launch (stack up) does NOT re-run compose before check" '[ $rc = 0 ] && [ "$(ups)" = 1 ] && ! grep -q "taken mid-init" $W/out'

# ---- a cold launch (target InService at the first boot) --------------------------------------------------------------
newbox 1 2 InService
onbox run_apply "" launch; rc=$?
expect "cold launch: full apply, compose up, check, ONE CONTINUE, in-service" '[ $rc = 0 ] && [ "$(ups)" = 1 ] && [ "$(grep -c "^check" $B/calls)" = 1 ] && [ "$(completes CONTINUE)" = 1 ] && [ -e $B/state/in-service ]'

newbox 1 2 InService
onbox run_apply sysctl; rc=$?
expect "an --only apply (e.g. the pacing unit at boot) never completes the launch hook" '[ $rc = 0 ] && ! grep -q "^check\|lifecycle-action" $B/calls'

# ---- phase eip: no free slot while the launch is pending ------------------------------------------------------------
newbox 1 2 Warmed:Pending; echo i-0a > "$B/ec2/eipalloc-1"; echo i-0b > "$B/ec2/eipalloc-2"
FREE_AFTER=2 onbox phase_eip; rc=$?
expect "warming, no free slot: it WAITS (no die), heartbeats ready, then claims the freed slot" '[ $rc = 0 ] && ! grep -q FAILED $W/out && grep -q "waiting" $W/out && [ "$(grep -c "^aws autoscaling record-lifecycle-action-heartbeat .*--lifecycle-hook-name ready --instance-id i-0new" $B/calls)" = 2 ] && [ "$(cat $B/state/slot)" = 2 ] && [ "$(cat $B/ec2/eipalloc-2)" = i-0new ]'

newbox 1 2 Warmed:Pending; echo i-0a > "$B/ec2/eipalloc-1"; echo i-0b > "$B/ec2/eipalloc-2"
onbox phase_eip; rc=$?
expect "warming, no slot ever: gives up after drain_max_minutes + 30 waits (here 0 + 30)" '[ $rc = 1 ] && grep -q "no free address slot after 30 minutes" $W/out && [ "$(grep -c "record-lifecycle-action-heartbeat" $B/calls)" = 30 ]'

newbox 1 2 InService; echo i-0a > "$B/ec2/eipalloc-1"; echo i-0b > "$B/ec2/eipalloc-2"; : > "$B/state/in-service"
onbox phase_eip; rc=$?
expect "a box already in service with no slot: today's clear failure, no wait" '[ $rc = 1 ] && grep -q "no free address slot (1, 2 all held)" $W/out && ! grep -q "heartbeat\|^sleep" $B/calls'

# ---- the agent's env --------------------------------------------------------------------------------------------------
newbox 1 2 InService; echo 198.51.100.2 > "$B/imds_ip"
onbox compose_render; rc=$?; cp "$W/out" "$W/render-auto"
expect "autoscaled render: MEDIA_BOX_FULL on + the six marks + the three costs + ASG + metrics region + NIC stats" '[ $rc = 0 ] && grep -q "MEDIA_BOX_FULL: \"on\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_CPU_PCT: \"85\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_CLEAR_CPU_PCT: \"80\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_TX_MBPS: \"4250\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_CLEAR_TX_MBPS: \"4000\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_MEM_PCT: \"90\"" $W/render-auto && grep -q "MEDIA_BOX_FULL_CLEAR_MEM_PCT: \"85\"" $W/render-auto && grep -q "MEDIA_STREAM_COST_TX_MBPS: \"30\"" $W/render-auto && grep -q "MEDIA_STREAM_COST_CPU_PCT: \"0.55\"" $W/render-auto && grep -q "MEDIA_STREAM_COST_MEM_PCT: \"0.25\"" $W/render-auto && grep -q "MEDIA_AGENT_ASG_NAME: \"gkoi-prod2-media-euc1\"" $W/render-auto && grep -q "MEDIA_AGENT_METRICS_REGION: \"eu-central-1\"" $W/render-auto && grep -q "MEDIA_AGENT_NET_STATS_DIR: \"/host/sys/class/net/ens5/statistics\"" $W/render-auto'

newbox 0 2 InService; echo 198.51.100.2 > "$B/imds_ip"
onbox compose_render; rc=$?; cp "$W/out" "$W/render-slots"
diff "$W/render-slots" "$W/render-auto" | grep '^[<>]' | sed 's/^\([<>]\) */\1 /' > "$W/out"
expect "the render differs from a slot box's ONLY by FULL on + the eleven autoscaling lines" '[ $rc = 0 ] && grep -q "MEDIA_BOX_FULL: \"dry-run\"" $W/render-slots && [ "$(grep -c "^<" $W/out)" = 1 ] && grep -q "^< MEDIA_BOX_FULL: \"dry-run\"" $W/out && [ "$(grep -c "^>" $W/out)" = 12 ]'

newbox 1 2 InService; echo 198.51.100.2 > "$B/imds_ip"; jq 'del(.autoscale.stream_cost)' "$B/config.json" > "$B/c" && mv "$B/c" "$B/config.json"
onbox compose_render; rc=$?
expect "an autoscale object without stream_cost: the render refuses" '[ $rc != 0 ] && grep -q "autoscale object is not usable" $W/out'

# ---- WITHOUT config .autoscale: today ------------------------------------------------------------------------------------
newbox 0 2 Warmed:Stopped
onbox run_apply "" launch; rc=$?
expect "no autoscale: compose up even if IMDS says Warmed, no check, no lifecycle call, no resume unit, no state file" '[ $rc = 0 ] && [ "$(ups)" = 1 ] && ! grep -q "^check\|lifecycle-action\|resume" $B/calls && [ ! -e $B/gkoi-media-resume.service ] && [ ! -e $B/state/warm-ready ] && [ ! -e $B/state/in-service ]'

newbox 0 2 InService; echo i-0a > "$B/ec2/eipalloc-1"; echo i-0b > "$B/ec2/eipalloc-2"
onbox phase_eip; rc=$?
expect "no autoscale, no free slot: today's clear failure at once (no wait, no heartbeat)" '[ $rc = 1 ] && grep -q "no free address slot (1, 2 all held) — the ASG max must not exceed max_boxes" $W/out && ! grep -q "heartbeat\|^sleep" $B/calls'

newbox 0 0 InService; : > "$B/gkoi-media-resume.service"
onbox phase_resume; rc=$?
expect "no autoscale: a leftover resume unit is disabled + removed" '[ $rc = 0 ] && [ ! -e $B/gkoi-media-resume.service ] && grep -q "^systemctl disable gkoi-media-resume.service" $B/calls'

newbox 0 0 InService
onbox do_resume; rc=$?
expect "no autoscale: resume does nothing" '[ $rc = 0 ] && [ ! -s $B/calls ] && grep -q "not an autoscaled box" $W/out'

echo "$n checks, $fails failed"
[ "$fails" -eq 0 ]
