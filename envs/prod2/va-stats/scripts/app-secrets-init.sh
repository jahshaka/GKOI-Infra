#!/bin/sh
# The stats app's one-shot "secrets-init" container (the app image itself, as root). The app reads its forward key
# and its database password from FILES only (STATS_FORWARD_KEY_FILE, STATS_DATABASE_PASSWORD_FILE — DEPLOY.md A3),
# so this writes them from the ECS secrets into the task's scratch volume /run/stats (0600, uid 1000 = the image's
# user `node`), which the app mounts READ-ONLY. It also opens the scratch /tmp to the app (a Fargate task volume starts
# root:0755; the app's root file system is read-only). Never prints a value; an empty secret = exit 64, by name.
set -eu
umask 077

die() { printf 'secrets-init: ERROR: %s\n' "$*" >&2; exit 64; }

put() { # put <file name> <env name>
  v="$(printenv "$2" || true)"
  [ -n "$v" ] || die "$2 is empty (put a value in gkoi/prod2/stats/$2)"
  printf '%s' "$v" > "/run/stats/$1"
}

put forward_key FORWARD_KEY
put db_password DB_PASSWORD
chown 1000:1000 /run/stats /run/stats/forward_key /run/stats/db_password
chmod 0700 /run/stats
chmod 0600 /run/stats/forward_key /run/stats/db_password
chmod 1777 /tmp
printf 'secrets-init: forward_key + db_password written (0600, uid 1000); /tmp 1777\n'
