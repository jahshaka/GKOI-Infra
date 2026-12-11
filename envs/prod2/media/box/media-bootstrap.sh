#!/bin/bash
# media-bootstrap.sh — make an Ubuntu 24.04 EC2 instance a GKOI media box (envs/prod2/media; PLAN-AWS-MIGRATION-PROD2-V1
# P5), modelled on ops/warroom-game/bootstrap.sh. Idempotent: every phase looks first and changes only what differs, so
# the same command serves a fresh ASG instance (user-data), an existing box (by hand over SSM) and roll.sh.
#
#   media-bootstrap.sh apply [--only P[,P…]]   as root: run the phases in order (default: all)
#   media-bootstrap.sh check                   read-only: is this box set up and serving? exit 0 = yes, 1 = something is not
#   media-bootstrap.sh render                  print the compose file it would run (secrets are in env files, never printed)
#   media-bootstrap.sh resume                  as root, at boot (gkoi-media-resume.service; autoscaled boxes only): a box
#                                              leaving the warm pool joins (see "Autoscaling" below)
#
# Autoscaling (config .autoscale — the region's max_size > 1; SPEC-MEDIA-AUTOSCALING-AWS-V1 §2.3 / I3). Absent = none of
# this runs. The ASG's launch hook `ready` holds each launch until the box completes it:
#   warm init  (IMDS target Warmed:*): every phase, but compose only renders + pulls (no `up`); writes warm-ready;
#              completes `ready` CONTINUE — the ASG then stops the box in its address slot
#   resume     (the next boot, target InService, gkoi-media-resume.service): apply --only config,eip,certs,env,compose,
#              lifecycle (the current release), then `check`: 0 → CONTINUE, else ABANDON (the ASG replaces the box).
#              A box whose warm init never finished (no warm-ready) runs the full apply instead
#   cold       (target InService at the first boot): user-data's apply as today, then `check` and the same completion
#   Each writes in-service on CONTINUE as an in-service box: a later reboot / roll / hand apply is not a launch.
#   phase eip: no free slot while the launch is pending (a draining box still holds one) → wait (60 s steps, heartbeating
#   `ready`), up to drain_max_minutes + 30, instead of failing at once.
#
# The phases, in order:
#   resume     autoscaled boxes: gkoi-media-resume.service (oneshot at boot → `resume`); FIRST, so a warm box stopped
#              in the middle of its init still resumes. Not autoscaled: nothing (a leftover unit is removed)
#   packages   apt basics, Docker CE + compose (key fingerprint pinned), the AWS CLI (snap, else the pinned v2 zip),
#              certbot + dns-route53 (snap, else Ubuntu's packages, else a venv), UTC, chrony on the Amazon Time Sync
#              Service; the SSM agent (snap, preinstalled on Canonical's AMI) running
#   config     the SSM parameter → /etc/gkoi-media/config.json; the box bundle (every file sha256-checked; a changed
#              media-bootstrap.sh re-executes itself); the engine release's own config files (pool.yml, the pool and
#              media-origin entrypoints, the origin template) out of its source.zip, checked against releases/mikaido.json
#   eip        the region's Elastic IP onto THIS instance (refused while another instance holds it, unless
#              GKOI_MEDIA_TAKE_EIP=1) — before anything registers: the stream host resolves to it. With address SLOTS
#              (config .slots, max_boxes > 1): the FIRST FREE slot, associated WITHOUT --allow-reassociation (a slot
#              another box took meanwhile is refused by EC2, never taken) — a lost race tries the next slot
#   sysctl     /etc/sysctl.d/90-gkoi-media.conf: the live box's tuning (conntrack, neighbour table, swappiness,
#              max_map_count) + the UDP socket buffer ceilings for WebRTC ICE + network-burst smoothing (operator
#              2026-12-07): default qdisc fq + TCP BBR (tcp_bbr / sch_fq loaded now and at every boot), the primary
#              NIC re-rooted onto fq per queue (only while the box is idle; a boot gets it from sysctl.d by itself).
#              With config .fq_flow_maxrate_mbit (absent = off, the default): ONE fq root with that per-flow maxrate
#              instead, re-applied at every boot by gkoi-media-pacing.service
#   docker     /etc/docker/daemon.json (json-file logs, rotated; live-restore so a dockerd restart keeps the streams)
#   cloudwatch the CloudWatch agent (package signature checked against the pinned key): container logs, syslog, this log,
#              certbot → /gkoi/prod2/media/<key>/*; cpu / mem / disk / net → GKOI/Media by AutoScalingGroupName
#   certs      Let's Encrypt by DNS-01 through Route 53 with the INSTANCE ROLE, one lineage per name in cert_hosts
#              (/etc/letsencrypt/live/<host>/ — the pools' RTMPS and the media origin read exactly that path); the
#              deploy hook (cert-hook.sh) + the hourly retry timer for a pool restart deferred by live sessions.
#              A lineage with extra names in the config's cert_sans (1.1.8: the stream host + the automatic name) is
#              checked by its certificate's NAME SET, not by the file: a different set is re-issued (--expand) and
#              cert-hook.sh restarts the pools / reloads the origin that read it (pools only while the box is idle).
#              With slots: ONE lineage named for the slot (slot name + stream host + origin host + cert_sans), restored
#              from the region's certificate cache (S3) when there is one, issued once when there is not, renewed only
#              within 30 days of expiry, written back after an issue / renewal; the origin host's path links to it
#   env        the secrets (Secrets Manager, us-west-2) → /etc/gkoi-media/{agent,pool,origin}.env (0600, root); the
#              box-local resolver secret (generated once); MEDIA_BOX_ID + MEDIA_BOX_INSTANCES from IMDS
#   compose    the compose file → /opt/gkoi-media/run/compose.yml; ECR login; pull by digest; up -d; wait healthy.
#              REFUSED while the box holds sessions / recordings / builds unless GKOI_MEDIA_FORCE=1 (roll.sh drains first)
#   lifecycle  gkoi-media-lifecycle.service (lifecycle-watch.sh: the ASG terminate hook → drain → complete)
#
# Nothing here prints a secret. Logs: /var/log/gkoi-media-bootstrap.log (user-data) → CloudWatch …/bootstrap.
set -euo pipefail
# SSM Run Command starts with no HOME and the agent's snap directory as cwd; the aws CLI and docker want both sane.
export HOME="${HOME:-/root}"; cd /
GKOI_MEDIA_WHO=media-bootstrap
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=media-lib.sh
. "$HERE/media-lib.sh"

PHASES=(resume packages config eip sysctl docker cloudwatch certs env compose lifecycle)
RESUME_UNIT=/etc/systemd/system/gkoi-media-resume.service
DOCKER_KEY_FPR=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
CWAGENT_KEY_FPR=937616F3450B7D806CBD9725D58167303B789C72
CW_CTL=/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl
CW_CONF=/opt/aws/amazon-cloudwatch-agent/etc/gkoi-media.json
SYSCTL_CONF=/etc/sysctl.d/90-gkoi-media.conf
PACING_MODULES=(tcp_bbr sch_fq)
PACING_UNIT=/etc/systemd/system/gkoi-media-pacing.service
# (every apt-get waits up to 10 min for the dpkg lock: unattended-upgrades also runs at first boot)
APT_PKGS=(ca-certificates curl gnupg jq unzip chrony rsync openssl unattended-upgrades iproute2 kmod)
ENGINE_FILES=(infra/mediamtx/pool.yml infra/mediamtx/pool-entrypoint.sh infra/nginx/media-live-origin-entrypoint.sh infra/nginx/media-live-origin.conf.template)

install_if_changed() { # src dst mode → 0 = written, 1 = unchanged
  if [ -e "$2" ] && cmp -s "$1" "$2"; then return 1; fi
  install -D -m "$3" -o root -g root "$1" "$2" || die "cannot install $2"
  say "wrote $2"; return 0
}

need_root() { [ "$(id -u)" -eq 0 ] || die "run as root (sudo / SSM)"; }
write_file() { # MODE DST < content → 0 = written, 1 = unchanged
  local tmp rc=1; tmp="$(mktemp)"; cat > "$tmp"
  install_if_changed "$tmp" "$2" "$1" && rc=0
  rm -f "$tmp"; return $rc
}

# =====================================================================================================================
phase_packages() {
  local missing=() p
  for p in "${APT_PKGS[@]}"; do dpkg -s "$p" >/dev/null 2>&1 || missing+=("$p"); done
  if [ ${#missing[@]} -gt 0 ]; then
    say "apt: installing ${missing[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 update -q || die "apt-get update failed"
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -yq --no-install-recommends "${missing[@]}" || die "apt-get install failed"
  fi

  if ! docker compose version >/dev/null 2>&1; then
    local k=/etc/apt/keyrings/docker.asc tmp fpr codename
    tmp="$(mktemp)"; curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o "$tmp" || die "cannot fetch Docker's apt key"
    fpr="$(gpg --show-keys --with-colons "$tmp" 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')"
    [ "$fpr" = "$DOCKER_KEY_FPR" ] || { rm -f "$tmp"; die "Docker's apt key fingerprint is '$fpr', not the pinned $DOCKER_KEY_FPR"; }
    install -D -m 0644 "$tmp" "$k" && rm -f "$tmp"
    # shellcheck disable=SC1091
    codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
    printf 'deb [arch=%s signed-by=%s] https://download.docker.com/linux/ubuntu %s stable\n' \
      "$(dpkg --print-architecture)" "$k" "$codename" > /etc/apt/sources.list.d/docker.list
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 update -q || die "apt-get update (docker) failed"
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -yq docker-ce docker-ce-cli containerd.io docker-compose-plugin \
      || die "Docker install failed"
    systemctl enable --now docker.service || die "cannot start docker"
  fi
  say "docker: $(docker --version) + compose $(docker compose version --short)"

  # The snap store is optional (media-lib.sh): snap first with short retries, then the pinned AWS CLI zip / Ubuntu's
  # certbot packages / a certbot venv. The SSM agent is Canonical's preinstalled snap: only started if it is not running.
  ensure_aws_cli
  ensure_certbot
  say "certbot: $(certbot --version 2>&1 | tail -1) ($(certbot_kind)) with dns-route53, renewed by $(certbot_renew_timer)"
  if ! ssm_agent_active; then
    if snap list amazon-ssm-agent >/dev/null 2>&1; then snap start --enable amazon-ssm-agent || warn "cannot start the SSM agent"
    else snap_try install amazon-ssm-agent --classic || warn "no SSM agent (snap store unreachable): the box works, but no SSM access"; fi
  fi

  [ "$(timedatectl show -p Timezone --value 2>/dev/null)" = UTC ] || timedatectl set-timezone UTC
  local tmp; tmp="$(mktemp)"
  printf '# Written by media-bootstrap.sh: the Amazon Time Sync Service (link-local, every EC2 instance)\nserver 169.254.169.123 prefer iburst minpoll 4 maxpoll 4\n' > "$tmp"
  if install_if_changed "$tmp" /etc/chrony/sources.d/amazon-time-sync.sources 0644; then
    systemctl restart chrony.service || warn "chrony did not restart"
  fi
  rm -f "$tmp"
  systemctl enable --now unattended-upgrades.service >/dev/null 2>&1 || warn "unattended-upgrades not enabled"
}

# =====================================================================================================================
phase_config() {
  local region key param tmp
  region="$(own_region)" || die "no region from IMDS"
  key="$(cfg .key)" || die "no key in $CFG (the user-data writes the first copy)"
  param="/gkoi/prod2/media/$key/config"
  tmp="$(mktemp)"
  # Captured, not redirected: under SSM Run Command (no HOME, the agent's snap cwd) the snap aws CLI wrote NOTHING to
  # a redirected temp file and still exited 0 (2026-11-11); a pipe / capture is reliable.
  local val
  val="$(aws ssm get-parameter --region "$region" --name "$param" --query Parameter.Value --output text)" \
    || { rm -f "$tmp"; die "cannot read $param"; }
  printf '%s\n' "$val" > "$tmp"
  jq -e '.v == 1 and (.key | type == "string")' "$tmp" >/dev/null || { rm -f "$tmp"; die "$param is not a v1 media box config"; }
  install_if_changed "$tmp" "$CFG" 0644 || say "config: $param unchanged"
  rm -f "$tmp"

  # The box bundle: download what differs, check, install. A changed media-bootstrap.sh re-executes the run.
  local bucket bregion prefix f sha self_changed=0 have_sha
  bucket="$(cfg .bundle.bucket)"; bregion="$(cfg .bundle.region)"; prefix="$(cfg .bundle.prefix)"
  while read -r f sha; do
    [[ "$f" =~ ^[A-Za-z0-9._-]+$ ]] || die "bundle file name '$f' is not plain"
    have_sha="$( [ -f "$TOOL/$f" ] && sha256sum "$TOOL/$f" | cut -d' ' -f1 || true)"
    [ "$have_sha" = "$sha" ] && continue
    aws s3 cp --only-show-errors --region "$bregion" "s3://$bucket/$prefix$f" "$TOOL/$f.new" || die "cannot download $prefix$f"
    echo "$sha  $TOOL/$f.new" | sha256sum -c --quiet - || { rm -f "$TOOL/$f.new"; die "$f: sha256 mismatch"; }
    case "$f" in *.sh) chmod 0755 "$TOOL/$f.new" ;; *) chmod 0644 "$TOOL/$f.new" ;; esac
    mv "$TOOL/$f.new" "$TOOL/$f"
    say "bundle: $f updated"
    [ "$f" = media-bootstrap.sh ] && self_changed=1
  done < <(jq -r '.bundle.files | to_entries[] | "\(.key) \(.value)"' "$CFG")
  if [ $self_changed -eq 1 ] && [ -z "${GKOI_MEDIA_REEXEC:-}" ]; then
    say "bundle: media-bootstrap.sh changed — re-executing"
    GKOI_MEDIA_REEXEC=1 exec "$TOOL/media-bootstrap.sh" "${ORIG_ARGS[@]}"
  fi

  # The engine release's config files (compose.engine.yml bind-mounts them from the repo; here: from its source.zip).
  local tag uri want dir zip got p
  tag="$(cfg .engine_source.tag)"; uri="$(cfg .engine_source.s3_uri)"; want="$(cfg .engine_source.sha256)"
  [[ "$tag" =~ ^[A-Za-z0-9._-]+$ ]] || die "engine tag '$tag' is not plain"
  dir="$TOOL/engine/$tag"
  if [ ! -f "$dir/.ok" ]; then
    zip="$(mktemp --suffix .zip)"
    aws s3 cp --only-show-errors --region us-west-2 "$uri" "$zip" || { rm -f "$zip"; die "cannot download $uri"; }
    got="$(sha256sum "$zip" | cut -d' ' -f1)"
    [ "$got" = "$want" ] || { rm -f "$zip"; die "engine source.zip sha256 is $got, releases/mikaido.json says $want"; }
    rm -rf "$dir.tmp"; mkdir -p "$dir.tmp"
    unzip -q "$zip" "${ENGINE_FILES[@]}" -d "$dir.tmp" || { rm -f "$zip"; die "source.zip lacks one of: ${ENGINE_FILES[*]}"; }
    rm -f "$zip"
    for p in "${ENGINE_FILES[@]}"; do [ -s "$dir.tmp/$p" ] || die "engine file $p is empty"; done
    chmod -R a+rX "$dir.tmp"; touch "$dir.tmp/.ok"
    rm -rf "$dir"; mv "$dir.tmp" "$dir"
    say "engine: $tag config files from $uri (sha256 ok)"
  fi
  ln -sfn "$dir" "$TOOL/engine/current"
}

# =====================================================================================================================
phase_eip_slots() { # SPEC-MEDIA-MULTI-SERVER-V1 §2.1: claim the first free address slot
  local iid region k waited=0 max_wait
  iid="$(instance_id)" || die "no instance id from IMDS"; region="$(own_region)"
  if k="$(own_slot)" && [ "$(public_ip)" = "$(jq -r --argjson k "$k" '.slots[] | select(.slot == $k) | .public_ip' "$CFG")" ]; then
    printf '%s\n' "$k" > "$SLOT_FILE"; say "eip: slot $k ($(public_ip)) is this box's"; return 0
  fi
  eip_claim_slot "$iid" "$region" && return 0
  # SPEC-MEDIA-AUTOSCALING-AWS-V1 §2.3: while a box drains it still holds its slot, and the warm pool may launch one box
  # too many — a box whose launch is still pending WAITS for the slot (heartbeating `ready`) instead of failing.
  if autoscale_mode && [ ! -e "$IN_SERVICE_MARK" ]; then
    max_wait=$(($(cfg_or .drain_max_minutes 120) + 30))
    while [ "$waited" -lt "$max_wait" ]; do
      say "eip: no free address slot yet (a draining box still holds one) — waiting ($waited/$max_wait min, target $(lifecycle_target || echo '?'))"
      ready_hook_heartbeat
      sleep "${GKOI_MEDIA_SLOT_WAIT:-60}"; waited=$((waited + 1))
      eip_claim_slot "$iid" "$region" && return 0
    done
    die "eip: no free address slot after $max_wait minutes ($(jq -r '[.slots[].slot] | map(tostring) | join(", ")' "$CFG") all held)"
  fi
  die "eip: no free address slot ($(jq -r '[.slots[].slot] | map(tostring) | join(", ")' "$CFG") all held) — the ASG max must not exceed max_boxes"
}

eip_claim_slot() { # IID REGION → 0 = a slot claimed (SLOT_FILE written), 1 = none free right now
  local iid="$1" region="$2" k alloc ip holder i
  while IFS=$'\t' read -r k alloc ip; do
    holder="$(aws ec2 describe-addresses --region "$region" --allocation-ids "$alloc" --query 'Addresses[0].InstanceId' --output text 2>/dev/null)" \
      || { warn "eip: cannot read slot $k ($alloc) — trying the next"; continue; }
    if [ -n "$holder" ] && [ "$holder" != None ] && [ "$holder" != "$iid" ]; then say "eip: slot $k ($ip) is held by $holder"; continue; fi
    if [ "$holder" != "$iid" ]; then
      # NO --allow-reassociation: if another box associated this slot since the read, EC2 refuses — we never take it.
      if ! aws ec2 associate-address --region "$region" --allocation-id "$alloc" --instance-id "$iid" >/dev/null 2>&1; then
        say "eip: slot $k ($ip) was taken meanwhile (or the call failed) — trying the next"; continue
      fi
    fi
    printf '%s\n' "$k" > "$SLOT_FILE"
    for i in $(seq 1 30); do [ "$(public_ip)" = "$ip" ] && break; sleep "${GKOI_MEDIA_EIP_POLL:-2}"; done
    [ "$(public_ip)" = "$ip" ] || warn "eip: slot $k associated, but IMDS still shows $(public_ip)"
    say "eip: slot $k $ip → $iid"; return 0
  done < <(jq -r '.slots | sort_by(.slot)[] | "\(.slot)\t\(.allocation_id)\t\(.public_ip)"' "$CFG")
  return 1
}

phase_eip() {
  install -d -m 0755 "$STATE"
  if slot_mode; then phase_eip_slots; return; fi
  local alloc want iid region assoc_iid
  alloc="$(cfg .eip_allocation_id)"; want="$(cfg .eip_public_ip)"
  iid="$(instance_id)" || die "no instance id from IMDS"; region="$(own_region)"
  if [ "$(public_ip)" = "$want" ]; then say "eip: $want is this box's"; return 0; fi
  assoc_iid="$(aws ec2 describe-addresses --region "$region" --allocation-ids "$alloc" --query 'Addresses[0].InstanceId' --output text 2>/dev/null || true)"
  if [ -n "$assoc_iid" ] && [ "$assoc_iid" != None ] && [ "$assoc_iid" != "$iid" ] && [ "${GKOI_MEDIA_TAKE_EIP:-}" != 1 ]; then
    die "eip: $want is held by $assoc_iid (a live box?). Drain + stop that box, or re-run with GKOI_MEDIA_TAKE_EIP=1"
  fi
  aws ec2 associate-address --region "$region" --allocation-id "$alloc" --instance-id "$iid" --allow-reassociation >/dev/null \
    || die "eip: associate-address failed"
  local i; for i in $(seq 1 30); do [ "$(public_ip)" = "$want" ] && break; sleep 2; done
  [ "$(public_ip)" = "$want" ] || warn "eip: associated, but IMDS still shows $(public_ip)"
  say "eip: $want → $iid"
}

# =====================================================================================================================
sysctl_render() {
  local udp; udp="$(cfg_or .udp_buffer_bytes 4194304)"
  [[ "$udp" =~ ^[1-9][0-9]*$ ]] || die "udp_buffer_bytes '$udp' is not a positive integer"
  cat <<EOF
# Written by media-bootstrap.sh (phase sysctl). Do not edit: change the stack, re-apply.
# The live Lightsail media box's tuning (2026-11-11) + the UDP ceilings for WebRTC ICE.
net.netfilter.nf_conntrack_max = 1048576
net.ipv4.neigh.default.gc_thresh2 = 15360
net.ipv4.neigh.default.gc_thresh3 = 16384
vm.swappiness = 10
vm.max_map_count = 1048576
net.core.somaxconn = 4096
net.core.rmem_max = $udp
net.core.wmem_max = $udp
# Network-burst smoothing (operator 2026-12-07; MEDIA-BANDWIDTH-OPTIONS-2026-12-07 §4 — AWS: "use the fq qdisc to reduce
# traffic bursts from individual flows"; never instance-wide shaping). fq paces every flow, BBR paces by design. Both
# apply to NEW qdiscs / NEW sockets / NEW container namespaces: phase sysctl re-roots the NIC; a boot does it all.
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
}

phase_sysctl() {
  local tmp kv k v got drift="" m
  modprobe nf_conntrack 2>/dev/null || warn "nf_conntrack not loaded (Docker loads it; the conntrack line applies then)"
  for m in "${PACING_MODULES[@]}"; do modprobe "$m" 2>/dev/null || warn "$m not loaded: the pacing line that needs it stays off"; done
  printf '%s\n' nf_conntrack "${PACING_MODULES[@]}" > /etc/modules-load.d/gkoi-media.conf
  tmp="$(mktemp)"; sysctl_render > "$tmp"
  install_if_changed "$tmp" "$SYSCTL_CONF" 0644 || true
  rm -f "$tmp"
  sysctl --system >/dev/null 2>&1 || warn "sysctl --system reported an error"
  while IFS= read -r kv; do
    case "$kv" in ''|'#'*) continue ;; esac
    k="${kv%% =*}"; v="${kv##*= }"
    got="$(sysctl -n "$k" 2>/dev/null || echo '?')"
    [ "$got" = "$v" ] || drift+=" $k=$got(want $v)"
  done < "$SYSCTL_CONF"
  if [ -z "$drift" ]; then say "sysctl: live"; else warn "sysctl: not live:$drift"; fi
  pacing_apply
}

# ---- pacing: the primary NIC's qdisc (fq per queue, or ONE fq root with a per-flow maxrate) -------------------------
pacing_maxrate() { # → the configured per-flow cap in Mbit/s; 0 = off (the key absent)
  local r; r="$(cfg_or .fq_flow_maxrate_mbit 0)"
  [[ "$r" =~ ^(0|[1-9][0-9]*)$ ]] || die "fq_flow_maxrate_mbit '$r' is not a whole number"
  printf '%s\n' "$r"
}

# NIC → "fq-leaves" (an mq root with fq on every queue, or a plain fq root), "fq-root <rate>" (an fq root with a
# maxrate, in tc's spelling: 300Mbit), or "other" (fq_codel / pfifo_fast / no such NIC …)
pacing_state() {
  local out root
  out="$(tc qdisc show dev "$1" 2>/dev/null)" || { echo other; return 0; }
  root="$(awk '/ root/ { print; exit }' <<< "$out")"
  case "$root" in
    "qdisc fq "*" maxrate "*) echo "fq-root $(sed -n 's/.* maxrate \([^ ]*\).*/\1/p' <<< "$root")" ;;
    "qdisc fq "*) echo fq-leaves ;;
    "qdisc mq "*)
      if awk '$1 == "qdisc" && $2 != "mq" && $2 != "fq" { bad = 1 } $1 == "qdisc" && $2 == "fq" { n++ } END { exit !(n > 0 && !bad) }' <<< "$out"
      then echo fq-leaves; else echo other; fi ;;
    *) echo other ;;
  esac
}

tx_queues() { find "/sys/class/net/$1/queues" -maxdepth 1 -name 'tx-*' 2>/dev/null | wc -l; } # NIC → its TX queue count

pacing_unit() { # RATE → gkoi-media-pacing.service present + enabled (rate > 0: a boot re-applies the maxrate root) or gone (0)
  local u
  if [ "$1" = 0 ]; then
    [ -e "$PACING_UNIT" ] || return 0
    systemctl disable gkoi-media-pacing.service >/dev/null 2>&1 || true
    rm -f "$PACING_UNIT"; systemctl daemon-reload || warn "systemctl daemon-reload failed"
    say "pacing: removed gkoi-media-pacing.service (maxrate off)"; return 0
  fi
  u="$(printf '%s\n' '[Unit]' 'Description=GKOI media box: the per-flow fq maxrate on the primary NIC (media-bootstrap.sh phase sysctl)' \
    'After=network-online.target' 'Wants=network-online.target' '[Service]' 'Type=oneshot' \
    'Environment=GKOI_MEDIA_PACING_AT_BOOT=1' "ExecStart=$TOOL/media-bootstrap.sh apply --only sysctl" \
    '[Install]' 'WantedBy=multi-user.target')"
  if write_file 0644 "$PACING_UNIT" <<< "$u"; then systemctl daemon-reload || warn "systemctl daemon-reload failed"; fi
  systemctl is-enabled --quiet gkoi-media-pacing.service 2>/dev/null || systemctl enable gkoi-media-pacing.service >/dev/null 2>&1 \
    || warn "gkoi-media-pacing.service not enabled: the maxrate is lost at the next reboot (fq + BBR stay)"
}

pacing_apply() {
  local nif rate state n i
  rate="$(pacing_maxrate)" || die "pacing: no usable fq_flow_maxrate_mbit in the config"
  pacing_unit "$rate"
  nif="$(primary_if)"; [ -n "$nif" ] || { warn "pacing: no primary network interface — qdisc left as is"; return 0; }
  state="$(pacing_state "$nif")"
  if [ "$rate" = 0 ] && [ "$state" = fq-leaves ]; then say "pacing: $nif fq, cc $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"; return 0; fi
  if [ "$rate" != 0 ] && [ "${state%% *}" = fq-root ]; then # fq → fq is a CHANGE: nothing queued is dropped, no idle needed
    tc qdisc change dev "$nif" root fq maxrate "${rate}mbit" || warn "pacing: tc change to maxrate ${rate}mbit on $nif failed"
    say "pacing: $nif $(pacing_state "$nif")"; return 0
  fi
  # Re-rooting drops what is queued at that instant: only while the box holds nothing (a fresh box always does) or at
  # boot (gkoi-media-pacing.service: no stream exists yet). A busy box gets it at its next boot / roll.
  if [ "${GKOI_MEDIA_PACING_AT_BOOT:-}" != 1 ] && ! box_idle; then
    warn "pacing: $nif is '$state' and the box is busy — left as is until its next boot / roll"
    return 0
  fi
  if [ "$rate" = 0 ]; then
    tc qdisc replace dev "$nif" root handle 1: mq || { warn "pacing: mq root on $nif failed"; return 0; }
    n="$(tx_queues "$nif")"
    for ((i = 1; i <= n; i++)); do # tc's minor numbers are hex
      tc qdisc replace dev "$nif" parent "1:$(printf '%x' "$i")" fq || warn "pacing: fq on $nif queue $i failed"
    done
  else
    tc qdisc replace dev "$nif" root fq maxrate "${rate}mbit" || { warn "pacing: fq maxrate root on $nif failed"; return 0; }
  fi
  state="$(pacing_state "$nif")"
  case "$rate:$state" in
    0:fq-leaves | [1-9]*:fq-root*) say "pacing: $nif now $state" ;;
    *) warn "pacing: $nif is '$state' after the change" ;;
  esac
}

# =====================================================================================================================
phase_docker() {
  local tmp; tmp="$(mktemp)"
  cat > "$tmp" <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "50m", "max-file": "5" },
  "live-restore": true
}
EOF
  if install_if_changed "$tmp" /etc/docker/daemon.json 0644; then
    if [ -z "$(docker ps -q)" ]; then
      systemctl restart docker.service || die "docker did not restart with daemon.json"
    else # live containers: a reload (SIGHUP) takes live-restore + the log defaults for NEW containers, drops nothing
      systemctl reload docker.service || die "docker did not reload daemon.json"
    fi
  fi
  rm -f "$tmp"
}

# =====================================================================================================================
phase_cloudwatch() {
  if [ ! -x "$CW_CTL" ]; then
    local r d g fpr base arch
    r="$(own_region)" || die "no region from IMDS"; arch="$(dpkg --print-architecture)"
    d="$(mktemp -d)"; g="$d/gnupg"; install -d -m 0700 "$g"
    base="https://amazoncloudwatch-agent-$r.s3.$r.amazonaws.com/ubuntu/$arch/latest"
    if ! { curl -fsSL -o "$d/key.gpg" https://amazoncloudwatch-agent.s3.amazonaws.com/assets/amazon-cloudwatch-agent.gpg \
      && curl -fsSL -o "$d/agent.deb" "$base/amazon-cloudwatch-agent.deb" \
      && curl -fsSL -o "$d/agent.deb.sig" "$base/amazon-cloudwatch-agent.deb.sig"; }; then
      rm -rf "$d"; die "cannot download the CloudWatch agent"
    fi
    gpg --homedir "$g" --batch --quiet --import "$d/key.gpg" 2>/dev/null
    fpr="$(gpg --homedir "$g" --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')"
    [ "$fpr" = "$CWAGENT_KEY_FPR" ] || { rm -rf "$d"; die "the CloudWatch agent key is '$fpr', not the pinned $CWAGENT_KEY_FPR"; }
    gpg --homedir "$g" --batch --quiet --verify "$d/agent.deb.sig" "$d/agent.deb" 2>/dev/null \
      || { rm -rf "$d"; die "the CloudWatch agent package's signature does NOT verify"; }
    dpkg -i "$d/agent.deb" >/dev/null || { rm -rf "$d"; die "dpkg -i amazon-cloudwatch-agent failed"; }
    rm -rf "$d"
    say "cloudwatch: agent installed (signature verified)"
  fi
  local tmp ns prefix changed=1 s
  ns="$(cfg .cw.namespace)"; prefix="$(cfg .cw.log_prefix)"
  tmp="$(mktemp)"
  s="$(cat "$TOOL/cloudwatch-agent.json.tmpl")"; s="${s//@@CW_NAMESPACE@@/$ns}"; s="${s//@@CW_LOG_PREFIX@@/$prefix}"
  printf '%s\n' "$s" > "$tmp"
  jq -e . "$tmp" >/dev/null || { rm -f "$tmp"; die "the rendered CloudWatch config is not JSON"; }
  install_if_changed "$tmp" "$CW_CONF" 0644 && changed=0; rm -f "$tmp"
  if [ $changed -eq 0 ] || ! systemctl is-active --quiet amazon-cloudwatch-agent.service; then
    "$CW_CTL" -a fetch-config -m ec2 -s -c "file:$CW_CONF" >/dev/null || die "the CloudWatch agent did not take $CW_CONF"
    say "cloudwatch: agent (re)started"
  fi
}

# =====================================================================================================================
cert_extra_names() { # LINEAGE → the extra names the config wants on it (cert_sans; none = today's one-name lineage)
  jq -r --arg h "$1" '((.cert_sans // {})[$h] // [])[]' "$CFG"
}

cert_names_on_disk() { # LINEAGE → the DNS names its certificate carries, sorted, one per line (nothing when there is none)
  local f="$LE/live/$1/cert.pem" out
  [ -s "$f" ] || return 0
  # Captured first (not piped): under pipefail a failing openssl would otherwise end the caller with no message.
  out="$(openssl x509 -noout -ext subjectAltName -in "$f" 2>&1)" \
    || die "certs: cannot read the names of $f (openssl: $(head -1 <<< "$out")) — inspect the lineage, or 'certbot delete --cert-name $1' and re-run"
  printf '%s\n' "$out" | tr ',' '\n' | sed -n 's/^[[:space:]]*DNS://p' | sort -u
}

cert_want_names() { # LINEAGE → the names it must carry (itself + cert_sans), sorted, one per line
  { printf '%s\n' "$1"; cert_extra_names "$1"; } | sort -u
}

slot_cert_want() { # SLOT_LINEAGE → the names it carries: the slot name, the served stream + origin hosts, their cert_sans
  { printf '%s\n' "$1" "$(cfg .stream_host)" "$(cfg .origin_host)"; cert_extra_names "$(cfg .stream_host)"; } | sort -u
}

certs_slot() { # with slots: the slot's ONE lineage (cache → else issue once); uses the caller's args / reissued
  local k lin want have n acct dargs=() link
  k="$(own_slot)" || die "certs: this box holds no address slot (phase eip first)"
  lin="$(slot_host "$k")" || die "certs: no host for slot $k in the config"
  want="$(slot_cert_want "$lin")"
  while read -r n; do [[ "$n" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || die "cert name '$n' (slot $k) is not a DNS name"; done <<< "$want"
  if [ ! -s "$LE/live/$lin/fullchain.pem" ]; then cert_cache_restore "$lin" || true; fi
  have="$(cert_names_on_disk "$lin")"
  if [ "$have" != "$want" ]; then
    dargs=(-d "$lin")
    while read -r n; do [ "$n" = "$lin" ] || dargs+=(-d "$n"); done <<< "$want"
    acct="$(sed -n 's/^account *= *//p' "$LE/renewal/$lin.conf" 2>/dev/null | head -1)"
    [ -z "$acct" ] || dargs+=(--account "$acct")
    say "certs: issuing slot $k lineage $lin for: $(tr '\n' ' ' <<< "$want")(had: $(tr '\n' ' ' <<< "${have:-none}"))"
    certbot certonly --non-interactive --agree-tos --dns-route53 --key-type ecdsa --expand \
      --cert-name "$lin" "${dargs[@]}" "${args[@]}" >/dev/null || die "certbot could not issue $lin (see /var/log/letsencrypt/letsencrypt.log)"
    have="$(cert_names_on_disk "$lin")"
    [ "$have" = "$want" ] || die "certs: lineage $lin carries '$(tr '\n' ' ' <<< "$have")' after the issue, not '$(tr '\n' ' ' <<< "$want")'"
    cert_cache_save "$lin" || true
    reissued+=("$lin")
  elif ! openssl x509 -checkend $((30 * 86400)) -noout -in "$LE/live/$lin/cert.pem" >/dev/null 2>&1; then
    say "certs: slot lineage $lin expires within 30 days — renewing"
    certbot renew --non-interactive --cert-name "$lin" >/dev/null || die "certbot could not renew $lin (see /var/log/letsencrypt/letsencrypt.log)"
    cert_cache_save "$lin" || true
    reissued+=("$lin")
  else
    say "certs: slot lineage $lin current ($(openssl x509 -enddate -noout -in "$LE/live/$lin/cert.pem" | cut -d= -f2))"
  fi
  # The origin (engine entrypoint) reads live/<origin host>/: a link to the slot lineage, unless the box already has a
  # real lineage of that name (an existing box: it keeps it — it carries the same name and renews on its own).
  link="$LE/live/$(cfg .origin_host)"
  if [ -L "$link" ] || [ ! -e "$link" ]; then
    [ "$(readlink "$link" 2>/dev/null)" = "$lin" ] || { ln -sfn "$lin" "$link"; say "certs: $(cfg .origin_host) → the slot lineage $lin"; }
  fi
}

phase_certs() {
  local h n email staging want have args=() dargs=() reissued=()
  [ ! -e /root/.aws/credentials ] || die "certs: /root/.aws/credentials exists — the DNS-01 must use the instance role, never static keys"
  email="$(cfg_or .acme.email '')"; staging="$(cfg_or .acme.staging false)"
  if [ -n "$email" ]; then args+=(--email "$email"); else args+=(--register-unsafely-without-email); fi
  [ "$staging" = true ] && args+=(--staging)
  if slot_mode; then certs_slot; fi
  slot_mode || while read -r h; do
    [[ "$h" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || die "cert host '$h' is not a DNS name"
    if [ -z "$(cert_extra_names "$h")" ]; then
      # One name (today): the file decides.
      if [ -s "/etc/letsencrypt/live/$h/fullchain.pem" ]; then continue; fi
      say "certs: issuing $h (DNS-01, Route 53, the instance role)"
      certbot certonly --non-interactive --agree-tos --dns-route53 --key-type ecdsa \
        --cert-name "$h" -d "$h" "${args[@]}" >/dev/null || die "certbot could not issue $h (see /var/log/letsencrypt/letsencrypt.log)"
      continue
    fi
    # Extra names (1.1.8: the automatic name): the certificate's NAME SET decides (audit B4 — a file check would never
    # re-issue an existing one-name lineage).
    want="$(cert_want_names "$h")"
    while read -r n; do [[ "$n" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || die "cert name '$n' (cert_sans of $h) is not a DNS name"; done <<< "$want"
    have="$(cert_names_on_disk "$h")"
    [ "$have" = "$want" ] && continue
    dargs=(-d "$h")
    while read -r n; do [ "$n" = "$h" ] || dargs+=(-d "$n"); done <<< "$want"
    say "certs: (re)issuing lineage $h for: $(tr '\n' ' ' <<< "$want")(had: $(tr '\n' ' ' <<< "${have:-none}"))"
    certbot certonly --non-interactive --agree-tos --dns-route53 --key-type ecdsa --expand \
      --cert-name "$h" "${dargs[@]}" "${args[@]}" >/dev/null || die "certbot could not re-issue $h (see /var/log/letsencrypt/letsencrypt.log)"
    have="$(cert_names_on_disk "$h")"
    [ "$have" = "$want" ] || die "certs: lineage $h carries '$(tr '\n' ' ' <<< "$have")' after the re-issue, not '$(tr '\n' ' ' <<< "$want")'"
    reissued+=("$h")
  done < <(jq -r '.cert_hosts[]' "$CFG")
  write_file 0755 /etc/letsencrypt/renewal-hooks/deploy/gkoi-media <<EOF || true
#!/bin/sh
# Written by media-bootstrap.sh (phase certs): reload / restart what reads the renewed lineage.
exec $TOOL/cert-hook.sh
EOF
  write_file 0644 /etc/systemd/system/gkoi-media-cert-retry.service <<EOF || true
[Unit]
Description=GKOI media: finish a pool restart a cert renewal deferred (live sessions)
ConditionPathExists=$STATE/pool-cert.pending
[Service]
Type=oneshot
ExecStart=$TOOL/cert-hook.sh --pending
EOF
  write_file 0644 /etc/systemd/system/gkoi-media-cert-retry.timer <<'EOF' || true
[Unit]
Description=GKOI media: hourly retry of a deferred pool cert restart
[Timer]
OnCalendar=hourly
RandomizedDelaySec=300
Persistent=true
[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now gkoi-media-cert-retry.timer >/dev/null 2>&1 || warn "cert retry timer not enabled"
  local timer; timer="$(certbot_renew_timer)"
  systemctl is-enabled --quiet "$timer" 2>/dev/null || warn "certbot's renew timer ($timer) is not enabled"
  # A re-issued lineage is NOT run through certbot's deploy hook (certonly): the running pools would keep the old
  # certificate in memory (MediaMTX reads it at start). Same rule as a renewal: the origin reloads, the pools restart
  # only while the box is idle (roll.sh drains first), else the hourly retry.
  for h in "${reissued[@]}"; do
    RENEWED_LINEAGE="/etc/letsencrypt/live/$h" GKOI_CERT_HOOK_NO_SAVE=1 "$TOOL/cert-hook.sh" || warn "certs: cert-hook.sh failed for the re-issued $h"
  done
  if slot_mode; then say "certs: slot lineage $(slot_host "$(own_slot)")"; else say "certs: $(jq -r '.cert_hosts | join(", ")' "$CFG")"; fi
}

# =====================================================================================================================
# A value written into an env file: single-quoted (compose takes it literally), so it may not hold ' or a newline.
env_line() { # NAME VALUE
  case "$2" in *"'"*|*$'\n'*|*$'\r'*) die "env: $1 holds a quote or a newline — refused (the value is not printed)" ;; esac
  [ -n "$2" ] || die "env: $1 is empty"
  printf "%s='%s'\n" "$1" "$2"
}

secret() { # ENV_NAME → the value (never printed by the caller)
  local arn region v jkey
  arn="$(cfg ".secrets.\"$1\"")" || die "env: no secret ARN for $1 in the config"
  region="$(cfg .secrets_region)"
  v="$(aws secretsmanager get-secret-value --region "$region" --secret-id "$arn" --query SecretString --output text 2>/dev/null)" \
    || die "env: cannot read the secret for $1 (does it have a value? the role's grant?)"
  if [ "$1" = MEDIA_ORIGIN_VERIFY_SECRET ]; then
    jkey="$(cfg_or .origin_verify_json_key '')"
    if [ -n "$jkey" ]; then v="$(printf '%s' "$v" | jq -er --arg k "$jkey" '.[$k]')" || die "env: $1 has no JSON key '$jkey'"; fi
  fi
  printf '%s' "$v"
}

box_instances_json() { # → MEDIA_BOX_INSTANCES (the pools THIS box runs; the engine reads every field from the registry)
  local box ip boxhost=""
  box="$(box_id)" || die "no instance id"; ip="$(private_ip)" || die "no private ip"
  # Address slots: + boxHost = the slot name (the engine reaches THIS box by it; absent = publicHost, as today).
  if slot_mode; then boxhost="$(slot_host "$(own_slot)")" || die "env: this box holds no address slot (phase eip first)"; fi
  # 1.1.8 (config .srt): + publicSrtPort (i+1)8890 — the pool's :8890/udp as compose publishes it (compose_render).
  jq -c --arg box "$box" --arg ip "$ip" --arg boxhost "$boxhost" '
    (.srt // false) as $srt
    | [ range(0; .pool_count) as $i
      | (($i + 1) * 10000) as $b
      | { id: "\($box)-p\($i)", region: .region, label: .label,
          controlBaseUrl: "http://mk-pool-\($i):9997", internalHost: "mk-pool-\($i)",
          publicHost: .stream_host, publicRtmpPort: ($b + 1935), publicRtmpsPort: ($b + 1936),
          apiHost: $ip, apiHlsPort: ($b + 8888), apiWhipPort: ($b + 8889),
          apiControlBaseUrl: "http://\($ip):\($b + 9997)", liveOriginBase: .live_origin_base }
        + (if $srt == true then { publicSrtPort: ($b + 8890) } else {} end)
        + (if $boxhost != "" then { boxHost: $boxhost } else {} end) ]' "$CFG"
}

phase_env() {
  install -d -m 0700 "$ETC" "$STATE"
  [ -s "$ETC/resolver.secret" ] || { umask 077; openssl rand -hex 32 > "$ETC/resolver.secret"; }
  chmod 0600 "$ETC/resolver.secret"
  local resolver redis relay apipass readsec preview verify user tmp
  resolver="$(cat "$ETC/resolver.secret")"
  redis="$(secret REDIS_URL)"; relay="$(secret RELAY_SHARED_SECRET)"; apipass="$(secret MK_POOL_API_PASS)"
  readsec="$(secret MK_POOL_READ_SECRET)"; preview="$(secret PREVIEW_TOKEN_KEY)"; verify="$(secret MEDIA_ORIGIN_VERIFY_SECRET)"
  user="$(cfg .agent_env.MK_POOL_API_USER)"
  case "$redis" in rediss://*) ;; *) die "env: REDIS_URL is not a rediss:// URL (Valkey is TLS-only)" ;; esac

  umask 077
  tmp="$(mktemp)"
  {
    echo "# Written by media-bootstrap.sh (phase env). Secrets: do not copy, do not print."
    jq -r '.agent_env | to_entries[] | "\(.key)\t\(.value)"' "$CFG" | while IFS=$'\t' read -r k v; do env_line "$k" "$v"; done
    env_line RELAYD_REGION "$(cfg .region)"
    env_line MEDIA_BOX_ID "$(box_id)"
    env_line MEDIA_BOX_INSTANCES "$(box_instances_json)"
    env_line PORTAL_INTERNAL_URL "$(cfg .portal_internal_url)"
    env_line REDIS_URL "$redis"
    env_line RELAY_SHARED_SECRET "$relay"
    env_line MK_POOL_API_PASS "$apipass"
    env_line MK_POOL_READ_SECRET "$readsec"
    env_line PREVIEW_TOKEN_KEY "$preview"
    env_line RELAYD_RESOLVER_SECRET "$resolver"
  } > "$tmp"
  install_if_changed "$tmp" "$ETC/agent.env" 0600 || true
  {
    echo "# Written by media-bootstrap.sh (phase env): the pools' own env (never the agent's — media-pool audit #3)."
    env_line RELAY_SHARED_SECRET "$relay"
    env_line MK_POOL_API_USER "$user"
    env_line MK_POOL_API_PASS "$apipass"
    env_line MK_POOL_READ_SECRET "$readsec"
    env_line MK_POOL_REQUIRE_AUTH 1
  } > "$tmp"
  install_if_changed "$tmp" "$ETC/pool.env" 0600 || true
  {
    echo "# Written by media-bootstrap.sh (phase env): the media origin's three secrets."
    env_line MEDIA_ORIGIN_VERIFY_SECRET "$verify"
    env_line RELAYD_RESOLVER_SECRET "$resolver"
    env_line MK_POOL_READ_SECRET "$readsec"
  } > "$tmp"
  install_if_changed "$tmp" "$ETC/origin.env" 0600 || true
  rm -f "$tmp"; umask 022
  unset redis relay apipass readsec preview verify resolver
  say "env: agent.env, pool.env, origin.env (box $(box_id), $(cfg .pool_count) pools, api $(cfg .portal_internal_url))"
}

# =====================================================================================================================
autoscale_agent_env() { # → the media agent's autoscaling env as compose `environment:` lines (each after a newline)
  local name path v out=""
  while IFS=$'\t' read -r name path; do
    v="$(cfg "$path")" || { warn "compose: no $path in the config's autoscale object"; return 1; }
    [[ "$v" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { warn "compose: $path '$v' is not a number"; return 1; }
    out+=$'\n'"      $name: \"$v\""
  done <<'EOF'
MEDIA_BOX_FULL_CPU_PCT	.autoscale.hard_stop.cpu_pct
MEDIA_BOX_FULL_CLEAR_CPU_PCT	.autoscale.clear.cpu_pct
MEDIA_BOX_FULL_TX_MBPS	.autoscale.hard_stop.tx_mbps
MEDIA_BOX_FULL_CLEAR_TX_MBPS	.autoscale.clear.tx_mbps
MEDIA_BOX_FULL_MEM_PCT	.autoscale.hard_stop.mem_pct
MEDIA_BOX_FULL_CLEAR_MEM_PCT	.autoscale.clear.mem_pct
MEDIA_STREAM_COST_TX_MBPS	.autoscale.stream_cost.tx_mbps
MEDIA_STREAM_COST_CPU_PCT	.autoscale.stream_cost.cpu_pct
MEDIA_STREAM_COST_MEM_PCT	.autoscale.stream_cost.mem_pct
EOF
  v="$(cfg .autoscale.asg_name)" || return 1
  [[ "$v" =~ ^[A-Za-z0-9._-]+$ ]] || { warn "compose: asg_name '$v' is not plain"; return 1; }
  out+=$'\n'"      MEDIA_AGENT_ASG_NAME: \"$v\""
  v="$(cfg .region)" || return 1
  [[ "$v" =~ ^[a-z]{2}-[a-z]+-[0-9]$ ]] || { warn "compose: region '$v' is not an AWS region"; return 1; }
  out+=$'\n'"      MEDIA_AGENT_METRICS_REGION: \"$v\""
  printf '%s' "$out"
}

compose_render() {
  local agent mtx origin stream origin_host slug ip url n i b pools="" eng srt srt_line lineage slot agent_slot="" agent_logging="" probe_line="" ice_host nif agent_vol="" full_mode
  agent="$(cfg '.images["media-agent"]')"; mtx="$(cfg .images.mediamtx)"; origin="$(cfg '.images["media-origin"]')"
  stream="$(cfg .stream_host)"; origin_host="$(cfg .origin_host)"; srt="$(cfg_or .srt false)"
  lineage="$stream"; ice_host="$stream"
  # Address slots (max_boxes > 1): the pools serve the SLOT lineage (it carries the slot name + the stream host); the
  # agent's log lines carry the slot (Docker json-file "attrs") for the per-slot IngestAccepting metric. Absent = today.
  if slot_mode; then
    slot="$(own_slot)" || die "compose: this box holds no address slot (phase eip first)"
    lineage="$(slot_host "$slot")"; ice_host="$lineage" # WebRTC ICE: this exact box, never the region's name
    # + the box's load figures (the host NIC's sysfs statistics, read-only) and the FULL flag in dry-run (the engine's
    # MEDIA_BOX_FULL; absent = off, as on a one-box region). Autoscaled (config .autoscale): FULL on, its six marks, the
    # stream costs and where to publish FreeSlots (SPEC-MEDIA-AUTOSCALING-AWS-V1 §4 I3).
    full_mode=dry-run; autoscale_mode && full_mode=on
    agent_slot=$'\n'"      GKOI_MEDIA_SLOT: \"$slot\""$'\n'"      MEDIA_BOX_FULL: \"$full_mode\""
    if autoscale_mode; then agent_slot+="$(autoscale_agent_env)" || die "compose: the config's autoscale object is not usable"; fi
    nif="$(primary_if)"
    if [[ "$nif" =~ ^[A-Za-z0-9._-]+$ ]]; then
      agent_slot+=$'\n'"      MEDIA_AGENT_NET_STATS_DIR: \"/host/sys/class/net/$nif/statistics\""
      agent_vol=$'\n'"      - /sys/class/net/$nif/statistics:/host/sys/class/net/$nif/statistics:ro"
    else warn "compose: no primary network interface found — the agent reports no NIC figures"; fi
    agent_logging=$'\n''    logging:'$'\n''      driver: json-file'$'\n''      options:'$'\n''        max-size: "50m"'$'\n''        max-file: "5"'$'\n''        env: "GKOI_MEDIA_SLOT"'
  fi
  # The browser region probe (config .probe_port; RELEASE GATE — README): the origin's 8444 listener at 8443.
  if [ "$(cfg_or .probe_port false)" = true ]; then probe_line=$'\n''      - "8443:8444"'; fi
  # The live-origin slug is the ENGINE's regionSlug(region) (mikaido shared/liveOrigin.ts: area + the direction's first
  # letter + the number), NOT this stack's key: us-west-2 → usw2 and us-east-1 → use1 equal their keys, but
  # ap-northeast-1 → apn1 while the key is apne1 (found 2026-11-11: CloudFront /r/apn1/* reached an origin serving /r/apne1/).
  slug="$(cfg .region | sed -E 's/^([a-z]{2})-([a-z])[a-z]*-([0-9])$/\1\2\3/')"
  [[ "$slug" =~ ^[a-z]{3}[0-9]$ ]] || die "cannot derive the live-origin slug from region '$(cfg .region)'"
  ip="$(private_ip)" || die "no private ip"; url="$(cfg .portal_internal_url)"; n="$(cfg .pool_count)"
  eng="$TOOL/engine/current"
  for ((i = 0; i < n; i++)); do pools+="mk-pool-$i "; done
  cat <<EOF
# Written by media-bootstrap.sh (phase compose) — do not edit: change the stack, then roll.sh.
# The live box's compose.media.yml + compose.pool-rtmps.yml + the media-origin profile, flattened, images by digest.
name: $PROJECT
services:
  media-agent:
    image: $agent
    restart: unless-stopped
    env_file: [$ETC/agent.env]
    environment:
      MEDIA_AGENT_IMAGE: "$agent"$agent_slot
    volumes:
      - mk-pool-recordings:/recordings$agent_vol
    healthcheck:
      test: ["CMD", "node", "-e", "fetch('http://127.0.0.1:3002/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
      interval: 10s
      timeout: 5s
      retries: 6
      start_period: 30s
    stop_grace_period: 45s$agent_logging
EOF
  for ((i = 0; i < n; i++)); do
    b=$(((i + 1) * 10000))
    # 1.1.8 (config .srt): the pool's SRT listener (pool.yml :8890, on by default) published at (i+1)8890/udp
    srt_line=""
    if [ "$srt" = true ]; then srt_line=$'\n'"      - \"$((b + 8890)):8890/udp\""; fi
    cat <<EOF
  mk-pool-$i:
    image: $mtx
    restart: unless-stopped
    env_file: [$ETC/pool.env]
    entrypoint: ["/bin/sh", "/etc/mediamtx/pool-entrypoint.sh"]
    environment:
      MTX_WEBRTCLOCALUDPADDRESS: ":$((8189 + 100 * i))"
      MTX_WEBRTCLOCALTCPADDRESS: ":$((8189 + 100 * i))"
      MTX_WEBRTCADDITIONALHOSTS: "$ice_host"
      POOL_ID: "$(box_id)-p$i"
      PORTAL_INTERNAL_URL: "$url"
      MK_POOL_REQUIRE_AUTH: "1"
      MTX_RTMPENCRYPTION: "optional"
      MTX_RTMPSADDRESS: ":1936"
      MTX_RTMPSERVERCERT: "/etc/letsencrypt/live/$lineage/fullchain.pem"
      MTX_RTMPSERVERKEY: "/etc/letsencrypt/live/$lineage/privkey.pem"
    ports:
      - "$((b + 1935)):1935"
      - "$((b + 1936)):1936"
      - "$((8189 + 100 * i)):$((8189 + 100 * i))/udp"
      - "$((8189 + 100 * i)):$((8189 + 100 * i))/tcp"$srt_line
      - "$ip:$((b + 8889)):8889"
      - "$ip:$((b + 8888)):8888"
      - "$ip:$((b + 9997)):9997"
    volumes:
      - $eng/infra/mediamtx/pool.yml:/etc/mediamtx/pool.yml:ro
      - $eng/infra/mediamtx/pool-entrypoint.sh:/etc/mediamtx/pool-entrypoint.sh:ro
      - mk-pool-recordings:/recordings
      - /etc/letsencrypt:/etc/letsencrypt:ro
    healthcheck:
      test: ["CMD", "curl", "-sf", "-o", "/dev/null", "http://127.0.0.1:9997/v3/paths/list"]
      interval: 10s
      timeout: 5s
      retries: 6
      start_period: 10s
EOF
  done
  cat <<EOF
  media-origin:
    image: $origin
    restart: unless-stopped
    entrypoint: ["/bin/sh", "/media-origin/entrypoint.sh"]
    env_file: [$ETC/origin.env]
    environment:
      MEDIA_ORIGIN_SLUG: "$slug"
      MEDIA_ORIGIN_TLS: "on"
      MEDIA_ORIGIN_HOST: "$origin_host"
      MEDIA_ORIGIN_VERIFY: "on"
      MEDIA_ORIGIN_POOLS: "${pools% }"
      MEDIA_ORIGIN_RESOLVER: "media-agent:3003"
      MEDIA_ORIGIN_MAX_CONNS_PER_VIEWER: "$(cfg_or .origin_max_conns_per_viewer 100)"
      MEDIA_ORIGIN_CORS_ORIGINS: ""
    ports:
      - "443:8443"$probe_line
    volumes:
      - $eng/infra/nginx/media-live-origin-entrypoint.sh:/media-origin/entrypoint.sh:ro
      - $eng/infra/nginx/media-live-origin.conf.template:/media-origin/media-live-origin.conf.template:ro
      - /etc/letsencrypt:/etc/letsencrypt:ro
    ulimits:
      nofile:
        soft: 65536
        hard: 65536
    stop_grace_period: 35s
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1:8081/healthz"]
      interval: 10s
      timeout: 5s
      retries: 6
volumes:
  mk-pool-recordings:
EOF
}

phase_compose() {
  install -d -m 0755 "$RUN"
  local tmp registry region
  tmp="$(mktemp)"; compose_render > "$tmp"
  docker compose -p "$PROJECT" -f "$tmp" config -q || { rm -f "$tmp"; die "compose: the rendered file does not validate"; }
  if ! box_idle && [ "${GKOI_MEDIA_FORCE:-}" != 1 ]; then
    rm -f "$tmp"
    die "compose: the box holds live work ($(box_report)) — roll.sh drains first (or GKOI_MEDIA_FORCE=1 cuts every stream)"
  fi
  install_if_changed "$tmp" "$COMPOSE_FILE" 0644 || true
  rm -f "$tmp"
  registry="$(cfg .ecr_registry)"; region="$(own_region)"
  aws ecr get-login-password --region "$region" | docker login --username AWS --password-stdin "$registry" >/dev/null \
    || die "compose: ECR login to $registry failed"
  compose pull --quiet || die "compose: pull failed"
  # Autoscaled box entering the warm pool: pulled, NOT started — resume brings it up with the then-current release.
  if autoscale_mode && [[ "$(lifecycle_target || true)" == Warmed:* ]]; then
    say "compose: warm box — images pulled, not started (resume starts them)"; return 0
  fi
  compose up -d --remove-orphans || die "compose: up failed"
  local i unhealthy s c
  for i in $(seq 1 36); do
    unhealthy=""
    for s in $(compose config --services); do
      c="$(container_of "$s")"
      [ -n "$c" ] || { unhealthy+=" $s(missing)"; continue; }
      [ "$(docker inspect -f '{{.State.Health.Status}}' "$c" 2>/dev/null)" = healthy ] || unhealthy+=" $s"
    done
    [ -z "$unhealthy" ] && break
    sleep 5
  done
  [ -z "$unhealthy" ] || die "compose: not healthy after 3 minutes:$unhealthy (docker logs <container>)"
  say "compose: up and healthy — $(box_report)"
}

# =====================================================================================================================
phase_lifecycle() {
  write_file 0644 /etc/systemd/system/gkoi-media-lifecycle.service <<EOF || true
[Unit]
Description=GKOI media: the ASG terminate hook (drain, wait for idle, let go)
After=docker.service network-online.target
Wants=network-online.target
[Service]
ExecStart=$TOOL/lifecycle-watch.sh
Restart=always
RestartSec=15
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now gkoi-media-lifecycle.service >/dev/null 2>&1 || die "lifecycle: the watcher did not start"
  systemctl try-restart gkoi-media-lifecycle.service >/dev/null 2>&1 || true
  say "lifecycle: watcher running"
}

# =====================================================================================================================
# Autoscaling (config .autoscale): the resume unit, the launch hook's completion, the resume command.
phase_resume() {
  if ! autoscale_mode; then
    [ -e "$RESUME_UNIT" ] || return 0
    systemctl disable gkoi-media-resume.service >/dev/null 2>&1 || true
    rm -f "$RESUME_UNIT"; systemctl daemon-reload || warn "systemctl daemon-reload failed"
    say "resume: removed gkoi-media-resume.service (not an autoscaled box)"; return 0
  fi
  # Enabled, never started here: it acts at the NEXT boot (the one that takes the box out of the warm pool).
  write_file 0644 "$RESUME_UNIT" <<EOF && systemctl daemon-reload
[Unit]
Description=GKOI media: join from the ASG warm pool (media-bootstrap.sh resume; the launch hook 'ready')
After=docker.service network-online.target cloud-final.service
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=$TOOL/media-bootstrap.sh resume
StandardOutput=append:/var/log/gkoi-media-bootstrap.log
StandardError=append:/var/log/gkoi-media-bootstrap.log
[Install]
WantedBy=multi-user.target
EOF
  systemctl is-enabled --quiet gkoi-media-resume.service 2>/dev/null || systemctl enable gkoi-media-resume.service >/dev/null 2>&1 \
    || die "resume: gkoi-media-resume.service not enabled (a warm box could not rejoin)"
  say "resume: unit enabled"
}

# After an apply on an autoscaled box: complete the launch hook if this run WAS a launch.
ready_after_apply() {
  autoscale_mode || return 0
  local t; t="$(lifecycle_target)" || { warn "ready: no lifecycle target from IMDS — the launch hook is left to its timeout"; return 0; }
  case "$t" in
    Warmed:*)
      : > "$WARM_READY"
      say "ready: warm init done (target $t)"
      complete_ready_hook CONTINUE || true ;;
    InService)
      if [ -e "$IN_SERVICE_MARK" ]; then return 0; fi # a reboot / roll / hand apply of a box already in service
      # A warm box taken out of the pool MID-INIT (the target turned InService after its compose phase skipped `up`):
      # no warm-ready and no stack running — start it now instead of ABANDONing a box that is merely not up yet.
      if [ ! -e "$WARM_READY" ] && [ -z "$(container_of media-agent)" ]; then
        say "ready: in service but the stack is not running (taken mid-init) — compose + lifecycle first"
        phase_compose; phase_lifecycle
      fi
      if (do_check); then
        : > "$IN_SERVICE_MARK"; rm -f "$WARM_READY"
        complete_ready_hook CONTINUE || true
      else
        warn "ready: check failed — ABANDON (the ASG replaces this box)"
        complete_ready_hook ABANDON || true
        return 1
      fi ;;
    *) say "ready: target $t — no launch to complete" ;;
  esac
}

run_apply() { # ONLY (comma list, "" = every phase) [launch] — "launch": complete the launch hook after (a full apply, or resume)
  local only="$1" launch="${2:-}" p
  install -d -m 0755 "$TOOL" "$STATE"
  say "== apply $(date -u +%FT%TZ) ${only:+(only $only)}"
  for p in "${PHASES[@]}"; do
    if [ -n "$only" ] && [[ ",$only," != *",$p,"* ]]; then continue; fi
    say "-- $p"; "phase_$p"
  done
  if [ "$launch" = launch ]; then ready_after_apply || die "ready: this box did not pass check"; fi
  say "== done ($WARNINGS warnings)"
}

do_resume() { # at boot (gkoi-media-resume.service): a box leaving the warm pool joins
  local t
  autoscale_mode || { say "resume: not an autoscaled box — nothing to do"; return 0; }
  t="$(lifecycle_target)" || { say "resume: no lifecycle target from IMDS — nothing to do"; return 0; }
  if [ "$t" != InService ]; then say "resume: target $t — nothing to do"; return 0; fi
  if [ -e "$IN_SERVICE_MARK" ]; then say "resume: already in service (a reboot) — nothing to do"; return 0; fi
  if [ -e "$WARM_READY" ]; then
    say "resume: leaving the warm pool — joining"
    run_apply config,eip,certs,env,compose,lifecycle launch
  else
    say "resume: in service without a finished warm init — the full apply"
    run_apply "" launch
  fi
}

pacing_check() { # read-only: the NIC's qdisc + the host's congestion control, and every running container's (a namespace
  #              created before the sysctl keeps cubic until the container is recreated — the next roll)
  local nif rate state cc c s ok=0 pid ccc
  rate="$(cfg_or .fq_flow_maxrate_mbit 0)"; nif="$(primary_if)"
  cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo '?')"
  state="$(pacing_state "${nif:-none}")"
  echo "pacing: ${nif:-no-nif} $state, default_qdisc $(sysctl -n net.core.default_qdisc 2>/dev/null || echo '?'), cc $cc, maxrate ${rate/#0/off}"
  [ "$cc" = bbr ] || ok=1
  if [ "$rate" = 0 ]; then [ "$state" = fq-leaves ] || ok=1; else [ "${state%% *}" = fq-root ] || ok=1; fi
  if [ -f "$COMPOSE_FILE" ]; then
    for s in $(compose config --services 2>/dev/null); do
      c="$(container_of "$s")"; [ -n "$c" ] || continue
      pid="$(docker inspect -f '{{.State.Pid}}' "$c" 2>/dev/null)" || continue
      ccc="$(nsenter -t "$pid" -n cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo '?')"
      [ "$ccc" = bbr ] || { echo "pacing: container $s on $ccc (recreated by the next roll)"; ok=1; }
    done
  fi
  return $ok
}

# =====================================================================================================================
do_check() {
  local bad=0 h s c end k
  [ -f "$CFG" ] || { echo "no $CFG"; exit 1; }
  echo "box $(box_id 2>/dev/null || echo '?') key $(cfg .key) region $(cfg .region) engine $(cfg .engine_source.tag)"
  if slot_mode; then
    if k="$(own_slot)" && [ "$(public_ip)" = "$(jq -r --argjson k "$k" '.slots[] | select(.slot == $k) | .public_ip' "$CFG")" ]; then
      echo "eip: ok slot $k $(public_ip) ($(slot_host "$k"))"
    else echo "eip: NO address slot on this box"; bad=1; fi
    h="$(slot_host "${k:-0}" 2>/dev/null || true)"
    if [ -n "$h" ] && end="$(openssl x509 -enddate -noout -in "$LE/live/$h/fullchain.pem" 2>/dev/null)"; then
      echo "cert: slot lineage $h until ${end#*=}"
      if [ "$(cert_names_on_disk "$h")" = "$(slot_cert_want "$h")" ]; then echo "cert: $h names $(slot_cert_want "$h" | tr '\n' ' ')"
      else echo "cert: $h names $(cert_names_on_disk "$h" | tr '\n' ' ')— WANTED $(slot_cert_want "$h" | tr '\n' ' ')"; bad=1; fi
    else echo "cert: slot lineage ${h:-?} MISSING"; bad=1; fi
  elif [ "$(public_ip)" = "$(cfg .eip_public_ip)" ]; then echo "eip: ok $(cfg .eip_public_ip)"; else echo "eip: NOT on this box"; bad=1; fi
  slot_mode || while read -r h; do
    if end="$(openssl x509 -enddate -noout -in "/etc/letsencrypt/live/$h/fullchain.pem" 2>/dev/null)"; then
      echo "cert: $h until ${end#*=}"
      if [ -n "$(cert_extra_names "$h")" ]; then # 1.1.8: the lineage's NAME SET must be exactly the wanted one
        if [ "$(cert_names_on_disk "$h")" = "$(cert_want_names "$h")" ]; then echo "cert: $h names $(cert_want_names "$h" | tr '\n' ' ')"
        else echo "cert: $h names $(cert_names_on_disk "$h" | tr '\n' ' ')— WANTED $(cert_want_names "$h" | tr '\n' ' ')"; bad=1; fi
      fi
    else echo "cert: $h MISSING"; bad=1; fi
  done < <(jq -r '.cert_hosts[]' "$CFG")
  for f in agent.env pool.env origin.env; do
    if [ -s "$ETC/$f" ]; then echo "env: $f present"; else echo "env: $f MISSING"; bad=1; fi
  done
  if [ -f "$COMPOSE_FILE" ]; then
    for s in $(compose config --services 2>/dev/null); do
      c="$(container_of "$s")"
      if [ -z "$c" ]; then echo "container: $s NOT running"; bad=1; continue; fi
      echo "container: $s $(docker inspect -f '{{.State.Health.Status}} {{.Config.Image}}' "$c")"
      [ "$(docker inspect -f '{{.State.Health.Status}}' "$c")" = healthy ] || bad=1
    done
  else echo "compose: not rendered yet"; bad=1; fi
  pacing_check || bad=1
  echo "agent: $(box_report)"
  if systemctl is-active --quiet gkoi-media-lifecycle.service; then echo "lifecycle: watcher active"; else echo "lifecycle: watcher NOT active"; bad=1; fi
  exit $bad
}

# =====================================================================================================================
# Sourced (tools/tests/media-slots/run.sh, tools/tests/media-pacing/run.sh): the functions only.
if [ "${BASH_SOURCE[0]}" != "$0" ]; then return 0; fi
ORIG_ARGS=("$@")
cmd="${1:-}"; shift || true
case "$cmd" in
  apply)
    need_root
    only=""
    while [ $# -gt 0 ]; do case "$1" in --only) only="${2:-}"; shift 2 ;; *) die "unknown argument $1" ;; esac; done
    if [ -z "$only" ]; then run_apply "" launch; else run_apply "$only"; fi # only a FULL apply can be a launch (user-data)
    ;;
  resume) need_root; do_resume ;;
  check) do_check ;;
  render) compose_render ;;
  *) echo "usage: media-bootstrap.sh apply [--only P[,P…]] | check | render | resume   (phases: ${PHASES[*]})" >&2; exit 2 ;;
esac
