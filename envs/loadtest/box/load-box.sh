#!/bin/bash
# envs/loadtest — the load box's side (run as root by run.sh over SSH; files in /opt/gkoi-loadtest).
#
#   load-box.sh secret                          stdin: line 1 = the pools' read secret (the readers' bearer), line 2 =
#                                               the SRT passphrase → /var/lib/gkoi-loadtest/{read.secret,srt.pass} 0600
#   load-box.sh pub-add PROTO KBPS HOST POOLS N add N publishers (rtmps | rtmp | srt; KBPS 6000 | 9000 | 12000), each a
#                                               new path live/<uuid>, spread round-robin over the POOLS pools at HOST
#   load-box.sh readers-set HOST TOTAL          restart the readers: TOTAL spread evenly over the current publishers'
#                                               paths (one hls-reader.py process per path)
#   load-box.sh status                          "<publishers alive> <publishers started> <reader processes alive>"
#   load-box.sh readagg T0 T1                   readers,rd_mbps,segments,errors,stalls,slow,max_fetch_ms over [T0, T1]
#   load-box.sh pubagg                          "<ffmpeg warning/error lines so far>"
#   load-box.sh stop-all                        stop every publisher and reader
#   load-box.sh reset                           stop-all, then start empty lists (the old ones are moved aside)
#
# A publisher is envs/prod2/rehearsal/driver/driver.mjs publish(), unchanged but for the end: the pre-encoded clip
# looped with `-re -stream_loop -1 -c copy` — FLV for RTMP(S), MPEG-TS for SRT — until stop-all (no -t).
set -euo pipefail
LT="${GKOI_LT_DIR:-/opt/gkoi-loadtest}"
VAR="${GKOI_LT_VAR:-/var/lib/gkoi-loadtest}"
SHIFT="${LOADTEST_PORT_SHIFT:-0}"   # TEST SEAM with GKOI_LT_*: the local smoke only; run.sh never sets them
[[ "$SHIFT" =~ ^[0-9]+$ ]] || { echo "load-box: LOADTEST_PORT_SHIFT must be a number" >&2; exit 1; }
PUBS="$VAR/pubs.txt"     # idx sid pool pid
RDS="$VAR/readers.txt"   # sid readers pid
die() { echo "load-box: $*" >&2; exit 1; }
alive() { kill -0 "$1" 2>/dev/null; }
install -d "$VAR/pub" "$VAR/rd"
touch "$PUBS" "$RDS"

case "${1:-}" in
  secret)
    IFS= read -r readsec || die "no read secret on stdin"
    IFS= read -r srtpass || die "no SRT passphrase on stdin"
    umask 077
    printf '%s\n' "$readsec" > "$VAR/read.secret"
    printf '%s\n' "$srtpass" > "$VAR/srt.pass"
    echo "load-box: secrets written"
    ;;
  pub-add)
    [ $# -eq 6 ] || die "usage: pub-add PROTO KBPS HOST POOLS N"
    proto="$2" kbps="$3" host="$4" pools="$5" n="$6"
    clip="$LT/clips/clip-$kbps.mp4"
    [ -s "$clip" ] || die "no clip $clip (KBPS 6000 | 9000 | 12000; the first boot makes them)"
    [[ "$pools" =~ ^[1-5]$ && "$n" =~ ^[0-9]+$ ]] || die "POOLS 1-5, N a count"
    case "$proto" in rtmps|rtmp|srt) ;; *) die "PROTO must be rtmps, rtmp or srt" ;; esac
    srtpass="$(cat "$VAR/srt.pass" 2>/dev/null || true)"
    [ "$proto" != srt ] || [ -n "$srtpass" ] || die "no SRT passphrase (load-box.sh secret first)"
    idx="$(wc -l < "$PUBS")"
    for ((k = 0; k < n; k++, idx++)); do
      sid="$(cat /proc/sys/kernel/random/uuid)"
      pool=$((idx % pools)); b=$(((pool + 1) * 10000 + SHIFT))
      case "$proto" in
        rtmps) url="rtmps://$host:$((b + 1936))/live/$sid?key=loadtest"; fmt=flv ;;
        rtmp)  url="rtmp://$host:$((b + 1935))/live/$sid?key=loadtest"; fmt=flv ;;
        srt)   url="srt://$host:$((b + 8890))?streamid=publish:live/$sid&passphrase=$srtpass&latency=200000&pkt_size=1316"; fmt=mpegts ;;
      esac
      nohup setsid ffmpeg -hide_banner -nostdin -loglevel warning -re -stream_loop -1 -i "$clip" -c copy -f "$fmt" "$url" \
        >"$VAR/pub/$sid.log" 2>&1 </dev/null &
      echo "$idx $sid $pool $!" >> "$PUBS"
      sleep 0.2   # a ramp, not a burst: the apps connect one by one
    done
    echo "load-box: $(wc -l < "$PUBS") publishers started ($proto $kbps kb/s)"
    ;;
  readers-set)
    [ $# -eq 3 ] || die "usage: readers-set HOST TOTAL"
    host="$2" total="$3"
    [[ "$total" =~ ^[0-9]+$ ]] || die "TOTAL must be a count"
    while read -r _ _ pid; do alive "$pid" && kill "$pid" 2>/dev/null || true; done < "$RDS"
    : > "$RDS"
    s="$(wc -l < "$PUBS")"
    [ "$total" -eq 0 ] && { echo "load-box: readers 0"; exit 0; }
    [ "$s" -gt 0 ] || die "no publishers to read"
    j=0
    while read -r _ sid pool _; do
      r=$((total / s + (j < total % s ? 1 : 0))); j=$((j + 1))
      [ "$r" -gt 0 ] || continue
      url="http://$host:$(((pool + 1) * 10000 + SHIFT + 8888))/live/$sid/index.m3u8"
      nohup setsid python3 "$LT/hls-reader.py" --url "$url" --readers "$r" --bearer-file "$VAR/read.secret" \
        --out "$VAR/rd/$sid.log" >"$VAR/rd/$sid.err" 2>&1 </dev/null &
      echo "$sid $r $!" >> "$RDS"
    done < "$PUBS"
    echo "load-box: readers $total over $s paths"
    ;;
  status)
    pa=0 pt=0 ra=0
    while read -r _ _ _ pid; do pt=$((pt + 1)); if alive "$pid"; then pa=$((pa + 1)); fi; done < "$PUBS"
    while read -r _ _ pid; do if alive "$pid"; then ra=$((ra + 1)); fi; done < "$RDS"
    echo "$pa $pt $ra"
    ;;
  readagg)
    [ $# -eq 3 ] || die "usage: readagg T0 T1"
    # per file: the last row at/before T1 minus the first row at/after T0 (one reader generation inside a window)
    for f in "$VAR"/rd/*.log; do [ -e "$f" ] || continue; awk -v t0="$2" -v t1="$3" '
      $1 >= t0 && $1 <= t1 { if (!n++) { b0 = $3; s0 = $4; e0 = $5; st0 = $6; sl0 = $7 } r = $2; b = $3; s = $4; e = $5; st = $6; sl = $7; if ($8 > mx) mx = $8; ta = (n == 1) ? $1 : ta; tb = $1 }
      END { if (n >= 2) print r, b - b0, s - s0, e - e0, st - st0, sl - sl0, mx + 0, tb - ta }' "$f"; done \
    | awk -v dt="$(($3 - $2))" '{ r += $1; b += $2; s += $3; e += $4; st += $5; sl += $6; if ($7 > mx) mx = $7; if ($8 > w) w = $8 }
      END { if (w <= 0) w = dt; printf "%d,%.1f,%d,%d,%d,%d,%d\n", r, (w > 0 ? b * 8 / w / 1e6 : 0), s, e, st, sl, mx }'
    ;;
  pubagg)
    cat "$VAR"/pub/*.log 2>/dev/null | grep -v -c 'Failed to update header' || true
    ;;
  stop-all)
    pids=()
    while read -r _ _ pid; do pids+=("$pid"); done < "$RDS"
    while read -r _ _ _ pid; do pids+=("$pid"); done < "$PUBS"
    for pid in "${pids[@]}"; do if alive "$pid"; then kill "$pid" 2>/dev/null || true; fi; done
    for _ in $(seq 1 20); do   # ffmpeg closes its connection on SIGTERM; up to 10 s, then SIGKILL
      left=0; for pid in "${pids[@]}"; do if alive "$pid"; then left=$((left + 1)); fi; done
      [ "$left" -eq 0 ] && break; sleep 0.5
    done
    for pid in "${pids[@]}"; do if alive "$pid"; then kill -9 "$pid" 2>/dev/null || true; fi; done
    : > "$RDS"
    echo "load-box: stopped every publisher and reader (the list stays in $PUBS)"
    ;;
  reset)
    bash "$0" stop-all >/dev/null
    old="$VAR/old-$(date +%s)"; install -d "$old"
    mv "$PUBS" "$RDS" "$VAR/pub" "$VAR/rd" "$old/" 2>/dev/null || true
    install -d "$VAR/pub" "$VAR/rd"; : > "$PUBS"; : > "$RDS"
    echo "load-box: reset (the previous run's lists and logs are in $old)"
    ;;
  *) die "usage: load-box.sh secret|pub-add|readers-set|status|readagg|pubagg|stop-all" ;;
esac
