#!/bin/bash
# media-lib.sh — shared by media-bootstrap.sh, roll.sh, cert-hook.sh and lifecycle-watch.sh on a GKOI media box.
# Sourced, never run. Reads the box config (/etc/gkoi-media/config.json, written from the SSM parameter) and talks
# to IMDSv2, the media agent (its loopback /drain + /healthz, through `docker exec`) and the compose project.
# shellcheck shell=bash

# shellcheck disable=SC2034  # the constants are used by the scripts that source this file
TOOL=/opt/gkoi-media
ETC=/etc/gkoi-media
RUN="$TOOL/run"
CFG="$ETC/config.json"
STATE=/var/lib/gkoi-media
PROJECT=gkoi-media
COMPOSE_FILE="$RUN/compose.yml"
PATH="/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export PATH

WARNINGS=0
say()  { printf '%s: %s\n' "${GKOI_MEDIA_WHO:-gkoi-media}" "$*"; }
warn() { printf '%s: WARNING: %s\n' "${GKOI_MEDIA_WHO:-gkoi-media}" "$*" >&2; WARNINGS=$((WARNINGS + 1)); }
die()  { printf '%s: FAILED: %s\n' "${GKOI_MEDIA_WHO:-gkoi-media}" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# ---- network steps: bounded retries with backoff, then ONE loud FAILED line (2026-12-12: during the m6in switch
# Singapore's first boot died on an Ubuntu mirror 503 in the Docker install and Oregon's on a connection reset in the
# CloudWatch agent download; both passed on a re-run by hand). Every download / registry / AWS call on the box goes
# through these. The user-data re-runs the whole (idempotent) bootstrap on top (its own backoff) — two layers.
# The AWS CLI (and boto3) retry transient errors themselves: standard mode, 8 attempts (throttling, 5xx, resets).
export AWS_RETRY_MODE="${AWS_RETRY_MODE:-standard}" AWS_MAX_ATTEMPTS="${AWS_MAX_ATTEMPTS:-8}"
RETRY_ATTEMPTS="${GKOI_RETRY_ATTEMPTS:-5}" # per step; the delay doubles from RETRY_DELAY, capped at 120 s
RETRY_DELAY="${GKOI_RETRY_DELAY:-5}"
retry() { # LABEL CMD… → 0 as soon as CMD succeeds; else, after RETRY_ATTEMPTS tries, a FAILED line and 1. The LABEL is
  # what is logged (never the command line: a caller may pass a secret in it). CMD may be a function: errexit does not
  # apply inside it here, so such a function must return its own failures.
  local label="$1" i rc d="$RETRY_DELAY"; shift
  for ((i = 1; ; i++)); do
    "$@" && return 0
    rc=$?
    if [ "$i" -ge "$RETRY_ATTEMPTS" ]; then
      printf '%s: FAILED: %s — gave up after %d attempts (last exit %d)\n' "${GKOI_MEDIA_WHO:-gkoi-media}" "$label" "$i" "$rc" >&2
      return 1
    fi
    warn "$label failed (attempt $i/$RETRY_ATTEMPTS, exit $rc) — retrying in ${d}s"
    sleep "$d"; d=$((d * 2 > 120 ? 120 : d * 2))
  done
}

# curl for downloads: its own retries on EVERY error (resets, 5xx, timeouts), bounded connect / total time.
CURL_NET=(--retry 5 --retry-all-errors --retry-delay 5 --connect-timeout 20 --max-time 600)
fetch() { retry "download $1" curl -fsSL "${CURL_NET[@]}" -o "$2" "$1"; } # URL OUT (public URLs only)

# apt: the box-wide retry / timeout / lock settings (also for anything else that runs apt here), and ONE step for
# "update + install" so a mirror 5xx mid-install retries the whole thing. An interrupted dpkg is repaired first.
APT_NET_CONF=/etc/apt/apt.conf.d/80-gkoi-network
apt_net_conf() {
  local want; want="$(printf '%s\n' '// Written by the GKOI box bootstrap: transient mirror errors are retried (2026-12-12).' \
    'Acquire::Retries "5";' 'Acquire::http::Timeout "30";' 'Acquire::https::Timeout "30";' 'DPkg::Lock::Timeout "600";')"
  [ "$(cat "$APT_NET_CONF" 2>/dev/null)" = "$want" ] || printf '%s\n' "$want" > "$APT_NET_CONF"
}
apt_once() { # apt-get ARGS… once (noninteractive, waits for the dpkg lock: unattended-upgrades runs at first boot)
  dpkg --configure -a >/dev/null 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 -o Acquire::Retries=5 "$@"
}
apt_update_install() { # ARGS… (install's) → 0 = installed. A failed index download is retried as part of the step only
  # when the install then fails (a stale or missing list) — a flaky unrelated index alone does not fail the box.
  apt_once update -q --error-on=any || warn "apt-get update: an index did not download — trying the install"
  apt_once install -yq "$@"
}
apt_install() { apt_net_conf; retry "apt-get install $*" apt_update_install "$@"; }

# The ECR login: a fresh token per attempt, piped to docker (the token is never logged or put on a command line).
ecr_login_once() { # REGISTRY REGION
  local pw; pw="$(aws ecr get-login-password --region "$2")" || return 1
  printf '%s' "$pw" | docker login --username AWS --password-stdin "$1" >/dev/null
}
ecr_login() { retry "ECR login to $1" ecr_login_once "$1" "$2"; }

# ---- tools without the snap store (2026-11-11: api.snapcraft.io unreachable from a new ap-northeast-1 box for 15+ min;
# flaky for two game boxes the same day). Snap first with three short tries, then a fallback that needs no snap.
# Pinned AWS CLI v2 zip: version + sha256 (the sha256 of the file whose PGP signature was verified against the AWS CLI
# Team key FB5D B77F D5C1 18B8 0511 ADA8 A631 0ACC 4672 475C on 2026-11-11). Bump both together.
AWSCLI_VERSION=2.39.7
AWSCLI_SHA256=707a900fde102f486d92e79f979493c747f475b9e2b94f2a42687d5d95129fb7

SNAP_STORE_DOWN=0
snap_try() { # snap ARGS… → 0 when one of three short attempts succeeds (each capped at 90 s). After three failures the
  # store counts as down for the rest of this run: later snap_try calls fail at once (no 5 minutes per tool).
  have snap || return 1
  [ "$SNAP_STORE_DOWN" -eq 0 ] || return 1
  local i
  for i in 1 2 3; do
    timeout 90 snap "$@" && return 0
    warn "snap $* failed (attempt $i/3)"
    [ "$i" -lt 3 ] && sleep $((i * 5))
  done
  SNAP_STORE_DOWN=1
  return 1
}

ensure_aws_cli() { # an `aws` that runs: as it is, else the snap, else the pinned zip into /usr/local (needs curl + unzip)
  if have aws && aws --version >/dev/null 2>&1; then return 0; fi
  if snap_try install aws-cli --classic; then hash -r; if have aws && aws --version >/dev/null 2>&1; then return 0; fi; fi
  say "aws cli: no snap — installing $AWSCLI_VERSION from awscli.amazonaws.com (sha256 pinned)"
  have unzip || die "aws cli fallback: unzip is not installed"
  local d; d="$(mktemp -d)"
  fetch "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-$AWSCLI_VERSION.zip" "$d/awscli.zip" \
    || { rm -rf "$d"; die "cannot download the AWS CLI $AWSCLI_VERSION"; }
  echo "$AWSCLI_SHA256  $d/awscli.zip" | sha256sum -c --quiet - || { rm -rf "$d"; die "the AWS CLI zip does not match its pinned sha256"; }
  unzip -q "$d/awscli.zip" -d "$d" || { rm -rf "$d"; die "cannot unzip the AWS CLI"; }
  "$d/aws/install" --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update >/dev/null || { rm -rf "$d"; die "the AWS CLI installer failed"; }
  rm -rf "$d"; hash -r
  aws --version >/dev/null 2>&1 || die "the AWS CLI does not run after its install"
  say "aws cli: $(aws --version 2>&1)"
}

ssm_agent_active() { # the SSM agent of Canonical's AMI (snap) or a deb/rpm install
  systemctl is-active --quiet snap.amazon-ssm-agent.amazon-ssm-agent.service 2>/dev/null \
    || systemctl is-active --quiet amazon-ssm-agent.service 2>/dev/null
}

# certbot + the Route 53 plugin: the snap, else Ubuntu's own packages (noble universe: certbot + python3-certbot-dns-route53
# 2.9.0, renewal by certbot.timer), else a venv in /opt/certbot (renewal by gkoi-certbot-renew.timer, written here). Every
# variant reads /etc/letsencrypt and runs /etc/letsencrypt/renewal-hooks/deploy/* on a renewal (cert-hook.sh).
CERTBOT_PIP_VERSION=5.10.0 # the venv variant only (PyPI, 2026-11-11); the snap and the package bring their own
certbot_ok() { have certbot && certbot plugins --text 2>/dev/null | grep -q '^\* dns-route53'; }

certbot_kind() { # snap | apt | venv | none (what /usr/bin/certbot or the PATH's certbot is)
  if [ -x /snap/bin/certbot ] && snap list certbot >/dev/null 2>&1; then echo snap
  elif dpkg -s certbot >/dev/null 2>&1; then echo apt
  elif [ -x /opt/certbot/bin/certbot ]; then echo venv
  else echo none; fi
}

certbot_renew_timer() { # the timer that renews this box's certificates
  case "$(certbot_kind)" in
    snap) echo snap.certbot.renew.timer ;; apt) echo certbot.timer ;; venv) echo gkoi-certbot-renew.timer ;; *) echo none ;;
  esac
}

ensure_certbot() {
  certbot_ok && return 0
  if snap_try install certbot --classic; then
    [ -e /usr/bin/certbot ] || ln -s /snap/bin/certbot /usr/bin/certbot
    [ "$(snap get certbot trust-plugin-with-root 2>/dev/null)" = ok ] || snap set certbot trust-plugin-with-root=ok
    snap list certbot-dns-route53 >/dev/null 2>&1 || snap_try install certbot-dns-route53 || true
    snap connect certbot:plugin certbot-dns-route53 2>/dev/null || true
    hash -r; certbot_ok && return 0
  fi
  # A half-installed snap (certbot without its plugin) would shadow the packages below (/snap/bin is first on PATH).
  if snap list certbot >/dev/null 2>&1; then
    warn "certbot: the snap has no dns-route53 plugin — removing it for the packaged certbot"
    snap remove certbot >/dev/null 2>&1 || warn "snap remove certbot failed"
    [ -L /usr/bin/certbot ] && [ "$(readlink /usr/bin/certbot)" = /snap/bin/certbot ] && rm -f /usr/bin/certbot
  fi
  say "certbot: no snap — Ubuntu's certbot + python3-certbot-dns-route53"
  if apt_install --no-install-recommends certbot python3-certbot-dns-route53; then
    systemctl enable --now certbot.timer >/dev/null 2>&1 || warn "certbot.timer not enabled"
    hash -r; certbot_ok && return 0
  fi
  say "certbot: no package — a venv in /opt/certbot (PyPI)"
  apt_install --no-install-recommends python3-venv || die "certbot: apt-get install python3-venv failed"
  [ -x /opt/certbot/bin/python ] || python3 -m venv /opt/certbot || die "certbot: python3 -m venv failed"
  retry "pip install certbot" /opt/certbot/bin/pip install -q --retries 10 --timeout 30 \
    "certbot==$CERTBOT_PIP_VERSION" "certbot-dns-route53==$CERTBOT_PIP_VERSION" || die "certbot: pip install failed"
  ln -sfn /opt/certbot/bin/certbot /usr/local/bin/certbot
  write_certbot_venv_timer
  hash -r; certbot_ok || die "certbot: no variant with the dns-route53 plugin works"
}

write_certbot_venv_timer() { # the snap / the package bring their own timer; the venv gets this one (twice a day, as theirs)
  local u=/etc/systemd/system/gkoi-certbot-renew
  printf '%s\n' '[Unit]' 'Description=certbot renew (the /opt/certbot venv; GKOI box)' '[Service]' 'Type=oneshot' \
    'ExecStart=/opt/certbot/bin/certbot -q renew' > "$u.service.new"
  printf '%s\n' '[Unit]' 'Description=certbot renew twice a day (the /opt/certbot venv; GKOI box)' '[Timer]' \
    'OnCalendar=*-*-* 00,12:00:00' 'RandomizedDelaySec=43200' 'Persistent=true' '[Install]' 'WantedBy=timers.target' > "$u.timer.new"
  mv "$u.service.new" "$u.service"; mv "$u.timer.new" "$u.timer"
  systemctl daemon-reload || warn "systemctl daemon-reload failed"
  systemctl enable --now gkoi-certbot-renew.timer >/dev/null 2>&1 || warn "gkoi-certbot-renew.timer not enabled"
}

# ---- the config ----------------------------------------------------------------------------------------------
cfg() { jq -er "$1" "$CFG"; }            # a required value (fails on null / missing)
cfg_or() { jq -r "($1) // \"$2\"" "$CFG"; } # with a default

# ---- IMDSv2 ----------------------------------------------------------------------------------------------------
IMDS=http://169.254.169.254/latest
imds_token() { curl -fsS --max-time 2 -X PUT "$IMDS/api/token" -H 'X-aws-ec2-metadata-token-ttl-seconds: 120' 2>/dev/null; }
imds() { local t; t="$(imds_token)" || return 1; curl -fsS --max-time 2 -H "X-aws-ec2-metadata-token: $t" "$IMDS/$1" 2>/dev/null; }
instance_id() { imds meta-data/instance-id; }
private_ip() { imds meta-data/local-ipv4; }
public_ip() { imds meta-data/public-ipv4 || true; }
own_region() { imds meta-data/placement/region; }

# The box id in the engine's pool registry (MEDIA_BOX_ID, ≤ 48 of [A-Za-z0-9._-]): <slug>-<instance id without "i-">.
# One per INSTANCE on purpose: a replacement box never inherits a departed box's pool ids (the engine re-claims or ends
# that box's sessions — SPEC-PLATFORM-AWS-READY-V1 A2/A4), and the relay queue relay-box-<id> is the box's own.
box_id() { local iid; iid="$(instance_id)" || return 1; printf '%s-%s' "$(cfg .key)" "${iid#i-}"; }

# ---- the compose project ----------------------------------------------------------------------------------------
compose() { docker compose -p "$PROJECT" -f "$COMPOSE_FILE" "$@"; }
container_of() { docker ps -q --filter "label=com.docker.compose.project=$PROJECT" --filter "label=com.docker.compose.service=$1" | head -1; }

# The agent's loopback endpoint (media-agent/src/health.ts): GET|POST|DELETE /drain → {box,draining,idle,sessions,recordings,builds}
agent_call() { # METHOD PATH → body on stdout; non-zero when the agent is not running or answers non-2xx
  local c; c="$(container_of media-agent)"; [ -n "$c" ] || return 1
  docker exec "$c" node -e "fetch('http://127.0.0.1:3002'+process.argv[2],{method:process.argv[1]}).then(async r=>{process.stdout.write(await r.text());process.exit(r.ok?0:1)}).catch(()=>process.exit(1))" "$1" "$2"
}

# 0 = the box holds nothing (no agent running, or the agent reports idle); 1 = busy (sessions / recordings / builds).
box_idle() {
  local c body; c="$(container_of media-agent)"
  [ -n "$c" ] || return 0
  body="$(agent_call GET /drain)" || { warn "the media agent does not answer /drain: treating the box as BUSY"; return 1; }
  [ "$(printf '%s' "$body" | jq -r '.idle')" = true ]
}

box_report() { agent_call GET /drain 2>/dev/null || printf '{"agent":"not running"}'; }

# ---- address slots (SPEC-MEDIA-MULTI-SERVER-V1; config .slots, present only when the region has max_boxes > 1) ---------
SLOT_FILE="$STATE/slot"
slot_mode() { jq -e '(.slots // []) | length > 0' "$CFG" >/dev/null 2>&1; }

own_slot() { # → this box's slot number: the slot whose EIP IMDS shows, else the one phase eip recorded
  local ip k
  ip="$(public_ip)"
  if [ -n "$ip" ] && k="$(jq -er --arg ip "$ip" '.slots[] | select(.public_ip == $ip) | .slot' "$CFG" 2>/dev/null)"; then
    printf '%s\n' "$k"; return 0
  fi
  [ -s "$SLOT_FILE" ] || return 1
  k="$(cat "$SLOT_FILE")"
  jq -e --argjson k "$k" 'any(.slots[]; .slot == $k)' "$CFG" >/dev/null 2>&1 || return 1
  printf '%s\n' "$k"
}

slot_host() { jq -er --argjson k "$1" '.slots[] | select(.slot == $k) | .host' "$CFG"; } # SLOT → its static name

# The host's primary interface (the default route's): its sysfs statistics feed the agent's txMbps / rxMbps.
primary_if() { ip -o route show default 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); exit } }'; }

# ---- the certificate cache (config .cert_cache: the region's bucket; one object per slot lineage) ------------------
LE=/etc/letsencrypt
cert_cache_uri() { printf 's3://%s/%s%s.tgz' "$(cfg .cert_cache.bucket)" "$(cfg .cert_cache.prefix)" "$1"; }

cert_cache_save() { # LINEAGE → its live/archive/renewal files + the ACME account its renewal uses, to the cache (SSE)
  local lin="$1" acct paths=() a tmp rc=0
  [ -s "$LE/renewal/$lin.conf" ] || { warn "cert cache: no renewal config for $lin — not saved"; return 1; }
  acct="$(sed -n 's/^account *= *//p' "$LE/renewal/$lin.conf" | head -1)"
  paths=("live/$lin" "archive/$lin" "renewal/$lin.conf")
  if [ -n "$acct" ]; then
    while IFS= read -r a; do paths+=("$a"); done < <(cd "$LE" && find accounts -mindepth 3 -maxdepth 4 -type d -name "$acct" 2>/dev/null)
  fi
  tmp="$(mktemp --suffix .tgz)"
  tar -C "$LE" -czf "$tmp" "${paths[@]}" || { rm -f "$tmp"; warn "cert cache: cannot pack $lin"; return 1; }
  aws s3 cp --only-show-errors --region "$(cfg .cert_cache.region)" --sse AES256 "$tmp" "$(cert_cache_uri "$lin")" || rc=1
  rm -f "$tmp"
  if [ $rc -eq 0 ]; then say "cert cache: $lin saved"; else warn "cert cache: upload of $lin failed (the next box of this slot issues anew)"; fi
  return $rc
}

cert_cache_restore() { # LINEAGE → 0 = restored from the cache (unexpired); 1 = no usable cached copy (the caller issues)
  local lin="$1" tmp m bad=""
  tmp="$(mktemp --suffix .tgz)"
  if ! aws s3 cp --only-show-errors --region "$(cfg .cert_cache.region)" "$(cert_cache_uri "$lin")" "$tmp" 2>/dev/null; then
    rm -f "$tmp"; say "cert cache: no cached lineage $lin"; return 1
  fi
  # Only this lineage's own paths and an ACME account — never anything else under /etc/letsencrypt (or outside it).
  while IFS= read -r m; do
    case "$m" in
      live/|archive/|renewal/|live/"$lin"|live/"$lin"/*|archive/"$lin"|archive/"$lin"/*|renewal/"$lin".conf|accounts|accounts/*) ;;
      *) bad+=" $m" ;;
    esac
    case "$m" in *..*|/*) bad+=" $m" ;; esac
  done < <(tar -tzf "$tmp" 2>/dev/null || echo "<unreadable>")
  if [ -n "$bad" ]; then rm -f "$tmp"; warn "cert cache: $lin holds unexpected paths:$bad — ignored"; return 1; fi
  install -d -m 0755 "$LE"
  tar -C "$LE" -xzf "$tmp" --skip-old-files || { rm -f "$tmp"; warn "cert cache: cannot unpack $lin"; return 1; }
  rm -f "$tmp"
  if ! openssl x509 -checkend 0 -noout -in "$LE/live/$lin/cert.pem" >/dev/null 2>&1; then
    warn "cert cache: the cached $lin is expired or unreadable"; return 1
  fi
  say "cert cache: $lin restored"
}

# ---- autoscaling (SPEC-MEDIA-AUTOSCALING-AWS-V1; config .autoscale, present only when the region's max_size > 1) -------
# The ASG's launch hook (`ready`, default ABANDON) holds every launch — cold, into the warm pool, out of the warm pool —
# until the box completes it. State files: warm-ready = the warm init finished (compose pulled, not started);
# in-service = the box completed `ready` as an in-service box (a later reboot / roll / hand apply is not a launch).
WARM_READY="$STATE/warm-ready"
IN_SERVICE_MARK="$STATE/in-service"
autoscale_mode() { jq -e '(.autoscale // null) | type == "object"' "$CFG" >/dev/null 2>&1; }
lifecycle_target() { imds meta-data/autoscaling/target-lifecycle-state; } # InService | Warmed:Stopped | Terminated …

complete_ready_hook() { # RESULT (CONTINUE | ABANDON) → the launch hook completed for this instance
  local region iid asg hook
  region="$(own_region)"; iid="$(instance_id)"; asg="$(cfg .autoscale.asg_name)"; hook="$(cfg .autoscale.launch_hook)"
  if aws autoscaling complete-lifecycle-action --region "$region" --auto-scaling-group-name "$asg" \
    --lifecycle-hook-name "$hook" --instance-id "$iid" --lifecycle-action-result "$1" >/dev/null; then
    say "ready: launch hook '$hook' completed ($1)"
  else
    warn "ready: complete-lifecycle-action $1 failed (no pending launch action, or the call failed — the hook times out to ABANDON)"
    return 1
  fi
}

ready_hook_heartbeat() { # renew the launch hook's heartbeat (a warm box waiting for a free address slot)
  aws autoscaling record-lifecycle-action-heartbeat --region "$(own_region)" --auto-scaling-group-name "$(cfg .autoscale.asg_name)" \
    --lifecycle-hook-name "$(cfg .autoscale.launch_hook)" --instance-id "$(instance_id)" >/dev/null 2>&1 \
    || warn "ready: heartbeat failed"
}
