#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329  # checks are eval'd strings; the stubs + the sourced code's globals are used indirectly
# Offline test of the media box's network-burst smoothing (operator ruling 2026-12-07; envs/prod2/media/box,
# media-bootstrap.sh phase sysctl): the sysctl file carries fq + BBR, the primary NIC is re-rooted onto fq per queue
# (idempotent, only while idle or at boot, hex queue minors), the optional per-flow fq maxrate (config
# .fq_flow_maxrate_mbit: root fq, a CHANGE needs no idle, its boot unit written / removed) and `check`'s pacing line.
# The real media-lib.sh + media-bootstrap.sh are SOURCED from a temp copy; tc, sysctl, systemctl and the agent's idle
# answer are shell stubs (no root, no network, no AWS). Run: tools/tests/media-pacing/run.sh   (exit 0 = all ok)
set -u
unset -f grep 2>/dev/null || true # a login profile may wrap grep in a function; the checks want the real one
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; SRC="$D/../../../envs/prod2/media/box"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
mkdir -p "$W/box"
cp "$SRC/media-lib.sh" "$SRC/media-bootstrap.sh" "$W/box/"

fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $1"; [ -f "$W/out" ] && sed 's/^/       /' "$W/out"; }
expect() { if eval "$2"; then ok "$1"; else bad "$1"; fi; } # <name> <shell condition>

# A fresh fake box. $1 = the NIC's qdisc tree as `tc qdisc show` prints it ("fq_codel4" = Ubuntu's default mq + 4
# fq_codel queues), $2 = the config's fq_flow_maxrate_mbit ("" = key absent), $3 = TX queues (default 4)
newbox() {
  local tree="$1" rate="$2" q="${3:-4}" i
  B="$W/box-$RANDOM$RANDOM"; mkdir -p "$B"
  : > "$B/calls"; echo "$q" > "$B/queues"
  if [ -n "$rate" ]; then jq -n --argjson r "$rate" '{v: 1, key: "euc1", fq_flow_maxrate_mbit: $r}' > "$B/config.json"
  else jq -n '{v: 1, key: "euc1"}' > "$B/config.json"; fi
  case "$tree" in
    fq_codel4) { echo "qdisc mq 0: root"; for ((i = 1; i <= q; i++)); do echo "qdisc fq_codel 0: parent :$(printf '%x' "$i") limit 10240p flows 1024"; done; } > "$B/qdisc" ;;
    *) printf '%s\n' "$tree" > "$B/qdisc" ;;
  esac
}

# Runs "$@" with the bootstrap's functions loaded and every outside call stubbed. Output → $W/out.
onbox() {
  (
    # shellcheck source=/dev/null
    . "$W/box/media-bootstrap.sh"
    set +e
    CFG="$B/config.json"; STATE="$B/state"; TOOL=/opt/gkoi-media; PACING_UNIT="$B/gkoi-media-pacing.service"
    COMPOSE_FILE="$B/none.yml"
    primary_if() { echo "${NIF-ens5}"; }
    tx_queues() { cat "$B/queues"; }
    box_idle() { [ -z "${BUSY:-}" ]; }
    install_if_changed() { if [ -e "$2" ] && cmp -s "$1" "$2"; then return 1; fi; cp "$1" "$2"; } # no chown root
    systemctl() { echo "systemctl $*" >> "$B/calls"; case "$1" in is-enabled) [ -e "$B/enabled" ]; return ;; enable) touch "$B/enabled" ;; disable) rm -f "$B/enabled" ;; esac; return 0; }
    sysctl() { [ "$1" = -n ] || return 0; case "$2" in net.ipv4.tcp_congestion_control) echo "${CC:-bbr}" ;; net.core.default_qdisc) echo fq ;; esac; }
    tc() { # the qdisc tree of one NIC in $B/qdisc (mq 1: children are re-created as the kernel does: default fq_codel)
      echo "tc $*" >> "$B/calls"
      [ "$1 $2" = "qdisc show" ] && { cat "$B/qdisc"; return 0; }
      local verb="$2" where="$5" i q
      case "$verb $where ${6:-} ${7:-} ${8:-}" in
        "replace root handle 1: mq")
          grep -q '^qdisc mq 1: root' "$B/qdisc" && return 0
          q="$(cat "$B/queues")"
          { echo "qdisc mq 1: root"; for ((i = 1; i <= q; i++)); do echo "qdisc fq_codel 0: parent 1:$(printf '%x' "$i") limit 10240p"; done; } > "$B/qdisc" ;;
        "replace parent "*" fq ")
          grep -q "^qdisc mq 1: root" "$B/qdisc" || return 2
          grep -q " parent $6 " "$B/qdisc" || return 2
          sed -i "s/^qdisc [a-z_]* [0-9a-f]*: parent $6 .*/qdisc fq 80$RANDOM: parent $6 limit 10000p flow_limit 100p/" "$B/qdisc" ;;
        "replace root fq maxrate "*)
          echo "qdisc fq 8001: root refcnt 5 limit 10000p flow_limit 100p maxrate ${8%mbit}Mbit low_rate_threshold 550Kbit" > "$B/qdisc" ;;
        "change root fq maxrate "*)
          grep -q '^qdisc fq [0-9a-f]*: root' "$B/qdisc" || return 2
          sed -i "s/ maxrate [^ ]*/ maxrate ${8%mbit}Mbit/" "$B/qdisc" ;;
        *) return 1 ;;
      esac
    }
    "$@"
  ) > "$W/out" 2>&1
}
writes() { grep -cE '^tc qdisc (replace|change)' "$B/calls"; } # how many qdisc changes the run made

# ---- the sysctl file ---------------------------------------------------------------------------------------------
newbox fq_codel4 ""
onbox sysctl_render; rc=$?
expect "sysctl file: default qdisc fq + TCP BBR" '[ $rc = 0 ] && grep -qx "net.core.default_qdisc = fq" $W/out && grep -qx "net.ipv4.tcp_congestion_control = bbr" $W/out'
expect "sysctl file: the earlier tuning is unchanged (conntrack, UDP ceilings at the default 4 MiB)" 'grep -qx "net.netfilter.nf_conntrack_max = 1048576" $W/out && grep -qx "net.core.rmem_max = 4194304" $W/out && grep -qx "net.core.wmem_max = 4194304" $W/out'
expect "sysctl file: no instance-wide shaping (no maxrate / tbf / htb setting)" '! grep -v "^#" $W/out | grep -qiE "maxrate|tbf|htb"'
MODLINE='printf '\''%s\n'\'' nf_conntrack "${PACING_MODULES[@]}" > /etc/modules-load.d/gkoi-media.conf'
expect "modules loaded now and at boot: tcp_bbr + sch_fq" 'grep -qx "PACING_MODULES=(tcp_bbr sch_fq)" $W/box/media-bootstrap.sh && grep -qF -- "$MODLINE" $W/box/media-bootstrap.sh'

# ---- fq per queue (the default: no maxrate) ----------------------------------------------------------------------
newbox fq_codel4 ""
onbox pacing_apply; rc=$?
expect "fresh idle box: mq 1: root + fq on each of the 4 queues" '[ $rc = 0 ] && [ "$(grep -c "^qdisc fq " $B/qdisc)" = 4 ] && grep -q "^qdisc mq 1: root" $B/qdisc && ! grep -q fq_codel $B/qdisc && grep -q "pacing: ens5 now fq-leaves" $W/out'
expect "fresh idle box: no maxrate, no boot unit" '! grep -q maxrate $B/calls && [ ! -e $B/gkoi-media-pacing.service ]'
onbox pacing_apply; rc=$?
expect "re-run: nothing changes (idempotent)" '[ $rc = 0 ] && [ "$(writes)" = 5 ] && grep -q "pacing: ens5 fq, cc bbr" $W/out'

newbox fq_codel4 "" 12
onbox pacing_apply; rc=$?
expect "12 queues: tc minors are hex (1:a 1:b 1:c), all 12 on fq" '[ $rc = 0 ] && grep -q "parent 1:a fq" $B/calls && grep -q "parent 1:c fq" $B/calls && ! grep -q "parent 1:10 " $B/calls && [ "$(grep -c "^qdisc fq " $B/qdisc)" = 12 ]'

newbox fq_codel4 ""
BUSY=1 onbox pacing_apply; rc=$?
expect "busy box: the qdisc is NOT touched (a warning), the run goes on" '[ $rc = 0 ] && [ "$(writes)" = 0 ] && grep -q "box is busy" $W/out && grep -q fq_codel $B/qdisc'
BUSY=1 GKOI_MEDIA_PACING_AT_BOOT=1 onbox pacing_apply; rc=$?
expect "at boot (the pacing unit) the busy answer is ignored: fq applied" '[ $rc = 0 ] && [ "$(grep -c "^qdisc fq " $B/qdisc)" = 4 ]'

newbox fq_codel4 ""
NIF="" onbox pacing_apply; rc=$?
expect "no default-route interface: a warning, nothing done" '[ $rc = 0 ] && [ "$(writes)" = 0 ] && grep -q "no primary network interface" $W/out'

# ---- the optional per-flow maxrate (config .fq_flow_maxrate_mbit) -------------------------------------------------
newbox fq_codel4 300
onbox pacing_apply; rc=$?
expect "maxrate 300, idle: ONE fq root with maxrate 300mbit" '[ $rc = 0 ] && grep -q "tc qdisc replace dev ens5 root fq maxrate 300mbit" $B/calls && [ "$(wc -l < $B/qdisc)" = 1 ] && grep -q "now fq-root 300Mbit" $W/out'
expect "maxrate 300: the boot unit re-runs phase sysctl at boot, enabled" 'grep -qx "ExecStart=/opt/gkoi-media/media-bootstrap.sh apply --only sysctl" $B/gkoi-media-pacing.service && grep -qx "Environment=GKOI_MEDIA_PACING_AT_BOOT=1" $B/gkoi-media-pacing.service && [ -e $B/enabled ]'
jq '.fq_flow_maxrate_mbit = 200' "$B/config.json" > "$B/c" && mv "$B/c" "$B/config.json"; : > "$B/calls"
BUSY=1 onbox pacing_apply; rc=$?
expect "maxrate 300 → 200 on a BUSY box: a tc CHANGE (nothing dropped), no replace" '[ $rc = 0 ] && grep -q "tc qdisc change dev ens5 root fq maxrate 200mbit" $B/calls && ! grep -q "qdisc replace" $B/calls && grep -q "maxrate 200Mbit" $B/qdisc'
jq 'del(.fq_flow_maxrate_mbit)' "$B/config.json" > "$B/c" && mv "$B/c" "$B/config.json"; : > "$B/calls"
onbox pacing_apply; rc=$?
expect "maxrate removed (idle): the unit is disabled + deleted, the NIC back to fq per queue" '[ $rc = 0 ] && [ ! -e $B/gkoi-media-pacing.service ] && [ ! -e $B/enabled ] && ! grep -q maxrate $B/qdisc && [ "$(grep -c "^qdisc fq " $B/qdisc)" = 4 ]'

newbox fq_codel4 '"300mbit"'
onbox pacing_apply; rc=$?
expect "a maxrate that is not a whole number is refused" '[ $rc != 0 ] && grep -q "fq_flow_maxrate_mbit .300mbit. is not a whole number" $W/out && [ "$(writes)" = 0 ]'

# ---- pacing_state + check ----------------------------------------------------------------------------------------
newbox "qdisc pfifo_fast 0: root refcnt 2 bands 3" ""
onbox pacing_state ens5
expect "state: pfifo_fast root = other" '[ "$(cat $W/out)" = other ]'
newbox "qdisc mq 0: root
qdisc fq 0: parent :2 limit 10000p
qdisc fq_codel 0: parent :1 limit 10240p" ""
onbox pacing_state ens5
expect "state: mq with one queue still fq_codel = other" '[ "$(cat $W/out)" = other ]'
newbox "qdisc mq 0: root
qdisc fq 0: parent :2 limit 10000p
qdisc fq 0: parent :1 limit 10000p" ""
onbox pacing_state ens5
expect "state: mq 0: with fq on every queue (what a BOOT gives) = fq-leaves" '[ "$(cat $W/out)" = fq-leaves ]'

newbox fq_codel4 ""
onbox pacing_check; rc=$?
expect "check: fq_codel on the NIC = not ok" '[ $rc = 1 ] && grep -q "pacing: ens5 other, default_qdisc fq, cc bbr, maxrate off" $W/out'
onbox pacing_apply; onbox pacing_check; rc=$?
expect "check after apply: ok" '[ $rc = 0 ] && grep -q "pacing: ens5 fq-leaves" $W/out'
CC=cubic onbox pacing_check; rc=$?
expect "check: cubic = not ok" '[ $rc = 1 ] && grep -q "cc cubic" $W/out'

echo "$n checks, $fails failed"
[ "$fails" -eq 0 ]
