#!/bin/sh
# statd's one-shot "config-init" container (the statd image itself, as root; the compute stack's cache-init pattern).
# statd reads NO environment: its settings are a file (statd.json) and every key is a FILE, 0600, owned by uid 1000
# (it refuses a key anyone else can read). ECS can only inject secrets as environment variables, so this container
# writes them into the task's scratch volume /etc/statd, which statd then mounts READ-ONLY:
#   /etc/statd/statd.json                       STATD_JSON (made by Terraform; no secret in it)
#   /etc/statd/keys/forward.key                 FORWARD_KEY
#   /etc/statd/keys/gkoilive-current.key        GKOI_LIVE_KEY_CURRENT
#   /etc/statd/keys/gkoilive-next.key           GKOI_LIVE_KEY_NEXT
#   /etc/statd/keys/<region>.key                MATCHD_KEY_<region>, for each region in STATD_REGIONS
# Each key is written as the secret holds it (statd trims a trailing newline). Never prints a value; an empty secret
# stops the task by NAME (exit 64) — the usual cause: the value was never put (README "Secrets to fill").
set -eu
d=/etc/statd
umask 077

die() { printf 'config-init: ERROR: %s\n' "$*" >&2; exit 64; }

put() { # put <file name> <env name>
  v="$(printenv "$2" || true)"
  [ -n "$v" ] || die "$2 is empty (put a value in gkoi/prod2/stats/$2)"
  printf '%s' "$v" > "$d/keys/$1"
}

[ -n "${STATD_JSON:-}" ] || die "STATD_JSON is empty"
[ -n "${STATD_REGIONS:-}" ] || die "STATD_REGIONS is empty"
mkdir -p "$d/keys"

put forward.key FORWARD_KEY
put gkoilive-current.key GKOI_LIVE_KEY_CURRENT
put gkoilive-next.key GKOI_LIVE_KEY_NEXT
n=3
for r in $STATD_REGIONS; do
  case "$r" in *[!a-z0-9]* | '') die "bad region code in STATD_REGIONS" ;; esac
  put "$r.key" "MATCHD_KEY_$r"
  n=$((n + 1))
done
printf '%s\n' "$STATD_JSON" > "$d/statd.json"

chown -R 1000:1000 "$d"
chmod 0700 "$d" "$d/keys"
chmod 0600 "$d/statd.json" "$d"/keys/*
printf 'config-init: statd.json + %s key file(s) written (0600, uid 1000); regions: %s\n' "$n" "$STATD_REGIONS"
