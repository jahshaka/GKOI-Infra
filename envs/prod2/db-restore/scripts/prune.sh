#!/bin/sh
# The split's prune task (SPEC-PROD-NO-CROSSOVER-V1 B5b): gkoi-prod2-db-prune-<product> (and B6's
# gkoi-prod2-stats-db-prune), image gkoi/ci-postgres = postgres:16.15-alpine. A product's NEW instance is a snapshot
# restore of the old shared one, so it holds every product's database and role; this script cuts it down to its own
# and proves it, by MODE (a RunTask override; the task definition sets none, so a bare run does nothing):
#   fingerprint-old  on PGHOST_OLD as the OLD master: KEEP_DB's 10 largest tables, "FP <schema.table> <rows>" sorted by
#                    name. Read-only.
#   fingerprint-new  the same on PGHOST_NEW (as the NEW master when set). The window compares the two outputs.
#   prune            on PGHOST_NEW only (the host guard below): DROP DATABASE ... WITH (FORCE) for every
#                    database outside {KEEP_DB, postgres, rdsadmin, template0, template1}; then DROP ROLE for the other
#                    app roles among cms, mikaido_app, filemanager_app, stats_app. Never REASSIGN, never anything
#                    outside these lists. A refused DROP is printed and the run exits non-zero. Then the identity
#                    check: the databases left must EQUAL the set above, and every role left must be the master
#                    (current_user), KEEP_ROLE, a pg_* role, rdsadmin or an rds* role (RDS's own: listed, not judged),
#                    or a name in EXPECT_EXTRA_ROLES. Any other role is printed and fails the run.
#   login-check      KEEP_ROLE signs in to KEEP_DB on PGHOST_NEW with APP_PASSWORD (as restore.sh step 5).
#   reach            for each host:port in REACH_TARGETS, a 5 s TCP probe (busybox nc -z): "<host>:<port> OPEN" or
#                    "BLOCKED". Exit 0 only when the OPEN set equals EXPECT_OPEN. Needs no credential.
# The prune's host guard (it drops databases, so a string compare of the two hosts is not enough): PGHOST_NEW must
#   start with "gkoi-prod2-pg-${PRODUCT}." (that product's own instance endpoint), must not start with the OLD shared
#   instance's identifier "gkoi-prod2-pg.", and must differ from PGHOST_OLD. PRUNE_TEST_ALLOW_LOCAL=1 relaxes ONLY the
#   two prefix rules, for the local proof against a container; Terraform never sets it (the tests assert that).
# The master on the NEW host is NEW_MASTER_USER / NEW_MASTER_PASSWORD when set, else OLD_MASTER_* (a restored copy
# keeps the snapshot's master password until RDS manages a new one, spec section 4).
# Environment: MODE, PRODUCT (cms, engine, fm, stats, trial; required by prune), PGHOST_OLD, PGHOST_NEW, PGPORT (the
#   new instance), PGPORT_OLD (default PGPORT), PGSSLMODE, KEEP_DB, KEEP_ROLE; secrets OLD_MASTER_USER,
#   OLD_MASTER_PASSWORD, [NEW_MASTER_USER, NEW_MASTER_PASSWORD], APP_PASSWORD; EXPECT_EXTRA_ROLES (space separated; empty on prod, the local proof only); REACH_TARGETS, EXPECT_OPEN;
#   PRUNE_TEST_ALLOW_LOCAL (the local proof only, see above).
# Never prints a secret: passwords travel in the environment of each psql call only, never on an argv.
# Exit: 0 ok · 2 bad input · 3 host unreachable / sign-in refused · 4 a DROP was refused · 5 the identity check failed ·
#   7 KEEP_ROLE cannot sign in · 8 the reach set differs from EXPECT_OPEN.
set -eu
set -f # no globbing: database and role names are split on whitespace, never expanded

say() { printf 'prune: %s\n' "$*"; }
die() { c="$1"; shift; printf 'prune: ERROR: %s\n' "$*" >&2; exit "$c"; }

MODE="${MODE:-}"
APP_ROLES="cms mikaido_app filemanager_app stats_app"
KEEP_DBS_FIXED="postgres rdsadmin template0 template1"
export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10 PGAPPNAME=gkoi-db-prune

ident_ok() { printf '%s' "$1" | grep -Eq '^[a-z_][a-z0-9_]{0,62}$'; }
in_list() { # <word> <list...>
  w="$1"; shift
  for x in "$@"; do [ "$x" = "$w" ] && return 0; done
  return 1
}

need_keep() {
  : "${KEEP_DB:?KEEP_DB is not set}" "${KEEP_ROLE:?KEEP_ROLE is not set}"
  ident_ok "$KEEP_DB" || die 2 "KEEP_DB '$KEEP_DB' is not a plain identifier"
  ident_ok "$KEEP_ROLE" || die 2 "KEEP_ROLE '$KEEP_ROLE' is not a plain identifier"
  # shellcheck disable=SC2086 # word splitting of the fixed lists is intended
  in_list "$KEEP_DB" $KEEP_DBS_FIXED && die 2 "KEEP_DB '$KEEP_DB' is a system database"
  # shellcheck disable=SC2086
  in_list "$KEEP_ROLE" $APP_ROLES || die 2 "KEEP_ROLE '$KEEP_ROLE' is not one of: $APP_ROLES"
  return 0
}

# Picks the host + master for a side: old or new. Sets H, P, U, W (W = the password; exported per call only).
side() {
  case "$1" in
    old)
      H="${PGHOST_OLD:-}" P="${PGPORT_OLD:-${PGPORT:-5432}}" U="${OLD_MASTER_USER:-}" W="${OLD_MASTER_PASSWORD:-}"
      [ -n "$H" ] || die 2 "PGHOST_OLD is not set"
      ;;
    new)
      H="${PGHOST_NEW:-}" P="${PGPORT:-5432}"
      if [ -n "${NEW_MASTER_USER:-}" ]; then U="$NEW_MASTER_USER" W="${NEW_MASTER_PASSWORD:-}"
      else U="${OLD_MASTER_USER:-}" W="${OLD_MASTER_PASSWORD:-}"; fi
      [ -n "$H" ] || die 2 "PGHOST_NEW is not set"
      ;;
  esac
  [ -n "$U" ] || die 2 "the master user for the $1 host is empty (its secret)"
  [ -n "$W" ] || die 2 "the master password for the $1 host is empty (its secret)"
  return 0
}

# psql as the chosen master; the password reaches psql through its environment only.
q() { PGHOST="$H" PGPORT="$P" PGUSER="$U" PGPASSWORD="$W" psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

reach_pg() {
  n=0
  until PGHOST="$H" PGPORT="$P" pg_isready -q -d postgres -t 5; do
    n=$((n + 1))
    [ "$n" -lt 12 ] || die 3 "$H:$P does not answer (12 tries): the task's SG / subnets, or the instance"
    sleep 5
  done
  q -d postgres -c 'SELECT 1' >/dev/null || die 3 "cannot sign in to $H as the master user"
  say "connected: $(q -d postgres -c "SELECT current_user || ' on ' || current_setting('server_version') || ', ssl ' || CASE WHEN (SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()) THEN 'on' ELSE 'OFF' END") ($H)"
}

fingerprint() {
  need_keep
  side "$1"
  reach_pg
  # The 10 largest tables (total size) of KEEP_DB; for each its exact row count. Names + counts only, sorted by name.
  out="$(q -d "$KEEP_DB" <<'SQL'
SELECT format('SELECT %L || '' '' || count(*) FROM %I.%I', n.nspname || '.' || c.relname, n.nspname, c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p') AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
 ORDER BY pg_total_relation_size(c.oid) DESC, n.nspname, c.relname
 LIMIT 10 \gexec
SQL
)" || die 3 "reading $KEEP_DB on $H failed"
  printf '%s\n' "$out" | sed '/^$/d' | LC_ALL=C sort | sed 's/^/FP /'
  say "FINGERPRINT_OK side=$1 db=$KEEP_DB tables=$(printf '%s\n' "$out" | sed '/^$/d' | wc -l | tr -d ' ')"
}

# Refuses (exit 2) unless PGHOST_NEW is this product's own NEW instance (see the header). Runs before any connection.
guard_new_host() {
  case "${PRODUCT:-}" in cms | engine | fm | stats | trial) ;; *) die 2 "PRODUCT must be cms, engine, fm, stats or trial (got '${PRODUCT:-}')" ;; esac
  new_lc="$(printf '%s' "$PGHOST_NEW" | tr '[:upper:]' '[:lower:]')"
  old_lc="$(printf '%s' "$PGHOST_OLD" | tr '[:upper:]' '[:lower:]')"
  [ "$new_lc" != "$old_lc" ] || die 2 "PGHOST_NEW equals PGHOST_OLD: prune runs on a NEW instance only"
  if [ "${PRUNE_TEST_ALLOW_LOCAL:-}" = 1 ]; then
    say "PRUNE_TEST_ALLOW_LOCAL=1: the host prefix rules are OFF (local proof only; never set on prod)"
    return 0
  fi
  case "$new_lc" in
    gkoi-prod2-pg.*) die 2 "PGHOST_NEW '$PGHOST_NEW' is the OLD shared instance (gkoi-prod2-pg.): refusing" ;;
    "gkoi-prod2-pg-$PRODUCT".*) ;;
    *) die 2 "PGHOST_NEW '$PGHOST_NEW' is not the $PRODUCT instance (it must start with gkoi-prod2-pg-$PRODUCT.): refusing" ;;
  esac
  return 0
}

prune() {
  need_keep
  [ -n "${PGHOST_OLD:-}" ] || die 2 "PGHOST_OLD is not set (needed to refuse a prune of the old instance)"
  side new
  guard_new_host
  reach_pg
  me="$(q -d postgres -c 'SELECT current_user')"
  [ "$me" != "$KEEP_ROLE" ] || die 2 "the master is $KEEP_ROLE: refusing"
  failed=0

  # --- databases ---------------------------------------------------------------------------------------------------
  dbs="$(q -d postgres -c 'SELECT datname FROM pg_database ORDER BY datname')" || die 3 "reading pg_database failed"
  for d in $dbs; do
    # shellcheck disable=SC2086
    if [ "$d" = "$KEEP_DB" ] || in_list "$d" $KEEP_DBS_FIXED; then continue; fi
    if err="$(echo "SELECT format('DROP DATABASE %I WITH (FORCE)', :'d') \gexec" | q -d postgres -v d="$d" 2>&1)"; then
      say "dropped database $d"
    else
      failed=1; printf 'prune: REFUSED: DROP DATABASE %s: %s\n' "$d" "$(printf '%s' "$err" | tr '\n' ' ' | cut -c1-300)" >&2
    fi
  done

  # --- the other app roles -----------------------------------------------------------------------------------------
  for r in $APP_ROLES; do
    [ "$r" != "$KEEP_ROLE" ] || continue
    has="$(echo "SELECT count(*) FROM pg_roles WHERE rolname = :'r';" | q -d postgres -v r="$r")" || die 3 "reading pg_roles failed"
    [ "$has" = 1 ] || { say "role $r: not present"; continue; }
    if err="$(echo "SELECT format('DROP ROLE %I', :'r') \gexec" | q -d postgres -v r="$r" 2>&1)"; then
      say "dropped role $r"
    else
      failed=1; printf 'prune: REFUSED: DROP ROLE %s: %s\n' "$r" "$(printf '%s' "$err" | tr '\n' ' ' | cut -c1-300)" >&2
    fi
  done

  # --- identity check ----------------------------------------------------------------------------------------------
  dbs_left="$(q -d postgres -c 'SELECT datname FROM pg_database ORDER BY datname')" || die 3 "reading pg_database failed"
  # shellcheck disable=SC2086
  dbs_want="$(printf '%s\n' "$KEEP_DB" $KEEP_DBS_FIXED | LC_ALL=C sort)"
  dbs_have="$(printf '%s\n' "$dbs_left" | LC_ALL=C sort)"
  say "databases left: $(printf '%s' "$dbs_have" | tr '\n' ' ')"
  ok=1
  if [ "$dbs_have" != "$dbs_want" ]; then
    ok=0; printf 'prune: IDENTITY: the databases left are not {%s}\n' "$(printf '%s' "$dbs_want" | tr '\n' ' ')" >&2
  fi
  roles_left="$(q -d postgres -c 'SELECT rolname FROM pg_roles ORDER BY rolname')" || die 3 "reading pg_roles failed"
  say "roles left: $(printf '%s' "$roles_left" | tr '\n' ' ')"
  printf '%s\n' "$roles_left" | grep -qx "$KEEP_ROLE" || { ok=0; printf 'prune: IDENTITY: KEEP_ROLE %s is missing\n' "$KEEP_ROLE" >&2; }
  for r in $roles_left; do
    case "$r" in pg_*) continue ;; rdsadmin | rds*) say "RDS role (listed, not judged): $r"; continue ;; esac
    [ "$r" = "$me" ] && continue
    [ "$r" = "$KEEP_ROLE" ] && continue
    # shellcheck disable=SC2086
    in_list "$r" ${EXPECT_EXTRA_ROLES:-} && continue
    ok=0; printf 'prune: IDENTITY: unexpected role %s (neither dropped nor kept by this task)\n' "$r" >&2
  done

  [ "$failed" = 0 ] || die 4 "a DROP was refused (REFUSED lines above); the instance is NOT pruned"
  [ "$ok" = 1 ] || die 5 "the identity check failed (IDENTITY lines above)"
  say "PRUNE_OK db=$KEEP_DB role=$KEEP_ROLE master=$me"
}

login_check() {
  need_keep
  [ -n "${PGHOST_NEW:-}" ] || die 2 "PGHOST_NEW is not set"
  [ -n "${APP_PASSWORD:-}" ] || die 2 "APP_PASSWORD is empty (the app password secret)"
  who="$(PGHOST="$PGHOST_NEW" PGPORT="${PGPORT:-5432}" PGUSER="$KEEP_ROLE" PGPASSWORD="$APP_PASSWORD" \
          psql -X -q -At -v ON_ERROR_STOP=1 -d "$KEEP_DB" \
          -c "SELECT current_user || ' ssl=' || coalesce((SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid())::text, 'unknown')")" \
    || die 7 "$KEEP_ROLE cannot sign in to $KEEP_DB on $PGHOST_NEW with the secret's password"
  say "sign-in as the app role: $who"
  say "LOGIN_OK db=$KEEP_DB role=$KEEP_ROLE"
}

reach() {
  : "${REACH_TARGETS:?REACH_TARGETS is not set (host:port, space separated)}"
  command -v nc >/dev/null 2>&1 || die 2 "no nc in this image: the probe cannot run"
  open=""
  for t in $REACH_TARGETS; do
    h="${t%:*}" p="${t##*:}"
    { [ -n "$h" ] && [ "$h" != "$t" ] && printf '%s' "$p" | grep -Eq '^[0-9]{1,5}$'; } || die 2 "bad target '$t' (host:port)"
    if nc -z -w 5 "$h" "$p" >/dev/null 2>&1; then say "$t OPEN"; open="$open $t"; else say "$t BLOCKED"; fi
  done
  # shellcheck disable=SC2086
  have="$(printf '%s\n' $open | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ')"
  # shellcheck disable=SC2086
  want="$(printf '%s\n' ${EXPECT_OPEN:-} | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ')"
  [ "$have" = "$want" ] || die 8 "OPEN set { $have} differs from EXPECT_OPEN { $want}"
  say "REACH_OK open={ $have}"
}

case "$MODE" in
  fingerprint-old) fingerprint old ;;
  fingerprint-new) fingerprint new ;;
  prune) prune ;;
  login-check) login_check ;;
  reach) reach ;;
  "") die 2 "MODE is not set (fingerprint-old | fingerprint-new | prune | login-check | reach): nothing done" ;;
  *) die 2 "unknown MODE '$MODE'" ;;
esac
