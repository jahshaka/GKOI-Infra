#!/bin/sh
# The split's copy task (SPEC-PROD-NO-CROSSOVER-V1 revision 5, R5.2 / R5.3): gkoi-prod2-db-copy-<product> (db-restore)
# and gkoi-prod2-stats-db-copy (the stats stack), image gkoi/ci-postgres = postgres:16.15-alpine. Its command is
# restore.sh (the library: restore_db) followed by this file. ONE product: its OWN database moves from the OLD shared
# instance to the product's own NEW instance. By MODE (a RunTask override; the task definition sets none, so a bare run
# does nothing):
#   copy      the switch's copy. REFUSES (exit 9) while the app role holds any session on the OLD database (the product
#             is not parked: a write after the dump would be lost), and (exit 4) when the NEW database exists and is not
#             empty. Dumps the OLD database AS THE APP ROLE (pg_dump -Fc, a read-only session) to the task volume, then
#             restore_db on the NEW host as the NEW master: the role with the SAME password (the app's own secret), the
#             database with the OLD database's encoding / collation, pg_restore in ONE transaction, the ownership proof,
#             the app's own sign-in.
#   trial     copy → settings → verify → reset, with the site UP (R5.2 Stage B): no parked check; the dump runs in an
#             exported REPEATABLE READ snapshot and the OLD side of the verify is read in that SAME snapshot, so the
#             comparison is exact while the site writes (sequences excepted: they are not transactional — a sequence
#             that moved on the OLD side is reported as DRIFT, not a failure, in a trial only). reset runs only when the
#             verify passed; a failed trial leaves the NEW database for inspection (then: reset).
#   settings  reads the role's and the database's settings on the OLD host (ALTER ROLE … SET, ALTER ROLE … IN DATABASE
#             … SET, ALTER DATABASE … SET, both connection limits, PUBLIC's CONNECT / TEMPORARY on the database), prints
#             them, applies them on the NEW host as the NEW master (RESET ALL first, so the NEW side ends EQUAL), and
#             compares. A grant on the database to any other role is printed and refused (exit 12: not carried).
#   verify    for EVERY table of the database: the exact count(*) and an order-independent checksum of its rows, on
#             OLD and NEW; every sequence's last value; the settings above; the database's encoding / collation /
#             ctype; the owner of every object; the extensions. Prints a table; exit 11 on any difference. Read-only on
#             both hosts (as the app role; the NEW side also proves the app's sign-in).
#   reset     DROP DATABASE <the product's database> on the NEW host — that database only, never a role, never WITH
#             (FORCE): any session on it (a switched, running product) makes it refuse (exit 13).
#   reach     for each host:port in REACH_TARGETS, a 5 s TCP probe (busybox nc -z): "<host>:<port> OPEN" or "BLOCKED".
#             Exit 0 only when the OPEN set equals EXPECT_OPEN (V2's reach matrix; needs no credential).
# Every mode prints "TIME <phase> <seconds>" lines and a TIMES summary.
# The host guard (every mode that writes — copy, trial, settings, reset — runs it before any connection): PGHOST_NEW must
#   start with "gkoi-prod2-pg-${PRODUCT}." (the product's own instance endpoint), must not start with the OLD shared
#   instance's identifier "gkoi-prod2-pg.", and must differ from PGHOST_OLD. COPY_TEST_ALLOW_LOCAL=1 relaxes ONLY the
#   two prefix rules, for the local proof against containers; Terraform never sets it (the tests assert that).
# The OLD host is reached ONLY as the app role, in sessions that start read-only (default_transaction_read_only=on);
#   the task holds no OLD master at all, so it cannot write to the shared instance as anyone but the app's own role,
#   and this script never does.
# Environment: MODE, PRODUCT (cms, engine, fm, stats), DB_NAME, DB_ROLE, PGHOST_OLD, PGPORT_OLD, PGHOST_NEW, PGPORT_NEW,
#   PGSSLMODE, WORK; secrets APP_PASSWORD (the app's own DB password secret), NEW_MASTER_USER, NEW_MASTER_PASSWORD (the
#   NEW instance's RDS-managed master); REACH_TARGETS, EXPECT_OPEN (reach); COPY_TEST_ALLOW_LOCAL (the local proof only).
# Never prints a secret: passwords travel in the environment of each psql / pg_dump call only, never on an argv.
# Exit: 0 ok · 2 bad input · 3 a host unreachable / sign-in refused · 4 the NEW database exists and is not empty ·
#   5 / 6 / 7 restore_db (restore failed / ownership proof / the role cannot sign in) · 8 the reach set differs ·
#   9 the product is not parked (copy) · 10 the dump failed · 11 verify: OLD and NEW differ · 12 settings not carried
#   or not equal · 13 reset refused (sessions on the database).
set -f # no globbing: names are split on whitespace, never expanded

log() { printf 'copy: %s\n' "$*"; }
fail() { c="$1"; shift; printf 'copy: ERROR: %s\n' "$*" >&2; exit "$c"; }

MODE="${MODE:-}"
WORK="${WORK:-/work}"
export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10 PGAPPNAME=gkoi-db-copy
TIMES=""
T0="$(cut -d' ' -f1 /proc/uptime)"

now() { cut -d' ' -f1 /proc/uptime; }
since() { awk -v a="$1" -v b="$(now)" 'BEGIN { printf "%.2f", b - a }'; }
timed() { # <phase> <start>
  t="$(since "$2")"
  log "TIME $1 ${t}s"
  TIMES="$TIMES $1=${t}s"
}
times_summary() { log "TIMES$TIMES total=$(since "$T0")s"; }

need_product() {
  case "${PRODUCT:-}" in cms | engine | fm | stats) ;; *) fail 2 "PRODUCT must be cms, engine, fm or stats (got '${PRODUCT:-}')" ;; esac
  : "${DB_NAME:?DB_NAME is not set}" "${DB_ROLE:?DB_ROLE is not set}"
  ident_ok "$DB_NAME" || fail 2 "DB_NAME '$DB_NAME' is not a plain identifier"
  ident_ok "$DB_ROLE" || fail 2 "DB_ROLE '$DB_ROLE' is not a plain identifier"
  case "$DB_NAME" in postgres | template0 | template1 | rdsadmin) fail 2 "DB_NAME '$DB_NAME' is a system database" ;; esac
  [ -n "${PGHOST_OLD:-}" ] || fail 2 "PGHOST_OLD is not set"
  [ -n "${PGHOST_NEW:-}" ] || fail 2 "PGHOST_NEW is not set"
  [ -n "${APP_PASSWORD:-}" ] || fail 2 "APP_PASSWORD is empty (the app's DB password secret)"
  return 0
}
need_master() {
  [ -n "${NEW_MASTER_USER:-}" ] || fail 2 "NEW_MASTER_USER is empty (the NEW instance's master secret)"
  [ -n "${NEW_MASTER_PASSWORD:-}" ] || fail 2 "NEW_MASTER_PASSWORD is empty (the NEW instance's master secret)"
  [ "$NEW_MASTER_USER" != "$DB_ROLE" ] || fail 2 "the NEW master is $DB_ROLE: refusing"
  return 0
}

# Refuses (exit 2) unless PGHOST_NEW is this product's own NEW instance (see the header). Runs before any connection.
guard_new_host() {
  new_lc="$(printf '%s' "$PGHOST_NEW" | tr '[:upper:]' '[:lower:]')"
  old_lc="$(printf '%s' "$PGHOST_OLD" | tr '[:upper:]' '[:lower:]')"
  [ "$new_lc" != "$old_lc" ] || fail 2 "PGHOST_NEW equals PGHOST_OLD: this task writes to a NEW instance only"
  if [ "${COPY_TEST_ALLOW_LOCAL:-}" = 1 ]; then
    log "COPY_TEST_ALLOW_LOCAL=1: the host prefix rules are OFF (local proof only; never set on prod)"
    return 0
  fi
  case "$new_lc" in
    gkoi-prod2-pg.*) fail 2 "PGHOST_NEW '$PGHOST_NEW' is the OLD shared instance (gkoi-prod2-pg.): refusing" ;;
    "gkoi-prod2-pg-$PRODUCT".*) ;;
    *) fail 2 "PGHOST_NEW '$PGHOST_NEW' is not the $PRODUCT instance (it must start with gkoi-prod2-pg-$PRODUCT.): refusing" ;;
  esac
  return 0
}

# The session settings every read uses on BOTH sides, so a row's text form (timestamps, floats, bytea, money, names)
# never depends on the role's or the database's own settings (which `settings` may not have carried yet).
READ_OPTS="-c default_transaction_read_only=on -c statement_timeout=0 -c lock_timeout=0 -c idle_in_transaction_session_timeout=0 -c TimeZone=UTC -c DateStyle=ISO,YMD -c IntervalStyle=postgres -c extra_float_digits=3 -c bytea_output=hex -c lc_monetary=C -c search_path=pg_catalog"

# OLD: the app role, read-only, its own database. NEW as the app role (verify), read-only. NEW as the master (writes).
qo() { PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB_NAME" "$@"; }
qa() { PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB_NAME" "$@"; }
qm() { PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$NEW_MASTER_USER" PGPASSWORD="$NEW_MASTER_PASSWORD" psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

wait_host() { # <host> <port>
  n=0
  until PGHOST="$1" PGPORT="$2" pg_isready -q -d postgres -t 5; do
    n=$((n + 1))
    [ "$n" -lt 12 ] || fail 3 "$1:$2 does not answer (12 tries): the task's SG / subnets, or the instance"
    sleep 5
  done
}
reach_old() {
  wait_host "$PGHOST_OLD" "${PGPORT_OLD:-5432}"
  who="$(qo -c "SELECT current_user || ' on ' || current_setting('server_version') || ', ssl ' || coalesce((SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid())::text, '?') || ', read-only ' || current_setting('default_transaction_read_only')")" \
    || fail 3 "cannot sign in to $DB_NAME on the OLD host $PGHOST_OLD as $DB_ROLE"
  log "OLD $PGHOST_OLD: $who"
}
reach_new_master() {
  wait_host "$PGHOST_NEW" "${PGPORT_NEW:-5432}"
  who="$(qm -d postgres -c "SELECT current_user || ' on ' || current_setting('server_version') || ', ssl ' || coalesce((SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid())::text, '?')")" \
    || fail 3 "cannot sign in to the NEW host $PGHOST_NEW as the NEW master"
  log "NEW $PGHOST_NEW: $who"
}

# --- the report: one "KEY<TAB>VALUE" line per fact, identical SQL on both sides, sorted -----------------------------
#   TABLE <schema.table>          rows=<n> sum=<a>:<b>   (a, b: sums of two 60-bit slices of md5(row text): order-free)
#   SEQ <schema.seq>              last=<v> called=<t|f>
#   OWNER <kind> <name>           <owner>                (relation, routine, type, schema; extension members excepted;
#                                                         pg_database_owner, the default owner of schema public, is shown
#                                                         as the database owner it stands for)
#   EXT <name>                    <version>
#   DB <name>                     encoding provider collate ctype owner
#   ROLE <name>                   its attributes
#   LIMIT role | LIMIT db         <connection limit>
#   SET role|roledb|db <name>     <value>                (ALTER ROLE … SET, … IN DATABASE … SET, ALTER DATABASE … SET)
#   ACL public                    connect=<t|f> temp=<t|f>
#   ACL grantee <role> <priv>     (not carried)          (any other grant on the database)
SETTINGS_SQL="$(cat <<'SQL'
SELECT 'ROLE ' || rolname || E'\t' || 'login=' || rolcanlogin || ' inherit=' || rolinherit || ' createdb=' || rolcreatedb
       || ' createrole=' || rolcreaterole || ' super=' || rolsuper || ' replication=' || rolreplication
       || ' bypassrls=' || rolbypassrls
  FROM pg_roles WHERE rolname = :'r';
SELECT 'LIMIT role' || E'\t' || rolconnlimit FROM pg_roles WHERE rolname = :'r';
SELECT 'LIMIT db' || E'\t' || datconnlimit FROM pg_database WHERE datname = :'d';
SELECT 'SET role ' || split_part(c, '=', 1) || E'\t' || substr(c, strpos(c, '=') + 1)
  FROM pg_roles, unnest(rolconfig) AS c WHERE rolname = :'r';
SELECT 'SET roledb ' || split_part(c, '=', 1) || E'\t' || substr(c, strpos(c, '=') + 1)
  FROM pg_db_role_setting s, unnest(s.setconfig) AS c
 WHERE s.setrole = (SELECT oid FROM pg_roles WHERE rolname = :'r') AND s.setdatabase = (SELECT oid FROM pg_database WHERE datname = :'d');
SELECT 'SET db ' || split_part(c, '=', 1) || E'\t' || substr(c, strpos(c, '=') + 1)
  FROM pg_db_role_setting s, unnest(s.setconfig) AS c
 WHERE s.setrole = 0 AND s.setdatabase = (SELECT oid FROM pg_database WHERE datname = :'d');
SELECT 'ACL public' || E'\t' || 'connect=' || has_database_privilege('public', :'d', 'CONNECT')
       || ' temp=' || has_database_privilege('public', :'d', 'TEMPORARY');
SELECT 'ACL grantee ' || pg_get_userbyid(a.grantee) || ' ' || a.privilege_type || E'\t' || '(not carried)'
  FROM pg_database d, aclexplode(d.datacl) a
 WHERE d.datname = :'d' AND a.grantee <> 0 AND a.grantee <> d.datdba;
SQL
)"
REPORT_SQL="$(cat <<'SQL'
SELECT 'DB ' || datname || E'\t' || 'encoding=' || pg_encoding_to_char(encoding) || ' provider=' || datlocprovider::text
       || ' collate=' || datcollate || ' ctype=' || datctype || ' owner=' || pg_get_userbyid(datdba)
  FROM pg_database WHERE datname = :'d';
SELECT 'EXT ' || extname || E'\t' || extversion FROM pg_extension;
SELECT 'OWNER relation ' || c.oid::regclass::text || E'\t' || pg_get_userbyid(c.relowner)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e');
SELECT 'OWNER routine ' || p.oid::regprocedure::text || E'\t' || pg_get_userbyid(p.proowner)
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e');
SELECT 'OWNER type ' || t.oid::regtype::text || E'\t' || pg_get_userbyid(t.typowner)
  FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
   AND (t.typtype IN ('e', 'r', 'm', 'd') OR (t.typtype = 'c' AND (SELECT c.relkind FROM pg_class c WHERE c.oid = t.typrelid) = 'c'))
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype IN ('e', 'i'));
SELECT 'OWNER schema ' || n.nspname || E'\t' || CASE WHEN pg_get_userbyid(n.nspowner) = 'pg_database_owner'
         THEN (SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = current_database()) ELSE pg_get_userbyid(n.nspowner) END
  FROM pg_namespace n
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema';
SELECT format('SELECT %L || E''\t'' || ''last='' || last_value || '' called='' || is_called FROM %I.%I',
              'SEQ ' || n.nspname || '.' || c.relname, n.nspname, c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind = 'S' AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' ORDER BY 1 \gexec
SELECT format('SELECT %L || E''\t'' || ''rows='' || count(*) || '' sum='' || coalesce(sum((''x'' || substr(h, 1, 15))::bit(60)::bigint), 0)'
              ' || '':'' || coalesce(sum((''x'' || substr(h, 16, 15))::bit(60)::bigint), 0) FROM (SELECT md5(t::text) AS h FROM %I.%I t) s',
              'TABLE ' || n.nspname || '.' || c.relname, n.nspname, c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p') AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' ORDER BY 1 \gexec
SQL
)"

# <side> <outfile>: the full report (settings + objects) of one side, sorted.
report() {
  case "$1" in
    old) printf '%s\n%s\n' "$SETTINGS_SQL" "$REPORT_SQL" | qo -v r="$DB_ROLE" -v d="$DB_NAME" > "$2.raw" || fail 3 "reading the OLD database failed" ;;
    new) printf '%s\n%s\n' "$SETTINGS_SQL" "$REPORT_SQL" | qa -v r="$DB_ROLE" -v d="$DB_NAME" > "$2.raw" || fail 3 "reading the NEW database as $DB_ROLE failed (its sign-in, or the database is missing)" ;;
  esac
  sed '/^$/d' "$2.raw" | LC_ALL=C sort > "$2"
  rm -f "$2.raw"
}

# <old file> <new file> <lenient 0|1>: prints the comparison table; returns 0 when equal. lenient (a trial): a
# sequence whose OLD last value is ahead of the NEW one is DRIFT (the site wrote after the dump), not a difference.
compare() {
  awk -F '\t' -v lenient="$3" '
    function lastv(s) { sub(/^last=/, "", s); sub(/ .*/, "", s); return s + 0 }
    FNR == NR { if ($1 in o) o[$1] = o[$1] "|" $2; else o[$1] = $2; k[$1] = 1; next }
              { if ($1 in n) n[$1] = n[$1] "|" $2; else n[$1] = $2; k[$1] = 1 }
    END {
      for (key in k) {
        ov = (key in o) ? o[key] : "(absent)"; nv = (key in n) ? n[key] : "(absent)"
        if (ov == nv) res = "same"
        else if (lenient == 1 && key ~ /^SEQ / && (key in o) && (key in n) && lastv(o[key]) >= lastv(n[key])) res = "DRIFT"
        else res = "DIFFERENT"
        printf "%s\t%s\t%s\t%s\n", key, ov, nv, res
      }
    }' "$1" "$2" | LC_ALL=C sort > "$WORK/compare.out"
  printf 'copy: %-48s | %-44s | %-44s | %s\n' FACT OLD NEW RESULT
  awk -F '\t' '{ printf "copy: %-48s | %-44s | %-44s | %s\n", $1, $2, $3, $4 }' "$WORK/compare.out"
  same="$(awk -F '\t' '$4 == "same"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  drift="$(awk -F '\t' '$4 == "DRIFT"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  bad="$(awk -F '\t' '$4 == "DIFFERENT"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  log "compared $((same + drift + bad)) facts: $same same, $drift drift (sequences moved by live writes), $bad different"
  rm -f "$WORK/compare.out"
  [ "$bad" = 0 ]
}

# --- the OLD side in one exported snapshot (trial): the dump and the OLD report read the SAME data -------------------
snap_begin() {
  rm -f "$WORK/old.in" "$WORK/old.out" "$WORK/old.rc"
  mkfifo -m 600 "$WORK/old.in"
  (
    printf '%s\n%s\n' "$SETTINGS_SQL" "$REPORT_SQL" > "$WORK/report.sql"
    qo -v r="$DB_ROLE" -v d="$DB_NAME" < "$WORK/old.in" > "$WORK/old.out" 2> "$WORK/old.err"
    echo $? > "$WORK/old.rc"
  ) &
  SNAP_PID=$!
  exec 3> "$WORK/old.in"
  printf '%s\n' "BEGIN ISOLATION LEVEL REPEATABLE READ, READ ONLY;" "SELECT 'SNAPSHOT ' || pg_export_snapshot();" >&3
  n=0
  until grep -q '^SNAPSHOT ' "$WORK/old.out" 2>/dev/null; do
    n=$((n + 1))
    if [ -f "$WORK/old.rc" ] || [ "$n" -gt 300 ]; then
      exec 3>&-
      fail 3 "the OLD snapshot session did not start: $(head -c 300 "$WORK/old.err" 2>/dev/null | tr '\n' ' ')"
    fi
    sleep 0.1
  done
  SNAPSHOT="$(sed -n 's/^SNAPSHOT //p' "$WORK/old.out" | head -1)"
  log "OLD snapshot $SNAPSHOT exported (REPEATABLE READ, READ ONLY)"
}
snap_report_end() { # <outfile>: the OLD report inside the held snapshot, then COMMIT
  printf '\\i %s\nCOMMIT;\n' "$WORK/report.sql" >&3
  exec 3>&-
  wait "$SNAP_PID" || true
  rc="$(cat "$WORK/old.rc" 2>/dev/null || echo 1)"
  [ "$rc" = 0 ] || fail 3 "the OLD report in the snapshot failed: $(head -c 300 "$WORK/old.err" | tr '\n' ' ')"
  grep -v '^SNAPSHOT ' "$WORK/old.out" | sed '/^$/d' | LC_ALL=C sort > "$1"
  rm -f "$WORK/old.in" "$WORK/old.out" "$WORK/old.err" "$WORK/old.rc" "$WORK/report.sql"
}

# --- copy ----------------------------------------------------------------------------------------------------------
new_db_state() { # prints absent | empty | <n> (relations)
  has="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | qm -d postgres -v d="$DB_NAME")" || fail 3 "reading pg_database on NEW failed"
  if [ "$has" = 0 ]; then echo absent; return 0; fi
  rels="$(qm -d "$DB_NAME" -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'")" \
    || fail 3 "reading $DB_NAME on NEW failed"
  if [ "$rels" = 0 ]; then echo empty; else echo "$rels"; fi
}

do_copy() { # <strict 0|1> [snapshot report file]
  need_product; need_master; guard_new_host
  reach_old
  reach_new_master
  st="$(new_db_state)"
  case "$st" in
    absent) log "NEW: database $DB_NAME absent (it will be created)" ;;
    empty) log "NEW: database $DB_NAME exists and is empty (the stats bootstrap's, or a reset left it): restoring into it" ;;
    *) fail 4 "NEW: database $DB_NAME exists and holds $st relation(s) — nothing changed (run reset first; never on a switched product)" ;;
  esac
  others="$(echo "SELECT count(*) FROM pg_stat_activity WHERE usename = :'r' AND datname = :'d' AND pid <> pg_backend_pid();" | qo -v r="$DB_ROLE" -v d="$DB_NAME")" \
    || fail 3 "reading pg_stat_activity on OLD failed"
  if [ "$1" = 1 ]; then
    [ "$others" = 0 ] || fail 9 "$DB_ROLE holds $others other session(s) on $DB_NAME (OLD): the product is not parked — a write after the dump would be lost. Park it (and close any psql), then copy"
    log "OLD: no other $DB_ROLE session on $DB_NAME (parked)"
  else
    log "OLD: $others other $DB_ROLE session(s) on $DB_NAME (trial: the site stays up; the dump is one snapshot)"
  fi
  enc="$(echo "SELECT pg_encoding_to_char(encoding) || ' ' || datlocprovider::text || ' ' || datcollate || ' ' || datctype FROM pg_database WHERE datname = :'d';" | qo -v d="$DB_NAME")" \
    || fail 3 "reading the OLD database's encoding failed"
  # shellcheck disable=SC2086 # the four words split on purpose (set -f: no globbing)
  set -- "$1" $enc
  [ "$2" = UTF8 ] || fail 2 "the OLD database's encoding is $2, not UTF8 (restore_db creates UTF8)"
  [ "$3" = c ] || fail 2 "the OLD database's locale provider is $3, not libc (restore_db creates libc)"
  DB_LC_COLLATE="$4" DB_LC_CTYPE="$5"
  strict="$1"
  log "OLD $DB_NAME: UTF8, libc, collate $DB_LC_COLLATE, ctype $DB_LC_CTYPE"

  umask 077
  mkdir -p "$WORK"
  rm -f "$WORK/db.dump" "$WORK/dump.ok" "$WORK/app.pw"
  t="$(now)"
  snapopt=""
  if [ "$strict" = 0 ]; then snap_begin; snapopt="--snapshot=$SNAPSHOT"; fi
  # shellcheck disable=SC2086 # snapopt is one word or empty
  PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" \
    pg_dump -Fc $snapopt -d "$DB_NAME" -f "$WORK/db.dump" || fail 10 "pg_dump of $DB_NAME from OLD as $DB_ROLE failed (nothing written on NEW)"
  timed dump "$t"
  log "dump: $(wc -c < "$WORK/db.dump" | tr -d ' ') bytes, $(pg_restore -l "$WORK/db.dump" | grep -Ec '^[0-9]+;') TOC entries"
  if [ "$strict" = 0 ]; then
    t="$(now)"; snap_report_end "$WORK/report.old"; timed old-report-in-snapshot "$t"
  fi
  printf '%s' "$APP_PASSWORD" > "$WORK/app.pw"
  : > "$WORK/dump.ok"

  t="$(now)"
  rc=0
  ( export PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$NEW_MASTER_USER" PGPASSWORD="$NEW_MASTER_PASSWORD" \
           DB_NAME DB_ROLE DB_LC_COLLATE DB_LC_CTYPE WORK
    restore_db ) || rc=$?
  rm -f "$WORK/app.pw" "$WORK/db.dump" "$WORK/dump.ok"
  [ "$rc" = 0 ] || fail "$rc" "restore_db on NEW failed (exit $rc; its lines above)"
  timed restore "$t"
  log "COPY_OK db=$DB_NAME role=$DB_ROLE $PGHOST_OLD -> $PGHOST_NEW"
}

# --- settings ------------------------------------------------------------------------------------------------------
hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
# A value from the catalog reaches SQL only as hex (decoded by the server), never spliced as text.
unhex() { printf "convert_from(decode('%s', 'hex'), 'UTF8')" "$(hex "$1")"; }

do_settings() {
  need_product; need_master; guard_new_host
  t="$(now)"
  reach_old
  reach_new_master
  echo "$SETTINGS_SQL" | qo -v r="$DB_ROLE" -v d="$DB_NAME" > "$WORK/settings.raw" || fail 3 "reading the OLD settings failed"
  sed '/^$/d' "$WORK/settings.raw" | LC_ALL=C sort > "$WORK/settings.old"
  sed 's/^/copy: OLD /' "$WORK/settings.old"
  if grep -q '^ACL grantee ' "$WORK/settings.old"; then
    fail 12 "the OLD database grants privileges to another role (ACL grantee lines above): not carried; a person decides"
  fi
  has="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | qm -d postgres -v d="$DB_NAME")" || fail 3 "reading pg_database on NEW failed"
  [ "$has" = 1 ] || fail 2 "NEW: database $DB_NAME does not exist (copy first)"
  tab="$(printf '\t')"
  # Applied as the NEW master: RESET ALL first (so the NEW side ends EQUAL, not merely a superset); each setting set
  # with set_config (is_local) and stored FROM CURRENT inside its own transaction.
  {
    echo "SELECT format('ALTER ROLE %I RESET ALL', :'r') \gexec"
    echo "SELECT format('ALTER ROLE %I IN DATABASE %I RESET ALL', :'r', :'d') \gexec"
    echo "SELECT format('ALTER DATABASE %I RESET ALL', :'d') \gexec"
    while IFS="$tab" read -r key val; do
      case "$key" in
        "LIMIT role")
          printf '%s' "$val" | grep -Eq '^-?[0-9]+$' || { printf '%s\n' '\echo SKIP_BAD_VALUE'; continue; }
          echo "SELECT format('ALTER ROLE %I CONNECTION LIMIT %s', :'r', $val) \gexec" ;;
        "LIMIT db")
          printf '%s' "$val" | grep -Eq '^-?[0-9]+$' || { printf '%s\n' '\echo SKIP_BAD_VALUE'; continue; }
          echo "SELECT format('ALTER DATABASE %I CONNECTION LIMIT %s', :'d', $val) \gexec" ;;
        "SET "*)
          rest="${key#SET }"; scope="${rest%% *}"; name="${rest#* }"
          k="$(unhex "$name")" v="$(unhex "$val")"
          echo "BEGIN;"
          echo "SELECT set_config($k, $v, true) IS NOT NULL AS set_ok \gset"
          case "$scope" in
            role) echo "SELECT format('ALTER ROLE %I SET %I FROM CURRENT', :'r', $k) \gexec" ;;
            roledb) echo "SELECT format('ALTER ROLE %I IN DATABASE %I SET %I FROM CURRENT', :'r', :'d', $k) \gexec" ;;
            db) echo "SELECT format('ALTER DATABASE %I SET %I FROM CURRENT', :'d', $k) \gexec" ;;
            *) printf '%s\n' '\echo SKIP_BAD_SCOPE' ;;
          esac
          echo "COMMIT;" ;;
        "ACL public")
          case "$val" in *connect=false*) echo "SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'d') \gexec" ;;
                         *) echo "SELECT format('GRANT CONNECT ON DATABASE %I TO PUBLIC', :'d') \gexec" ;; esac
          case "$val" in *temp=false*) echo "SELECT format('REVOKE TEMPORARY ON DATABASE %I FROM PUBLIC', :'d') \gexec" ;;
                         *) echo "SELECT format('GRANT TEMPORARY ON DATABASE %I TO PUBLIC', :'d') \gexec" ;; esac ;;
        "ROLE "*) ;; # the attributes are restore_db's (re-asserted there); compared below, never copied
      esac
    done < "$WORK/settings.old"
  } > "$WORK/settings.apply.sql"
  if grep -q 'SKIP_BAD' "$WORK/settings.apply.sql"; then fail 12 "a connection limit or setting scope on OLD is malformed: not carried"; fi
  qm -d postgres -v r="$DB_ROLE" -v d="$DB_NAME" -f "$WORK/settings.apply.sql" || fail 12 "applying the settings on NEW failed (nothing after the failing statement ran)"
  echo "$SETTINGS_SQL" | qm -d postgres -v r="$DB_ROLE" -v d="$DB_NAME" > "$WORK/settings.raw" || fail 3 "reading the NEW settings failed"
  sed '/^$/d' "$WORK/settings.raw" | LC_ALL=C sort > "$WORK/settings.new"
  rm -f "$WORK/settings.apply.sql" "$WORK/settings.raw"
  compare "$WORK/settings.old" "$WORK/settings.new" 0 || fail 12 "the NEW settings differ from the OLD ones after the apply"
  rm -f "$WORK/settings.old" "$WORK/settings.new"
  timed settings "$t"
  log "SETTINGS_OK db=$DB_NAME role=$DB_ROLE"
}

# --- verify --------------------------------------------------------------------------------------------------------
do_verify() { # [old report already taken in the dump's snapshot: 1]
  need_product
  t="$(now)"
  if [ "${1:-0}" = 1 ]; then
    log "OLD side: read in the dump's snapshot"
  else
    reach_old
    report old "$WORK/report.old"
  fi
  wait_host "$PGHOST_NEW" "${PGPORT_NEW:-5432}"
  report new "$WORK/report.new"
  log "NEW side read as $DB_ROLE (its own sign-in on NEW: ok)"
  if compare "$WORK/report.old" "$WORK/report.new" "${1:-0}"; then
    timed verify "$t"
    log "VERIFY_OK db=$DB_NAME: $(grep -c '^TABLE ' "$WORK/report.new") tables, $(grep -c '^SEQ ' "$WORK/report.new") sequences, $(grep -c '^OWNER ' "$WORK/report.new") owned objects equal"
    rm -f "$WORK/report.old" "$WORK/report.new"
    return 0
  fi
  timed verify "$t"
  return 11
}

# --- reset ---------------------------------------------------------------------------------------------------------
do_reset() {
  need_product; need_master; guard_new_host
  t="$(now)"
  reach_new_master
  has="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | qm -d postgres -v d="$DB_NAME")" || fail 3 "reading pg_database on NEW failed"
  if [ "$has" = 0 ]; then log "RESET_OK database $DB_NAME absent on NEW: nothing to drop"; timed reset "$t"; return 0; fi
  sess="$(echo "SELECT coalesce(string_agg(usename || ':' || n, ' '), '') FROM (SELECT usename, count(*) n FROM pg_stat_activity WHERE datname = :'d' AND pid <> pg_backend_pid() GROUP BY 1) s;" | qm -d postgres -v d="$DB_NAME")" \
    || fail 3 "reading pg_stat_activity on NEW failed"
  [ -z "$sess" ] || fail 13 "sessions on $DB_NAME (NEW): $sess — refusing (a switched product is live on it; nothing dropped)"
  echo "SELECT format('DROP DATABASE %I', :'d') \gexec" | qm -d postgres -v d="$DB_NAME" \
    || fail 13 "DROP DATABASE $DB_NAME on NEW refused (a session arrived?): nothing dropped"
  timed reset "$t"
  log "RESET_OK dropped database $DB_NAME on $PGHOST_NEW (role $DB_ROLE kept)"
}

# --- reach (V2) ----------------------------------------------------------------------------------------------------
do_reach() {
  : "${REACH_TARGETS:?REACH_TARGETS is not set (host:port, space separated)}"
  command -v nc >/dev/null 2>&1 || fail 2 "no nc in this image: the probe cannot run"
  open=""
  for tg in $REACH_TARGETS; do
    h="${tg%:*}" p="${tg##*:}"
    { [ -n "$h" ] && [ "$h" != "$tg" ] && printf '%s' "$p" | grep -Eq '^[0-9]{1,5}$'; } || fail 2 "bad target '$tg' (host:port)"
    if nc -z -w 5 "$h" "$p" >/dev/null 2>&1; then log "$tg OPEN"; open="$open $tg"; else log "$tg BLOCKED"; fi
  done
  # shellcheck disable=SC2086
  have="$(printf '%s\n' $open | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ')"
  # shellcheck disable=SC2086
  want="$(printf '%s\n' ${EXPECT_OPEN:-} | sed '/^$/d' | LC_ALL=C sort -u | tr '\n' ' ')"
  [ "$have" = "$want" ] || fail 8 "OPEN set { $have} differs from EXPECT_OPEN { $want}"
  log "REACH_OK open={ $have}"
}

mkdir -p "$WORK"
case "$MODE" in
  copy) log "MODE=copy product=${PRODUCT:-?}"; do_copy 1; times_summary ;;
  trial)
    log "MODE=trial product=${PRODUCT:-?} (copy -> settings -> verify -> reset; the site stays up)"
    do_copy 0
    do_settings
    if do_verify 1; then
      do_reset
      times_summary
      log "TRIAL_OK product=$PRODUCT (the NEW database was dropped again: ready for the real copy)"
    else
      times_summary
      fail 11 "TRIAL: OLD and NEW differ (DIFFERENT lines above). The NEW database is LEFT for inspection; clear it with reset"
    fi
    ;;
  settings) log "MODE=settings product=${PRODUCT:-?}"; do_settings; times_summary ;;
  verify)
    log "MODE=verify product=${PRODUCT:-?}"
    do_verify 0 || { times_summary; fail 11 "VERIFY: OLD and NEW differ (DIFFERENT lines above)"; }
    times_summary
    ;;
  reset) log "MODE=reset product=${PRODUCT:-?}"; do_reset; times_summary ;;
  reach) do_reach ;;
  "") fail 2 "MODE is not set (copy | trial | settings | verify | reset | reach): nothing done" ;;
  *) fail 2 "unknown MODE '$MODE'" ;;
esac
