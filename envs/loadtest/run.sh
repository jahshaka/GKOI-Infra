#!/usr/bin/env bash
# envs/loadtest/run.sh — the Q14 capacity ramp against the load-test env (from the operator's box, over SSH).
#
#   run.sh [--steps 5,10,20,30,40] [--readers-per-stream 2] [--reader-steps 50,100,200,400]
#          [--kbps 6000|9000|12000] [--proto rtmps|srt|rtmp] [--pools N] [--record yes|no]
#          [--settle 30] [--hold 120] [--cpu-limit 70] [--no-stop] [--keep-running]
#          [--outputs FILE] [--engine DIR] [--out DIR]
#
# Phase P (publishers): for each step N, publishers are ADDED up to N (1080p60 at --kbps, the clip looped with -c copy;
#   round-robin over the pools), readers are reset to N × --readers-per-stream, then --settle s, then --hold s measured.
# Phase R (readers, after phase P unless it stopped): the publishers stay at the last step; the total HLS readers are
#   set to each --reader-steps value (spread evenly over the paths), measured the same way.
# Each step: the media box's CPU (avg + worst second), memory, network Mb/s + kpps, the five ENA allowance counters'
#   DELTAS, the pools' summed container CPU, ready paths, MediaMTX ERR/WAR lines; the publishers alive; the readers'
#   throughput, segments, errors, stalls, slow segments; the load box's own CPU / network / ENA counters.
# Verdict per step, first match wins: GENERATOR (load box CPU >= 85 % or an ENA counter moved there: the result is about
#   the generator, not the media box) · LIMIT (media CPU avg >= --cpu-limit, or an ENA counter moved) · DEGRADED (a
#   publisher died, fewer ready paths than publishers, fewer readers reporting than set, reader errors / stalls, or
#   reader throughput < 90 % of expected)
#   · ok. A non-ok step ends the ramp (both phases) unless --no-stop.
# Writes to --out (default ~/.cache/gkoi-loadtest/<run id>/): steps.csv, NOTE.md, raw/ (both boxes' per-second
#   samples, the MediaMTX warning lines, the stub hook's counters, publisher logs), known_hosts.
# At the end (or on Ctrl-C) every publisher and reader is stopped and the pools are taken down (--keep-running leaves
#   the pools up). The env itself stays until destroy.sh.
#
# Needs: the env applied (tf.sh apply), the run's SSH key (${GKOI_LOADTEST_KEY:-~/.ssh/gkoi-loadtest}), the engine
#   checkout holding the release commit (envs/prod2/releases/mikaido.json "commit"; default: ../mikaido beside the
#   infra checkout), ssh/scp, jq, openssl, git.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
KEY="${GKOI_LOADTEST_KEY:-$HOME/.ssh/gkoi-loadtest}"
STEPS=5,10,20,30,40 RPS=2 RSTEPS=50,100,200,400 KBPS=6000 PROTO=rtmps POOLS="" RECORD=yes
SETTLE=30 HOLD=120 CPU_LIMIT=70 NOSTOP=0 KEEP=0 OUTPUTS="" ENGINE="" OUT=""
die() { echo "run.sh: $*" >&2; exit 2; }
say() { echo "[$(date -u +%H:%M:%S)] $*" >&2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --steps) STEPS="$2"; shift 2 ;;
    --readers-per-stream) RPS="$2"; shift 2 ;;
    --reader-steps) RSTEPS="$2"; shift 2 ;;
    --kbps) KBPS="$2"; shift 2 ;;
    --proto) PROTO="$2"; shift 2 ;;
    --pools) POOLS="$2"; shift 2 ;;
    --record) RECORD="$2"; shift 2 ;;
    --settle) SETTLE="$2"; shift 2 ;;
    --hold) HOLD="$2"; shift 2 ;;
    --cpu-limit) CPU_LIMIT="$2"; shift 2 ;;
    --no-stop) NOSTOP=1; shift ;;
    --keep-running) KEEP=1; shift ;;
    --outputs) OUTPUTS="$2"; shift 2 ;;
    --engine) ENGINE="$2"; shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    -h|--help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
    *) die "unknown argument $1 (--help)" ;;
  esac
done
csv_ok() { [[ "$1" =~ ^[0-9]+(,[0-9]+)*$ ]] || [ -z "$1" ]; }
csv_ok "$STEPS" && [ -n "$STEPS" ] || die "--steps: a comma list of counts"
csv_ok "$RSTEPS" || die "--reader-steps: a comma list of counts (or empty)"
[[ "$RPS" =~ ^[0-9]+$ ]] || die "--readers-per-stream: a count"
case "$KBPS" in 6000|9000|12000) ;; *) die "--kbps: 6000, 9000 or 12000 (the clips the load box made)" ;; esac
case "$PROTO" in rtmps|srt|rtmp) ;; *) die "--proto: rtmps, srt or rtmp" ;; esac
case "$RECORD" in yes|no) ;; *) die "--record: yes or no" ;; esac
for v in SETTLE HOLD CPU_LIMIT; do [[ "${!v}" =~ ^[0-9]+$ ]] || die "--${v,,}: whole seconds / percent"; done
[ "$HOLD" -ge 30 ] || die "--hold: at least 30 s (the readers report every 5 s)"
for t in ssh scp jq openssl git awk; do command -v "$t" >/dev/null || die "needs $t"; done
[ -f "$KEY" ] || die "no SSH key $KEY (tf.sh makes it before the apply)"

# --- the env ---------------------------------------------------------------------------------------------------------
RUN_ID="lt-$(date -u +%Y%m%dT%H%M%SZ)"
OUT="${OUT:-${XDG_CACHE_HOME:-$HOME/.cache}/gkoi-loadtest/$RUN_ID}"
install -d "$OUT/raw" "$OUT/engine"
if [ -n "$OUTPUTS" ]; then RUNJ="$(cat "$OUTPUTS")"; else RUNJ="$("$HERE/tf.sh" output)"; fi
printf '%s\n' "$RUNJ" > "$OUT/env.json"
j() { printf '%s' "$RUNJ" | jq -er "$1"; }
M="$(j .media_public_ip)" L="$(j .load_public_ip)" MPRIV="$(j .media_private)"
MAXPOOLS="$(j .pool_count)" COMMIT="$(j .engine_commit)" ETAG="$(j .engine_tag)" IMAGE="$(j .mediamtx_image)"
REGION="$(j .region)" MTYPE="$(j .media_type)" LTYPE="$(j .load_type)"
POOLS="${POOLS:-$MAXPOOLS}"
[[ "$POOLS" =~ ^[1-5]$ ]] && [ "$POOLS" -le "$MAXPOOLS" ] || die "--pools: 1-$MAXPOOLS (the SG opens ports for $MAXPOOLS)"
say "run $RUN_ID → $OUT"
say "media $MTYPE $M ($MPRIV) · load $LTYPE $L · $REGION · $POOLS pools · $PROTO $KBPS kb/s · record=$RECORD"

SSH_OPTS=(-i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$OUT/known_hosts" -o LogLevel=ERROR)
# shellcheck disable=SC2029 # the remote command is built here on purpose (numbers + fixed paths only)
on() { local h="$1"; shift; ssh "${SSH_OPTS[@]}" "ubuntu@$h" "$@"; }
push() { local h="$1"; shift; scp -q "${SSH_OPTS[@]}" "$@" "ubuntu@$h:lt-push/"; }

# --- the engine's pool config at the release commit (the SAME files prod's boxes mount) ------------------------------
ENGINE="${ENGINE:-$(dirname "$ROOT")/mikaido}"
git -C "$ENGINE" cat-file -e "$COMMIT^{commit}" 2>/dev/null || die "the engine checkout $ENGINE lacks $COMMIT ($ETAG) — git fetch there, or --engine DIR"
for f in pool.yml pool-entrypoint.sh; do
  git -C "$ENGINE" show "$COMMIT:infra/mediamtx/$f" > "$OUT/engine/$f" || die "cannot read infra/mediamtx/$f at $COMMIT"
done
POOL_SHA="$(sha256sum "$OUT/engine/pool.yml" | cut -c1-16)"

# --- wait for both first boots ---------------------------------------------------------------------------------------
for h in "$M" "$L"; do
  for i in $(seq 1 80); do
    if on "$h" test -f /var/lib/gkoi-loadtest/ready 2>/dev/null; then break; fi
    [ "$i" = 80 ] && die "$h: first boot not finished after 20 min (ssh in: sudo tail /var/log/gkoi-loadtest-boot.log)"
    [ "$i" = 1 ] && say "waiting for $h's first boot…"
    sleep 15
  done
done
say "both boxes ready"

# --- push the box scripts, start the pools + samplers ----------------------------------------------------------------
on "$M" 'mkdir -p lt-push' && push "$M" "$HERE/box/media-box.sh" "$HERE/box/sampler.sh" "$HERE/box/stub-hook.mjs" "$OUT/engine/pool.yml" "$OUT/engine/pool-entrypoint.sh"
on "$M" 'sudo install -d /opt/gkoi-loadtest/engine && cd lt-push && sudo install -m 0755 media-box.sh sampler.sh /opt/gkoi-loadtest/ && sudo install -m 0644 stub-hook.mjs /opt/gkoi-loadtest/ && sudo install -m 0644 pool.yml pool-entrypoint.sh /opt/gkoi-loadtest/engine/'
on "$L" 'mkdir -p lt-push' && push "$L" "$HERE/box/load-box.sh" "$HERE/box/sampler.sh" "$HERE/box/hls-reader.py"
on "$L" 'cd lt-push && sudo install -m 0755 load-box.sh sampler.sh hls-reader.py /opt/gkoi-loadtest/'

READ_SECRET="$(openssl rand -hex 32)"; SRT_PASS="$(openssl rand -hex 16)"   # this run only; never printed
printf '%s\n%s\n' "$READ_SECRET" "$SRT_PASS" | on "$M" "sudo /opt/gkoi-loadtest/media-box.sh start $POOLS $RECORD" >&2
on "$L" 'sudo /opt/gkoi-loadtest/load-box.sh reset' >&2
printf '%s\n%s\n' "$READ_SECRET" "$SRT_PASS" | on "$L" 'sudo /opt/gkoi-loadtest/load-box.sh secret' >&2
unset READ_SECRET SRT_PASS
MTX_VERSION="$(on "$M" 'sudo docker exec lt-pool-0 /usr/local/bin/mediamtx --version' 2>/dev/null | head -1 || echo unknown)"
on "$M" 'sudo /opt/gkoi-loadtest/sampler.sh start' >&2
on "$L" 'sudo /opt/gkoi-loadtest/sampler.sh start' >&2
T_START="$(date +%s)"

cleanup() {
  local ec=$?
  say "stopping the load…"
  on "$L" 'sudo /opt/gkoi-loadtest/load-box.sh stop-all' >&2 || true
  on "$M" 'sudo /opt/gkoi-loadtest/media-box.sh hookstats' > "$OUT/raw/hook-stats.json" 2>/dev/null || true
  on "$M" 'sudo /opt/gkoi-loadtest/sampler.sh stop; sudo cat /var/lib/gkoi-loadtest/samples.csv' > "$OUT/raw/media-samples.csv" 2>/dev/null || true
  on "$L" 'sudo /opt/gkoi-loadtest/sampler.sh stop; sudo cat /var/lib/gkoi-loadtest/samples.csv' > "$OUT/raw/load-samples.csv" 2>/dev/null || true
  on "$M" 'sudo sh -c "cat /var/lib/gkoi-loadtest/mtx-*.log"' > "$OUT/raw/mediamtx-warnings.log" 2>/dev/null || true
  on "$L" 'sudo sh -c "tail -n 5 /var/lib/gkoi-loadtest/pub/*.log"' > "$OUT/raw/publisher-logs.txt" 2>/dev/null || true
  if [ "$KEEP" = 0 ]; then on "$M" 'sudo /opt/gkoi-loadtest/media-box.sh stop' >&2 || true; fi
  say "raw data in $OUT/raw"
  exit "$ec"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# --- one measured step -----------------------------------------------------------------------------------------------
COLS="run_id,phase,step,publishers,readers,proto,kbps,pools,record,hold_s,media_cpu_avg,media_cpu_max,media_softirq_avg,media_steal_avg,media_mem_used_mib_max,media_rx_mbps,media_tx_mbps,media_rx_kpps,media_tx_kpps,media_bw_in_exc,media_bw_out_exc,media_pps_exc,media_conntrack_exc,media_linklocal_exc,media_samples,pools_cpu_pct,hook_cpu_pct,pools_mem_mib,paths_ready,mtx_err,mtx_warn,pubs_alive,pub_log_lines,rd_readers,rd_mbps,rd_expected_mbps,rd_segments,rd_errors,rd_stalls,rd_slow,rd_max_fetch_ms,load_cpu_avg,load_cpu_max,load_softirq_avg,load_steal_avg,load_mem_used_mib_max,load_rx_mbps,load_tx_mbps,load_rx_kpps,load_tx_kpps,load_bw_in_exc,load_bw_out_exc,load_pps_exc,load_conntrack_exc,load_linklocal_exc,load_samples,verdict"
echo "$COLS" > "$OUT/steps.csv"
PUBS=0 STOPPED="" PREV_PUBLOG=0

ge() { awk -v a="$1" -v b="$2" 'BEGIN { exit !(a != "na" && a + 0 >= b + 0) }'; }
moved() { local v; for v in "$@"; do [ "$v" != na ] && [ "$v" != 0 ] && return 0; done; return 1; }

measure() { # PHASE STEP READERS
  local phase="$1" step="$2" readers="$3" t0 t1 lt0 lt1 magg lagg cst paths mtx st ragg pl verdict="" exp
  say "[$phase $step] $PUBS publishers, $readers readers — settle ${SETTLE}s, hold ${HOLD}s"
  sleep "$SETTLE"
  t0="$(on "$M" 'date +%s')"; lt0="$(on "$L" 'date +%s')"
  sleep $((HOLD / 2))
  cst="$(on "$M" 'sudo /opt/gkoi-loadtest/media-box.sh cstats' || echo "na na na")"
  sleep $((HOLD - HOLD / 2))
  t1="$(on "$M" 'date +%s')"; lt1="$(on "$L" 'date +%s')"
  magg="$(on "$M" "sudo /opt/gkoi-loadtest/sampler.sh agg $t0 $t1")"
  lagg="$(on "$L" "sudo /opt/gkoi-loadtest/sampler.sh agg $lt0 $lt1")"
  paths="$(on "$M" 'sudo /opt/gkoi-loadtest/media-box.sh paths' || echo "na na")"
  mtx="$(on "$M" "sudo /opt/gkoi-loadtest/media-box.sh mtxlog $t0 $t1" || echo "na na")"
  st="$(on "$L" 'sudo /opt/gkoi-loadtest/load-box.sh status')"
  ragg="$(on "$L" "sudo /opt/gkoi-loadtest/load-box.sh readagg $lt0 $lt1")"
  pl="$(on "$L" 'sudo /opt/gkoi-loadtest/load-box.sh pubagg')"
  local pub_new=$((pl - PREV_PUBLOG)); PREV_PUBLOG="$pl"

  # (the whole fragments go into the CSV; only the fields the verdict and the progress line use are named)
  IFS=, read -r m_cpu m_cmax _ _ _ m_rx m_tx _ _ m_bwi m_bwo m_pps m_ct m_ll _ <<<"$magg"
  IFS=, read -r l_cpu _ _ _ _ _ _ _ _ l_bwi l_bwo l_pps l_ct l_ll _ <<<"$lagg"
  read -r pc hc pm <<<"$cst"
  read -r ready _ <<<"$paths"
  read -r merr mwarn <<<"$mtx"
  read -r palive _ _ <<<"$st"
  IFS=, read -r rr rmbps _ rerr rstall _ _ <<<"$ragg"
  exp="$(awk -v r="$rr" -v k="$KBPS" 'BEGIN { printf "%.1f", r * (k + 128) / 1000 }')"

  local why=()
  if ge "$l_cpu" 85 || moved "$l_bwi" "$l_bwo" "$l_pps" "$l_ct" "$l_ll"; then why+=(GENERATOR); fi
  if ge "$m_cpu" "$CPU_LIMIT"; then why+=(LIMIT:cpu); fi
  moved "$m_bwi" && why+=(LIMIT:ena-bw-in)
  moved "$m_bwo" && why+=(LIMIT:ena-bw-out)
  moved "$m_pps" && why+=(LIMIT:ena-pps)
  moved "$m_ct" && why+=(LIMIT:ena-conntrack)
  moved "$m_ll" && why+=(LIMIT:ena-linklocal)
  [ "$palive" -lt "$PUBS" ] && why+=(DEGRADED:publisher-died)
  { [ "$ready" = na ] || [ "$ready" -lt "$PUBS" ]; } && why+=(DEGRADED:paths-not-ready)
  [ "${rr:-0}" -lt "$readers" ] && why+=(DEGRADED:readers-missing)
  { [ "${rerr:-0}" -gt 0 ] || [ "${rstall:-0}" -gt 0 ]; } && why+=(DEGRADED:reader-errors)
  if [ "${rr:-0}" -gt 0 ] && awk -v a="$rmbps" -v e="$exp" 'BEGIN { exit !(a < 0.9 * e) }'; then why+=(DEGRADED:reader-throughput); fi
  if [ ${#why[@]} -eq 0 ]; then verdict=ok; else verdict="$(IFS=+; echo "${why[*]}")"; fi

  # the fragments carry their own commas; rd_expected sits between rd_mbps and rd_segments
  local rd_a rd_b; rd_a="$(cut -d, -f1-2 <<<"$ragg")"; rd_b="$(cut -d, -f3- <<<"$ragg")"
  echo "$RUN_ID,$phase,$step,$PUBS,$readers,$PROTO,$KBPS,$POOLS,$RECORD,$HOLD,$magg,$pc,$hc,$pm,$ready,$merr,$mwarn,$palive,$pub_new,$rd_a,$exp,$rd_b,$lagg,$verdict" >> "$OUT/steps.csv"
  say "[$phase $step] media cpu ${m_cpu}% (max ${m_cmax}), tx ${m_tx} Mb/s, rx ${m_rx} Mb/s, ENA in/out/pps ${m_bwi}/${m_bwo}/${m_pps}; paths ${ready}/${PUBS}; readers ${rr} at ${rmbps}/${exp} Mb/s, err ${rerr}, stalls ${rstall}; load cpu ${l_cpu}% → $verdict"
  if [ "$verdict" != ok ] && [ "$NOSTOP" = 0 ]; then STOPPED="$phase $step: $verdict"; fi
}

# --- phase P: publishers ---------------------------------------------------------------------------------------------
IFS=, read -r -a PSTEPS <<<"$STEPS"
for n in "${PSTEPS[@]}"; do
  [ -z "$STOPPED" ] || break
  if [ "$n" -gt "$PUBS" ]; then
    on "$L" "sudo /opt/gkoi-loadtest/load-box.sh pub-add $PROTO $KBPS $MPRIV $POOLS $((n - PUBS))" >&2
    PUBS="$n"
  fi
  on "$L" "sudo /opt/gkoi-loadtest/load-box.sh readers-set $MPRIV $((n * RPS))" >&2
  measure P "$n" $((n * RPS))
done

# --- phase R: readers at the last publisher count ---------------------------------------------------------------------
if [ -n "$RSTEPS" ]; then
  IFS=, read -r -a RS <<<"$RSTEPS"
  for r in "${RS[@]}"; do
    [ -z "$STOPPED" ] || break
    on "$L" "sudo /opt/gkoi-loadtest/load-box.sh readers-set $MPRIV $r" >&2
    measure R "$r" "$r"
  done
fi
T_END="$(date +%s)"

# --- the note --------------------------------------------------------------------------------------------------------
HOURLY="$(awk -v r="$REGION" -v m="$MTYPE" -v l="$LTYPE" 'BEGIN {
  # on-demand Linux USD/h (AWS Price List API, 2026-12-06); other types: unknown
  p["us-west-2 m7i.xlarge"] = 0.2016; p["us-east-1 m7i.xlarge"] = 0.2016; p["eu-central-1 m7i.xlarge"] = 0.2415; p["ap-northeast-1 m7i.xlarge"] = 0.2604
  p["us-west-2 c7i.2xlarge"] = 0.357; p["us-east-1 c7i.2xlarge"] = 0.357; p["eu-central-1 c7i.2xlarge"] = 0.4074; p["ap-northeast-1 c7i.2xlarge"] = 0.4494
  g["us-west-2"] = 0.08; g["us-east-1"] = 0.08; g["eu-central-1"] = 0.0952; g["ap-northeast-1"] = 0.096
  if (!((r " " m) in p) || !((r " " l) in p)) { print "unknown"; exit }
  printf "%.3f", p[r " " m] + p[r " " l] + 130 * g[r] / 730 + 2 * 0.005 }')"
{
  echo "# Q14 load test $RUN_ID"
  echo
  echo "- **Box under test:** $MTYPE ($REGION), $POOLS MediaMTX pools ($MTX_VERSION), image \`$IMAGE\`"
  echo "- **Pool config:** prod's \`infra/mediamtx/pool.yml\` + \`pool-entrypoint.sh\` at engine $ETAG (\`$COMMIT\`, pool.yml sha256 $POOL_SHA…); auth = the stub hook (allow-all); record=$RECORD (closed segments deleted at once, no upload)"
  echo "- **Load:** $LTYPE; publishers $PROTO, 1080p60 H.264 ${KBPS} kb/s + AAC 128k (rehearsal driver clip, -c copy, looped); readers = LL-HLS pulls of full segments with the origin's bearer, ${RPS} per stream in phase P"
  echo "- **Steps:** settle ${SETTLE}s, hold ${HOLD}s; CPU limit ${CPU_LIMIT}%; run time $(( (T_END - T_START) / 60 )) min; boxes ~\$$HOURLY/h together"
  echo
  echo "| phase | step | pubs | readers | media CPU avg/max % | tx / rx Mb/s | ENA in/out/pps/ct | pools CPU % | paths | ERR/WAR | rd Mb/s (exp) | rd err/stalls | load CPU % | verdict |"
  echo "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"
  awk -F, 'NR > 1 { printf "| %s | %s | %s | %s | %s / %s | %s / %s | %s/%s/%s/%s | %s | %s | %s/%s | %s (%s) | %s/%s | %s | %s |\n",
    $2, $3, $4, $5, $11, $12, $17, $16, $20, $21, $22, $23, $26, $29, $30, $31, $35, $36, $38, $39, $42, $57 }' "$OUT/steps.csv"
  echo
  if [ -n "$STOPPED" ]; then echo "**First limit hit:** $STOPPED."; else echo "**No limit hit** within the steps (raise --steps / --reader-steps)."; fi
  last_ok="$(awk -F, 'NR > 1 && $57 == "ok" && $2 == "P" { n = $4 } END { print n + 0 }' "$OUT/steps.csv")"
  echo "**Highest clean publisher step:** $last_ok streams at ${KBPS} kb/s with ${RPS} readers each on one $MTYPE."
  echo
  echo "Not measured here (phase 1): the media agent (fan-out, restreams, the recording UPLOAD), the media origin + CloudFront, WebRTC, the engine. Raw data: \`raw/\`."
} > "$OUT/NOTE.md"
say "results: $OUT/steps.csv and $OUT/NOTE.md"
