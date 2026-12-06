#!/bin/bash
# envs/loadtest — the per-second sampler, on BOTH boxes (run.sh starts it; the box's own clock stamps every row).
#
#   sampler.sh start          one row per second → /var/lib/gkoi-loadtest/samples.csv (raw counters, never rates)
#   sampler.sh stop
#   sampler.sh agg T0 T1      one CSV fragment over the window [T0, T1] (epoch seconds, this box's clock):
#                             cpu_avg,cpu_max,softirq_avg,steal_avg,mem_used_mib_max,rx_mbps,tx_mbps,rx_kpps,tx_kpps,
#                             bw_in_exc,bw_out_exc,pps_exc,conntrack_exc,linklocal_exc,samples
#
# Row: epoch,user,nice,system,idle,iowait,irq,softirq,steal,mem_total_kib,mem_avail_kib,rx_bytes,tx_bytes,rx_packets,
#      tx_packets,bw_in_allowance_exceeded,bw_out_allowance_exceeded,pps_allowance_exceeded,
#      conntrack_allowance_exceeded,linklocal_allowance_exceeded
# The five ENA counters (ethtool -S on the default-route interface) are cumulative since the driver loaded: a DELTA > 0
# inside a window means the instance hit that allowance (packets queued or dropped by EC2). Missing counters (not an
# ENA interface) are written as empty and aggregated as "na".
set -euo pipefail
DIR="${GKOI_LT_VAR:-/var/lib/gkoi-loadtest}"   # (GKOI_LT_VAR: the local smoke's test seam)
OUT="$DIR/samples.csv"
PIDF="$DIR/sampler.pid"

iface() { ip route show default 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit }}'; }

loop() {
  local ifc st cpu mem net ena
  ifc="$(iface)"; [ -n "$ifc" ] || { echo "sampler: no default-route interface" >&2; exit 1; }
  st=/sys/class/net/$ifc/statistics
  while :; do
    cpu="$(awk '$1 == "cpu" { print $2","$3","$4","$5","$6","$7","$8","$9; exit }' /proc/stat)"
    mem="$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { print t","a }' /proc/meminfo)"
    net="$(cat "$st/rx_bytes"),$(cat "$st/tx_bytes"),$(cat "$st/rx_packets"),$(cat "$st/tx_packets")"
    ena="$(ethtool -S "$ifc" 2>/dev/null | awk -F: '
      { gsub(/ /, "", $1); gsub(/ /, "", $2); v[$1] = $2 }
      END { printf "%s,%s,%s,%s,%s", v["bw_in_allowance_exceeded"], v["bw_out_allowance_exceeded"],
            v["pps_allowance_exceeded"], v["conntrack_allowance_exceeded"], v["linklocal_allowance_exceeded"] }')" || ena=",,,,"
    echo "$(date +%s),$cpu,$mem,$net,$ena"
    sleep 1
  done
}

case "${1:-}" in
  start)
    install -d "$DIR"
    if [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF")" 2>/dev/null; then echo "sampler: already running"; exit 0; fi
    : > "$OUT"
    nohup setsid bash "$0" _loop >>"$OUT" 2>"$DIR/sampler.err" </dev/null &
    echo $! > "$PIDF"
    echo "sampler: started ($(iface))"
    ;;
  _loop) loop ;;
  stop)
    if [ -f "$PIDF" ]; then kill "$(cat "$PIDF")" 2>/dev/null || true; rm -f "$PIDF"; fi
    echo "sampler: stopped"
    ;;
  agg)
    [ $# -eq 3 ] || { echo "usage: sampler.sh agg T0 T1" >&2; exit 2; }
    awk -F, -v t0="$2" -v t1="$3" '
      function tot(i) { return $2 + $3 + $4 + $5 + $6 + $7 + $8 + $9 }
      $1 >= t0 && $1 <= t1 && NF >= 20 {
        n++
        T = tot(); I = $5 + $6; S = $8; ST = $9
        if (n == 1) { fT = T; fI = I; fS = S; fST = ST; ft = $1; frx = $12; ftx = $13; frp = $14; ftp = $15
                      for (k = 16; k <= 20; k++) fe[k] = $k }
        else if (T > pT) { c = 100 * (1 - (I - pI) / (T - pT)); if (c > cmax) cmax = c }
        pT = T; pI = I
        used = ($10 - $11) / 1024; if (used > mem) mem = used
        lt = $1; lT = T; lI = I; lS = S; lST = ST; lrx = $12; ltx = $13; lrp = $14; ltp = $15
        for (k = 16; k <= 20; k++) le[k] = $k
      }
      END {
        if (n < 2 || lt <= ft || lT <= fT) { print "na,na,na,na,na,na,na,na,na,na,na,na,na,na," n + 0; exit }
        dt = lt - ft; dT = lT - fT
        printf "%.1f,%.1f,%.1f,%.1f,%.0f,%.1f,%.1f,%.1f,%.1f", 100 * (1 - (lI - fI) / dT), cmax, 100 * (lS - fS) / dT,
          100 * (lST - fST) / dT, mem, (lrx - frx) * 8 / dt / 1e6, (ltx - ftx) * 8 / dt / 1e6,
          (lrp - frp) / dt / 1e3, (ltp - ftp) / dt / 1e3
        for (k = 16; k <= 20; k++) printf ",%s", (fe[k] == "" || le[k] == "") ? "na" : le[k] - fe[k]
        printf ",%d\n", n
      }' "$OUT"
    ;;
  *) echo "usage: sampler.sh start|stop|agg T0 T1" >&2; exit 2 ;;
esac
