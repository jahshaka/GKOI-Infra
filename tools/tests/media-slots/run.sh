#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034,SC2317,SC2329  # checks are eval'd strings; the stubs + the sourced code's globals are used indirectly
# Offline test of SPEC-MEDIA-MULTI-SERVER-V1's box side (envs/prod2/media/box): phase eip's SLOT claim (first free slot,
# never --allow-reassociation, a lost race tries the next, none free = a clear failure, a re-run keeps its slot, no slots
# = today's path) and the slot certificate lineage's CACHE (restore without issuing, a miss issues once and saves, a
# lineage near expiry renews, a cache with foreign paths is refused) + the compose render with / without slots.
# The real media-lib.sh + media-bootstrap.sh are SOURCED from a temp copy; IMDS, the AWS CLI and certbot are shell
# stubs (no network, no AWS). Run: tools/tests/media-slots/run.sh   (exit 0 = all ok)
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

# A fresh fake box: config, state, /etc/letsencrypt, fake S3, fake EC2 (who holds which allocation), IMDS.
# $1 = number of slots (0 = no .slots key: a one-box region as today)
newbox() {
  local slots="$1" i
  B="$W/box-$RANDOM$RANDOM"; mkdir -p "$B/state" "$B/le" "$B/ec2"
  : > "$B/calls"
  jq -n --argjson n "$slots" '{
    v: 1, key: "euc1", region: "eu-central-1", label: "Frankfurt", pool_count: 2,
    stream_host: "stream-euc1.gkoi.com", origin_host: "origin-live-euc1.gkoi.com",
    cert_hosts: ["stream-euc1-p2.gkoi.com", "origin-live-euc1-p2.gkoi.com", "stream-euc1.gkoi.com", "origin-live-euc1.gkoi.com"],
    cert_sans: { "stream-euc1.gkoi.com": ["stream.gkoi.com"] },
    eip_allocation_id: "eipalloc-1", eip_public_ip: "198.51.100.1",
    portal_internal_url: "http://internal:3000", live_origin_base: "https://live.gkoi.com",
    images: { "media-agent": "r/gkoi/media-agent@sha256:aa", mediamtx: "r/gkoi/mediamtx@sha256:bb", "media-origin": "r/gkoi/ci-nginx@sha256:cc" },
    acme: { email: "", staging: false }
  } + (if $n > 0 then {
    slots: [range(1; $n + 1) as $k | { slot: $k, allocation_id: "eipalloc-\($k)", public_ip: "198.51.100.\($k)", host: "stream-euc1-\($k).gkoi.com" }],
    cert_cache: { bucket: "gkoi-prod2-media-euc1-certs-1", region: "eu-central-1", prefix: "slots/" }
  } else {} end)' > "$B/config.json"
  for ((i = 1; i <= (slots > 0 ? slots : 1); i++)); do echo None > "$B/ec2/eipalloc-$i"; done
  : > "$B/imds_ip"
}

# Runs "$@" in a subshell with the bootstrap's functions loaded and every outside call stubbed. Output → $W/out.
onbox() {
  (
    # shellcheck source=/dev/null
    . "$W/box/media-bootstrap.sh"
    set +e
    CFG="$B/config.json"; STATE="$B/state"; SLOT_FILE="$STATE/slot"; LE="$B/le"; TOOL="$W/box"; ETC="$W/etc"
    GKOI_MEDIA_EIP_POLL=0
    instance_id() { echo "${IID:-i-0new}"; }
    own_region() { echo eu-central-1; }
    private_ip() { echo 10.20.1.5; }
    public_ip() { cat "$B/imds_ip"; }
    primary_if() { echo "${NIF-ens5}"; }
    aws() { # the AWS CLI: EC2 address reads / associations against $B/ec2, S3 copies against $W/s3
      echo "aws $*" >> "$B/calls"
      case "$1 $2" in
        "ec2 describe-addresses")
          local a; a="$(sed -n 's/.*--allocation-ids \([^ ]*\).*/\1/p' <<< "$*")"; cat "$B/ec2/$a" ;;
        "ec2 associate-address")
          local a; a="$(sed -n 's/.*--allocation-id \([^ ]*\).*/\1/p' <<< "$*")"
          [ -e "$B/race-$a" ] && { echo "Resource.AlreadyAssociated" >&2; return 254; }
          grep -q -- '--allow-reassociation' <<< "$*" || [ "$(cat "$B/ec2/$a")" = None ] || return 254
          instance_id > "$B/ec2/$a"; jq -r --arg a "$a" '(.slots // [])[] | select(.allocation_id == $a) | .public_ip' "$CFG" > "$B/imds_ip"
          [ -s "$B/imds_ip" ] || jq -r .eip_public_ip "$CFG" > "$B/imds_ip" ;;
        "s3 cp")
          local args=("$@") src dst
          src="${args[$((${#args[@]} - 2))]}"; dst="${args[$((${#args[@]} - 1))]}"
          case "$src" in s3://*) src="$W/s3/${src#s3://}" ;; esac
          case "$dst" in s3://*) dst="$W/s3/${dst#s3://}"; mkdir -p "$(dirname "$dst")" ;; esac
          [ -f "$src" ] || return 1
          cp "$src" "$dst" ;;
        *) return 1 ;;
      esac
    }
    certbot() { # issues a self-signed stand-in lineage for the -d names (90 days, or CERT_DAYS)
      echo "certbot $*" >> "$B/calls"
      [ -z "${FAIL_CERTBOT:-}" ] || return 1
      local name="" names=() a prev=""
      for a in "$@"; do
        [ "$prev" = --cert-name ] && name="$a"; [ "$prev" = -d ] && names+=("$a"); prev="$a"
      done
      [ "$1" = renew ] && { names=(); while read -r a; do names+=("$a"); done < <(cert_names_on_disk "$name"); }
      mkcert "$name" "${CERT_DAYS:-90}" "${names[@]}"
    }
    "$@"
  ) > "$W/out" 2>&1
}

mkcert() { # LINEAGE DAYS NAMES… → a certbot-shaped lineage under $B/le (live → archive links, renewal conf, account)
  local lin="$1" days="$2" san; shift 2
  san="$(printf 'DNS:%s,' "$@")"; san="${san%,}"
  mkdir -p "$B/le/archive/$lin" "$B/le/live/$lin" "$B/le/renewal" "$B/le/accounts/acme-v02.api.letsencrypt.org/directory/acct1"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days "$days" -subj "/CN=$lin" \
    -addext "subjectAltName=$san" -keyout "$B/le/archive/$lin/privkey1.pem" -out "$B/le/archive/$lin/cert1.pem" 2>/dev/null
  cp "$B/le/archive/$lin/cert1.pem" "$B/le/archive/$lin/fullchain1.pem"
  for f in cert privkey fullchain; do ln -sfn "../../archive/$lin/${f}1.pem" "$B/le/live/$lin/$f.pem"; done
  printf 'version = 2.9.0\narchive_dir = /etc/letsencrypt/archive/%s\n[renewalparams]\naccount = acct1\n' "$lin" > "$B/le/renewal/$lin.conf"
  echo '{}' > "$B/le/accounts/acme-v02.api.letsencrypt.org/directory/acct1/regr.json"
}

WANT2="origin-live-euc1.gkoi.com
stream-euc1-2.gkoi.com
stream-euc1.gkoi.com
stream.gkoi.com"

# ---- phase eip --------------------------------------------------------------------------------------------------
newbox 3; echo i-0old > "$B/ec2/eipalloc-1"
onbox phase_eip; rc=$?
expect "eip: slot 1 held → slot 2 claimed" '[ $rc = 0 ] && [ "$(cat $B/state/slot)" = 2 ] && [ "$(cat $B/imds_ip)" = 198.51.100.2 ] && [ "$(cat $B/ec2/eipalloc-2)" = i-0new ]'
expect "eip: no call ever passes --allow-reassociation, slot 1 is never associated" '! grep -q -- --allow-reassociation $B/calls && ! grep -q "associate-address.*eipalloc-1 " $B/calls'

newbox 3; echo i-0old > "$B/ec2/eipalloc-1"; touch "$B/race-eipalloc-2"
onbox phase_eip; rc=$?
expect "eip: a lost race on slot 2 → slot 3" '[ $rc = 0 ] && [ "$(cat $B/state/slot)" = 3 ] && [ "$(cat $B/ec2/eipalloc-2)" = None ] && grep -q "slot 2 .* taken meanwhile" $W/out'

newbox 2; echo i-0a > "$B/ec2/eipalloc-1"; echo i-0b > "$B/ec2/eipalloc-2"
onbox phase_eip; rc=$?
expect "eip: every slot held → a clear failure" '[ $rc = 1 ] && grep -q "no free address slot (1, 2 all held)" $W/out && ! grep -q associate-address $B/calls'

newbox 3; echo 198.51.100.3 > "$B/imds_ip"; echo i-0new > "$B/ec2/eipalloc-3"
onbox phase_eip; rc=$?
expect "eip: a re-run keeps its slot (no EC2 call)" '[ $rc = 0 ] && [ "$(cat $B/state/slot)" = 3 ] && ! grep -q "aws ec2" $B/calls'

newbox 0
onbox phase_eip; rc=$?
expect "eip: no slots in the config → today's path (--allow-reassociation, the one EIP)" '[ $rc = 0 ] && grep -q "associate-address --region eu-central-1 --allocation-id eipalloc-1 --instance-id i-0new --allow-reassociation" $B/calls && [ ! -e $B/state/slot ]'

newbox 0; echo i-0old > "$B/ec2/eipalloc-1"
onbox phase_eip; rc=$?
expect "eip: no slots, EIP held → refused as today" '[ $rc = 1 ] && grep -q "is held by i-0old" $W/out'

# ---- the slot certificate lineage + its cache ------------------------------------------------------------------------
certs() { local args=(--register-unsafely-without-email) reissued=(); certs_slot; echo "reissued=${reissued[*]}"; }

newbox 2; echo 198.51.100.2 > "$B/imds_ip"
onbox certs; rc=$?
expect "cache miss: issued ONCE with the four names, saved to the cache" '[ $rc = 0 ] && [ "$(grep -c "^certbot certonly" $B/calls)" = 1 ] && grep -q -- "--cert-name stream-euc1-2.gkoi.com -d stream-euc1-2.gkoi.com" $B/calls && [ -s $W/s3/gkoi-prod2-media-euc1-certs-1/slots/stream-euc1-2.gkoi.com.tgz ] && grep -q "reissued=stream-euc1-2.gkoi.com" $W/out'
expect "cache miss: the lineage carries exactly the slot name, stream host, origin host, automatic name" '[ "$(onbox cert_names_on_disk stream-euc1-2.gkoi.com; cat $W/out)" = "$WANT2" ]'
expect "cache save: --sse AES256 to the region bucket" 'grep -q "aws s3 cp --only-show-errors --region eu-central-1 --sse AES256 .* s3://gkoi-prod2-media-euc1-certs-1/slots/stream-euc1-2.gkoi.com.tgz" $B/calls'
expect "the origin host's path links to the slot lineage" '[ "$(readlink $B/le/live/origin-live-euc1.gkoi.com)" = stream-euc1-2.gkoi.com ]'

newbox 2; echo 198.51.100.2 > "$B/imds_ip"   # the NEXT box of slot 2 (fresh disk, the cache from above)
onbox certs; rc=$?
expect "cache hit: restored, NOTHING issued, nothing renewed" '[ $rc = 0 ] && ! grep -q "^certbot" $B/calls && grep -q "cert cache: stream-euc1-2.gkoi.com restored" $W/out && grep -q "reissued=$" $W/out'
expect "cache hit: the ACME account came with it" '[ -s $B/le/accounts/acme-v02.api.letsencrypt.org/directory/acct1/regr.json ]'

newbox 2; echo 198.51.100.2 > "$B/imds_ip"; mkcert stream-euc1-2.gkoi.com 10 stream-euc1-2.gkoi.com stream-euc1.gkoi.com origin-live-euc1.gkoi.com stream.gkoi.com
(cd "$B/le" && tar -czf "$W/s3/gkoi-prod2-media-euc1-certs-1/slots/stream-euc1-2.gkoi.com.tgz" live archive renewal accounts)
newbox 2; echo 198.51.100.2 > "$B/imds_ip"
onbox certs; rc=$?
expect "cached lineage within 30 days of expiry: restored then RENEWED (not re-issued), saved again" '[ $rc = 0 ] && grep -q "^certbot renew --non-interactive --cert-name stream-euc1-2.gkoi.com" $B/calls && ! grep -q "^certbot certonly" $B/calls && [ "$(grep -c "sse AES256" $B/calls)" = 1 ]'

newbox 2; echo 198.51.100.2 > "$B/imds_ip"; mkdir -p "$B/evil/etc"; echo x > "$B/evil/etc/passwd"
(cd "$B/evil" && tar -czf "$W/s3/gkoi-prod2-media-euc1-certs-1/slots/stream-euc1-2.gkoi.com.tgz" etc)
onbox certs; rc=$?
expect "a cached tar with foreign paths is refused (then issued)" '[ $rc = 0 ] && grep -q "unexpected paths" $W/out && [ ! -e $B/le/etc ] && [ "$(grep -c "^certbot certonly" $B/calls)" = 1 ]'

newbox 2; echo 198.51.100.1 > "$B/imds_ip"; mkdir -p "$B/le/live/origin-live-euc1.gkoi.com"   # an existing slot-1 box
onbox certs; rc=$?
expect "an existing box keeps its real origin lineage (no link over it)" '[ $rc = 0 ] && [ ! -L $B/le/live/origin-live-euc1.gkoi.com ] && [ -d $B/le/live/origin-live-euc1.gkoi.com ]'

newbox 2; : > "$B/imds_ip"
onbox certs; rc=$?
expect "certs without a slot → a clear failure" '[ $rc = 1 ] && grep -q "holds no address slot" $W/out'

RENDER_DIFF='> GKOI_MEDIA_SLOT: "2"
> MEDIA_BOX_FULL: "dry-run"
> MEDIA_AGENT_NET_STATS_DIR: "/host/sys/class/net/ens5/statistics"
> - /sys/class/net/ens5/statistics:/host/sys/class/net/ens5/statistics:ro
> logging:
> driver: json-file
> options:
> max-size: "50m"
> max-file: "5"
> env: "GKOI_MEDIA_SLOT"
< MTX_WEBRTCADDITIONALHOSTS: "stream-euc1.gkoi.com"
> MTX_WEBRTCADDITIONALHOSTS: "stream-euc1-2.gkoi.com"
< MTX_RTMPSERVERCERT: "/etc/letsencrypt/live/stream-euc1.gkoi.com/fullchain.pem"
< MTX_RTMPSERVERKEY: "/etc/letsencrypt/live/stream-euc1.gkoi.com/privkey.pem"
> MTX_RTMPSERVERCERT: "/etc/letsencrypt/live/stream-euc1-2.gkoi.com/fullchain.pem"
> MTX_RTMPSERVERKEY: "/etc/letsencrypt/live/stream-euc1-2.gkoi.com/privkey.pem"
< MTX_WEBRTCADDITIONALHOSTS: "stream-euc1.gkoi.com"
> MTX_WEBRTCADDITIONALHOSTS: "stream-euc1-2.gkoi.com"
< MTX_RTMPSERVERCERT: "/etc/letsencrypt/live/stream-euc1.gkoi.com/fullchain.pem"
< MTX_RTMPSERVERKEY: "/etc/letsencrypt/live/stream-euc1.gkoi.com/privkey.pem"
> MTX_RTMPSERVERCERT: "/etc/letsencrypt/live/stream-euc1-2.gkoi.com/fullchain.pem"
> MTX_RTMPSERVERKEY: "/etc/letsencrypt/live/stream-euc1-2.gkoi.com/privkey.pem"'

# ---- compose ------------------------------------------------------------------------------------------------------
newbox 0
onbox compose_render; rc=$?; cp "$W/out" "$W/render-none"
expect "render without slots: no slot env, no logging override, pools on the stream lineage, no probe port" '[ $rc = 0 ] && ! grep -qE "GKOI_MEDIA_SLOT|MEDIA_BOX_FULL|NET_STATS|/sys/class/net" $W/render-none && [ "$(grep -c "MTX_WEBRTCADDITIONALHOSTS: \"stream-euc1.gkoi.com\"" $W/render-none)" = 2 ] && ! grep -q "logging:" $W/render-none && [ "$(grep -c "live/stream-euc1.gkoi.com/fullchain.pem" $W/render-none)" = 2 ] && ! grep -q 8443:8444 $W/render-none'

newbox 2; echo 198.51.100.2 > "$B/imds_ip"
onbox compose_render; rc=$?; cp "$W/out" "$W/render-slot"
expect "render with slot 2: GKOI_MEDIA_SLOT + json-file env attr on the agent, pools on the slot lineage" '[ $rc = 0 ] && grep -q "GKOI_MEDIA_SLOT: \"2\"" $W/render-slot && grep -q "env: \"GKOI_MEDIA_SLOT\"" $W/render-slot && [ "$(grep -c "live/stream-euc1-2.gkoi.com/fullchain.pem" $W/render-slot)" = 2 ] && grep -q "MEDIA_ORIGIN_HOST: \"origin-live-euc1.gkoi.com\"" $W/render-slot'
diff "$W/render-none" "$W/render-slot" | grep '^[<>]' | sed 's/^\([<>]\) */\1 /' > "$W/out"
expect "render with slot 2: only those lines differ from the one-box render" '[ "$(cat $W/out)" = "$RENDER_DIFF" ]'

expect "render with slot 2: ICE host = the slot name on every pool, FULL dry-run, the NIC stats read-only" '[ "$(grep -c "MTX_WEBRTCADDITIONALHOSTS: \"stream-euc1-2.gkoi.com\"" $W/render-slot)" = 2 ] && grep -q "MEDIA_BOX_FULL: \"dry-run\"" $W/render-slot && grep -q "statistics:ro$" $W/render-slot'

newbox 2; echo 198.51.100.2 > "$B/imds_ip"
NIF="" onbox compose_render; rc=$?
expect "render with a slot but no default-route interface: no NIC lines (a warning), the rest as with one" '[ $rc = 0 ] && ! grep -q "/sys/class/net" $W/out && grep -q "no primary network interface" $W/out && grep -q "MEDIA_BOX_FULL: \"dry-run\"" $W/out'

# ---- the registration JSON (MEDIA_BOX_INSTANCES) ------------------------------------------------------------------------
newbox 0; IID=i-0abc onbox box_instances_json; rc=$?
expect "registration without slots: no boxHost (today's entries)" '[ $rc = 0 ] && [ "$(jq "length" $W/out)" = 2 ] && [ "$(jq "[.[] | has(\"boxHost\")] | any" $W/out)" = false ] && [ "$(jq -r ".[0].publicHost" $W/out)" = stream-euc1.gkoi.com ]'
newbox 3; echo 198.51.100.3 > "$B/imds_ip"; IID=i-0abc onbox box_instances_json; rc=$?
expect "registration in slot 3: every pool boxHost = the slot name, publicHost still the region name" '[ $rc = 0 ] && [ "$(jq -c "[.[].boxHost]" $W/out)" = "[\"stream-euc1-3.gkoi.com\",\"stream-euc1-3.gkoi.com\"]" ] && [ "$(jq -r ".[1].publicHost" $W/out)" = stream-euc1.gkoi.com ] && [ "$(jq -r ".[0].id" $W/out)" = euc1-0abc-p0 ]'

newbox 0; jq '.probe_port = true' "$B/config.json" > "$B/c" && mv "$B/c" "$B/config.json"
onbox compose_render; rc=$?
expect "probe_port: the origin publishes 8443:8444 (and only then)" '[ $rc = 0 ] && grep -q "\"8443:8444\"" $W/out'

echo "$n checks, $fails failed"
[ "$fails" -eq 0 ]
