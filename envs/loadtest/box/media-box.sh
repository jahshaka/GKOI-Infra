#!/bin/bash
# envs/loadtest — the media box's side (run as root by run.sh over SSH; files in /opt/gkoi-loadtest).
#
#   media-box.sh start POOLS RECORD    stdin: line 1 = the pools' read secret (MK_POOL_READ_SECRET), line 2 = the SRT
#                                      passphrase the stub hook answers. Renders the compose file, starts the pools +
#                                      the stub hook, waits until every one is healthy.
#   media-box.sh stop                  compose down (the recordings volume with it)
#   media-box.sh render POOLS RECORD   print the compose file (no secret in it)
#   media-box.sh paths                 "<ready paths> <bytesReceived total>" over every pool's control API
#   media-box.sh mtxlog T0 T1          "<ERR lines> <WAR lines>" in the pools' logs over [T0, T1]; the lines are kept in
#                                      /var/lib/gkoi-loadtest/mtx-<T0>.log
#   media-box.sh cstats                "<pools' CPU % summed> <hook CPU %> <pools' memory MiB summed>" (docker stats)
#   media-box.sh hookstats             the stub hook's counters (JSON)
#
# What runs: prod's pool exactly as media-bootstrap.sh compose_render writes it — the same image (by digest), pool.yml
# and pool-entrypoint.sh from the release's engine commit, the same MTX_* overrides, RTMPS on :1936 — except: a
# self-signed certificate (no DNS name), the ports bound to the private address (the SG admits the load box only), no
# WebRTC UDP port published (not tested), and `media-agent` is box/stub-hook.mjs (allows every publish / read / api
# call — "auth off" without editing pool.yml; answers an SRT publish with the run's passphrase; deletes each closed
# recording segment as the agent does after its upload). RECORD=no sets MTX_PATHDEFAULTS_RECORD=no.
set -euo pipefail
LT="${GKOI_LT_DIR:-/opt/gkoi-loadtest}"
ETC="${GKOI_LT_ETC:-/etc/gkoi-loadtest}"
VAR="${GKOI_LT_VAR:-/var/lib/gkoi-loadtest}"
# TEST SEAMS (the GKOI_LT_* paths above + this): the local smoke runs on a box whose prod-numbered ports are taken.
# run.sh never sets them: on AWS the ports are prod's (i+1)·10000 + 1935 / 1936 / 8888 / 8890 / 9997.
SHIFT="${LOADTEST_PORT_SHIFT:-0}"
[[ "$SHIFT" =~ ^[0-9]+$ ]] || { echo "media-box: LOADTEST_PORT_SHIFT must be a number" >&2; exit 1; }
PROJECT=gkoi-loadtest
COMPOSE="$LT/compose.yml"

die() { echo "media-box: $*" >&2; exit 1; }
private_ip() {
  local t
  t="$(curl -sf -m 3 -X PUT -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' http://169.254.169.254/latest/api/token)" || return 1
  curl -sf -m 3 -H "X-aws-ec2-metadata-token: $t" http://169.254.169.254/latest/meta-data/local-ipv4
}
pools_n() { [ -f "$VAR/pools" ] && cat "$VAR/pools" || echo 0; }

render() {
  local n="$1" record="$2" image ip i b rec=""
  image="$(cat "$ETC/image")"; ip="${LOADTEST_BIND_IP:-$(private_ip)}" || die "no private ip"
  [ "$record" = no ] && rec=$'\n      MTX_PATHDEFAULTS_RECORD: "no"'
  cat <<EOF
# Written by media-box.sh — prod's pool (media-bootstrap.sh compose_render) with a stub media-agent. No secret here.
name: $PROJECT
services:
  media-agent:
    image: $image
    container_name: lt-hook
    restart: unless-stopped
    entrypoint: ["node", "/opt/stub-hook.mjs"]
    env_file: [$ETC/hook.env]
    volumes:
      - $LT/stub-hook.mjs:/opt/stub-hook.mjs:ro
      - mk-pool-recordings:/recordings
    healthcheck:
      test: ["CMD", "node", "-e", "fetch('http://127.0.0.1:3005/stats').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
      interval: 5s
      timeout: 5s
      retries: 6
EOF
  for ((i = 0; i < n; i++)); do
    b=$(((i + 1) * 10000 + SHIFT))
    cat <<EOF
  mk-pool-$i:
    image: $image
    container_name: lt-pool-$i
    restart: unless-stopped
    env_file: [$ETC/pool.env]
    entrypoint: ["/bin/sh", "/etc/mediamtx/pool-entrypoint.sh"]
    depends_on:
      media-agent: { condition: service_healthy }
    environment:
      MTX_WEBRTCLOCALUDPADDRESS: ":$((8189 + 100 * i))"
      MTX_WEBRTCADDITIONALHOSTS: "$ip"
      POOL_ID: "loadtest-p$i"
      PORTAL_INTERNAL_URL: "http://127.0.0.1:9"
      MTX_RTMPENCRYPTION: "optional"
      MTX_RTMPSADDRESS: ":1936"
      MTX_RTMPSERVERCERT: "/etc/gkoi-loadtest-tls/fullchain.pem"
      MTX_RTMPSERVERKEY: "/etc/gkoi-loadtest-tls/privkey.pem"$rec
    ports:
      - "$ip:$((b + 1935)):1935"
      - "$ip:$((b + 1936)):1936"
      - "$ip:$((b + 8888)):8888"
      - "$ip:$((b + 8890)):8890/udp"
      - "127.0.0.1:$((b + 9997)):9997"
    volumes:
      - $LT/engine/pool.yml:/etc/mediamtx/pool.yml:ro
      - $LT/engine/pool-entrypoint.sh:/etc/mediamtx/pool-entrypoint.sh:ro
      - mk-pool-recordings:/recordings
      - $ETC/tls:/etc/gkoi-loadtest-tls:ro
    healthcheck:
      test: ["CMD", "curl", "-sf", "-o", "/dev/null", "http://127.0.0.1:9997/v3/paths/list"]
      interval: 10s
      timeout: 5s
      retries: 6
      start_period: 10s
EOF
  done
  cat <<EOF
volumes:
  mk-pool-recordings:
EOF
}

case "${1:-}" in
  render)
    [ $# -eq 3 ] || die "usage: render POOLS RECORD"
    render "$2" "$3"
    ;;
  start)
    [ $# -eq 3 ] || die "usage: start POOLS RECORD (secrets on stdin)"
    [[ "$2" =~ ^[1-5]$ ]] || die "POOLS must be 1-5"
    case "$3" in yes|no) ;; *) die "RECORD must be yes or no" ;; esac
    [ -f "$VAR/ready" ] || die "the box's first boot has not finished (/var/log/gkoi-loadtest-boot.log)"
    for f in engine/pool.yml engine/pool-entrypoint.sh stub-hook.mjs; do [ -s "$LT/$f" ] || die "missing $LT/$f (run.sh pushes it)"; done
    IFS= read -r readsec || die "no read secret on stdin"
    IFS= read -r srtpass || die "no SRT passphrase on stdin"
    [[ "$readsec" =~ ^[A-Za-z0-9_-]{32,256}$ ]] || die "the read secret is not 32-256 of [A-Za-z0-9_-]"
    [[ "$srtpass" =~ ^[A-Za-z0-9_-]{10,79}$ ]] || die "the SRT passphrase is not 10-79 of [A-Za-z0-9_-]"
    install -d -m 0700 "$ETC" "$ETC/tls"
    umask 077
    printf 'MK_POOL_READ_SECRET=%s\n' "$readsec" > "$ETC/pool.env"
    printf 'LOADTEST_SRT_PASSPHRASE=%s\n' "$srtpass" > "$ETC/hook.env"
    unset readsec srtpass
    if [ ! -s "$ETC/tls/fullchain.pem" ]; then
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 3 -subj /CN=gkoi-loadtest \
        -keyout "$ETC/tls/privkey.pem" -out "$ETC/tls/fullchain.pem" 2>/dev/null || die "cannot make the test certificate"
    fi
    umask 022
    render "$2" "$3" > "$COMPOSE.tmp" && mv "$COMPOSE.tmp" "$COMPOSE"
    docker compose -f "$COMPOSE" down --remove-orphans -v >/dev/null 2>&1 || true
    docker compose -f "$COMPOSE" up -d --wait --wait-timeout 180 || { docker compose -f "$COMPOSE" logs --tail 40 >&2; die "the pools did not become healthy"; }
    echo "$2" > "$VAR/pools"
    docker exec lt-pool-0 /usr/local/bin/mediamtx --version 2>/dev/null | head -1 | sed 's/^/mediamtx: /'
    echo "media-box: $2 pools up (record=$3)"
    ;;
  stop)
    [ -f "$COMPOSE" ] && docker compose -f "$COMPOSE" down --remove-orphans -v
    echo 0 > "$VAR/pools"
    echo "media-box: stopped"
    ;;
  paths)
    n="$(pools_n)"; ready=0; bytes=0
    for ((i = 0; i < n; i++)); do
      out="$(curl -sf -m 5 "http://127.0.0.1:$(((i + 1) * 10000 + SHIFT + 9997))/v3/paths/list?itemsPerPage=1000" \
        | jq -r '"\([.items[] | select(.ready)] | length) \([.items[].bytesReceived // 0] | add // 0)"')" || out="na na"
      read -r r by <<<"$out"
      [[ "$r" =~ ^[0-9]+$ && "$by" =~ ^[0-9]+$ ]] || { echo "na na"; exit 0; }
      ready=$((ready + r)); bytes=$((bytes + by))
    done
    echo "$ready $bytes"
    ;;
  mtxlog)
    [ $# -eq 3 ] || die "usage: mtxlog T0 T1"
    n="$(pools_n)"; f="$VAR/mtx-$2.log"; : > "$f"
    for ((i = 0; i < n; i++)); do
      docker logs --since "$2" --until "$3" "lt-pool-$i" 2>&1 | grep -E ' (ERR|WAR) ' | sed "s/^/p$i /" >> "$f" || true
    done
    echo "$(grep -c ' ERR ' "$f" || true) $(grep -c ' WAR ' "$f" || true)"
    ;;
  cstats)
    docker stats --no-stream --format '{{.Name}} {{.CPUPerc}} {{.MemUsage}}' | awk '
      function mib(s) { v = s + 0; if (s ~ /GiB/) v *= 1024; else if (s ~ /KiB/) v /= 1024; else if (s ~ /[0-9]B$/ && s !~ /iB/) v /= 1048576; return v }
      { c = $2; sub(/%/, "", c) }
      $1 ~ /^lt-pool-/ { pc += c; pm += mib($3) }
      $1 == "lt-hook"  { hc += c }
      END { printf "%.1f %.1f %.0f\n", pc, hc, pm }'
    ;;
  hookstats) docker exec lt-hook node -e "fetch('http://127.0.0.1:3005/stats').then(r=>r.text()).then(t=>console.log(t))" ;;
  *) die "usage: media-box.sh start|stop|render|paths|mtxlog|cstats|hookstats" ;;
esac
