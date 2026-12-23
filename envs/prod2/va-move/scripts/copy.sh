#!/bin/sh
# The move's copy task (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10): gkoi-prod2-move-db-<product>, image gkoi/ci-postgres =
# postgres:16.15-alpine. Its command is restore.sh (the library) followed by this file, both without their comment
# lines. ONE product: its database moves from the OLD instance (us-west-2) to the NEW one (us-east-1). Run by
# tools/gkoi-move-db. By MODE (a RunTask override; the task definition sets none, so a bare run does nothing):
#   trial        copy -> settings -> verify -> reset with the product UP: no parked check; the dump runs in an exported
#                REPEATABLE READ snapshot and the OLD side of the verify is read in that SAME snapshot, so the comparison
#                is exact while the product writes (sequences excepted: not transactional — a sequence ahead on the OLD
#                side is DRIFT, not a failure, in a trial only). A failure drops what this run made, nothing else.
#   trial-keep   the same without the reset: the copy stays for the idle boot (P7). Not for the engine (exit 2): its API
#                ends streams it finds in its database.
#   create-empty the engine only: the role and an EMPTY database (P7).
#   copy         the switch's copy, product PARKED. "Parked" is checked IN THE DATABASE, which is stronger than a task
#                count (it also catches a psql, a migrator, a forgotten worker): REFUSES (exit 9) while ANY role holds a
#                session on the OLD database (RDS's own rdsadmin excepted), and again AFTER the dump: a session then, or
#                a changed write counter, fails the copy (exit 9) before anything is written on NEW. Refuses (exit 4)
#                when the NEW database holds relations. Dumps AS THE APP ROLE (pg_dump -Fc, a read-only session) to the
#                task volume, then restore_db on NEW as the NEW master: the SAME password, the OLD database's encoding /
#                collation, the grants, ONE transaction, the ownership proof, the app's own sign-in.
#   settings     reads the role's and the database's settings on OLD (ALTER ROLE … SET, ALTER ROLE … IN DATABASE … SET,
#                ALTER DATABASE … SET, both connection limits, PUBLIC's CONNECT / TEMPORARY), prints them, applies them
#                on NEW as the NEW master (RESET ALL first, so NEW ends EQUAL), and compares them WITH the role's
#                attributes. A database grant to any other role is printed and refused (exit 12: not carried).
#   verify       the SCHEMA (pg_dump --schema-only of both sides, normalised, must be the same text); for EVERY table the
#                exact count(*) and an order-independent checksum of its rows, OLD vs NEW; every sequence;
#                large objects; the grants of every relation, sequence, schema, routine, type and large object
#                and the default privileges (grantor dropped, a NULL ACL = its default); the settings and role
#                attributes; encoding / collation / ctype; the owner of every object; the extensions. Requires ZERO
#                other sessions on OLD (exit 9), prints a table and "FRESHNESS <token>" (the OLD write counters + a hash
#                of its table / sequence / large-object facts). Exit 11 on any difference. Read-only on both hosts.
#   ready        the switch gate: READY_FRESHNESS (a verify's token) must still equal OLD's token now, zero other sessions
#                on OLD AND on NEW, and the full comparison equal. Exit 14 when not ready, 11 on a difference.
#   fence        after a green ready (READY_FRESHNESS again): REVOKE CONNECT on the OLD database from PUBLIC and from the
#                app role (which owns it), the prior grant recorded in the database's COMMENT; ends the app role's
#                leftover sessions; then reads the write counters once more IN THE SAME SESSION. A write since the ready
#                (exit 14) or another role's session (exit 16) takes the fence off again: it is whole or not there.
#   unfence      BACK (runbook E): re-grants CONNECT as recorded, clears the comment.
#   reset        DROP DATABASE <the product's database> on NEW — that database only, never a role, never WITH (FORCE):
#                any session on it makes it refuse (exit 13).
#   reach        for each host:port in REACH_TARGETS a 5 s TCP probe: OPEN or BLOCKED; exit 8 unless the OPEN set equals
#                EXPECT_OPEN. Then signs in on OLD as the app role and on NEW as the master (exit 3).
# TWO LOCKS on everything that writes to NEW (exit 15): CONTROL_HOME (the home of the last va-move apply) must be usw2;
#   and the OLD database must not be fenced: a fence means the copy on NEW is the FINAL one. unfence needs usw2 too.
# THE HOST GUARDS run before any connection and have no switch (exit 2): NEW must be
#   gkoi-prod2-pg-<PRODUCT>.….us-east-1.rds.amazonaws.com, OLD gkoi-prod2-pg-<PRODUCT>.….us-west-2.rds.amazonaws.com.
#   The local proof gives its containers such names.
# OLD is reached ONLY as the app role; every session there is read-only by its connection options except the one of fence /
#   unfence (qf), which changes only the database's CONNECT grants and comment. The task holds no OLD master.
# LIMITS ON OLD, so that the live product never queues behind a rehearsal: 5 s for any lock (exit 17), 10 min a statement
#   and a dump, 2 min idle in a transaction; and in a trial a watcher looks every 2 s and ends this task's own session as
#   soon as another session waits for it (exit 17).
# ONE TASK PER PRODUCT: a session on NEW holds an advisory lock from before the first look to the end; a second task exits
#   18 and touches nothing. Not reach (it only looks) and not unfence (BACK must work when NEW does not answer).
# A read that FAILED is never "nobody there": it ends the run (exit 3).
# Every mode prints "TIME <phase> <seconds>" lines and a TIMES summary.
# Environment: MODE, PRODUCT (cms, engine, fm, stats), CONTROL_HOME (usw2 | use1), DB_NAME, DB_ROLE, PGHOST_OLD,
#   PGPORT_OLD, PGHOST_NEW, PGPORT_NEW, PGSSLMODE, WORK; secrets APP_PASSWORD, NEW_MASTER_USER, NEW_MASTER_PASSWORD;
#   READY_FRESHNESS (ready, fence); REACH_TARGETS, EXPECT_OPEN (reach).
# Never prints a secret: passwords travel in the environment of each psql / pg_dump call only, never on an argv.
# Exit: 0 ok · 2 bad input or a wrong host · 3 a host unreachable / sign-in refused / a read failed · 4 the NEW database
#   exists and is not empty · 5 / 6 / 7 restore.sh (a statement or the restore failed / ownership proof / the role
#   cannot sign in) · 8 the reach set differs · 9 not parked: a session on (or a write to) OLD · 10 the dump failed ·
#   11 OLD and NEW differ · 12 settings not carried or not equal · 13 reset refused (sessions on the database) · 14 a
#   write since the verify, or a session · 15 locked (home use1, or OLD is fenced) · 16 fence: another role is on OLD ·
#   17 a schema change or lock was in progress on OLD: retry · 18 another task of this product runs, or this one's lock
#   was lost.
set -f # no globbing: names are split on whitespace, never expanded
trap '' PIPE # a psql that dies behind a fifo is reported below, not a silent death of this shell
unset PGHOSTADDR PGSERVICE PGSERVICEFILE PGPASSFILE PGOPTIONS PGDATABASE # libpq would let these win over the guards

log() { printf 'copy: %s\n' "$*"; }
fail() { c="$1"; shift; printf 'copy: ERROR: %s\n' "$*" >&2; exit "$c"; }

MODE="${MODE:-}"
WORK="${WORK:-/work}"
export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10 PGAPPNAME=gkoi-move-db
T0="$(cut -d' ' -f1 /proc/uptime)"

now() { cut -d' ' -f1 /proc/uptime; }
since() { awk -v a="$1" -v b="$(now)" 'BEGIN { printf "%.2f", b - a }'; }
# Phase times go to a file too, so a phase run in a subshell (trial) still reaches the summary.
timed() { # <phase> <start>
  t="$(since "$2")"
  log "TIME $1 ${t}s"
  printf ' %s=%ss' "$1" "$t" >> "$WORK/times.txt"
}
times_summary() { log "TIMES$(cat "$WORK/times.txt" 2>/dev/null) total=$(since "$T0")s"; }

need_product() {
  case "${PRODUCT:-}" in cms | engine | fm | stats) ;; *) fail 2 "PRODUCT must be cms, engine, fm or stats (got '${PRODUCT:-}')" ;; esac
  case "${CONTROL_HOME:-}" in usw2 | use1) ;; *) fail 2 "CONTROL_HOME must be usw2 or use1 (got '${CONTROL_HOME:-}'): the task definition sets it from envs/prod2/control-home.json" ;; esac
  : "${DB_NAME:?DB_NAME is not set}" "${DB_ROLE:?DB_ROLE is not set}"
  ident_ok "$DB_NAME" || fail 2 "DB_NAME '$DB_NAME' is not a plain identifier"
  ident_ok "$DB_ROLE" || fail 2 "DB_ROLE '$DB_ROLE' is not a plain identifier"
  case "$DB_NAME" in postgres | template0 | template1 | rdsadmin) fail 2 "DB_NAME '$DB_NAME' is a system database" ;; esac
  [ -n "${PGHOST_OLD:-}" ] || fail 2 "PGHOST_OLD is not set"
  [ -n "${PGHOST_NEW:-}" ] || fail 2 "PGHOST_NEW is not set"
  [ -n "${APP_PASSWORD:-}" ] || fail 2 "APP_PASSWORD is empty (the app's DB password secret)"
  guard_host NEW "$PGHOST_NEW" us-east-1
  guard_host OLD "$PGHOST_OLD" us-west-2
}
# The one door to a host: every mode passes here (need_product) before any connection.
guard_host() { # <NEW | OLD> <host> <region>
  h="$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')"
  case "$h" in
    *[!a-z0-9.-]*) fail 2 "PGHOST_$1 '$2' is not one plain host name: refusing" ;;
    "gkoi-prod2-pg-$PRODUCT".*".$3.rds.amazonaws.com") ;;
    *) fail 2 "PGHOST_$1 '$2' is not the $PRODUCT instance in $3 (gkoi-prod2-pg-$PRODUCT.….$3.rds.amazonaws.com): refusing" ;;
  esac
}
need_master() {
  [ -n "${NEW_MASTER_USER:-}" ] || fail 2 "NEW_MASTER_USER is empty (the NEW instance's master secret)"
  [ -n "${NEW_MASTER_PASSWORD:-}" ] || fail 2 "NEW_MASTER_PASSWORD is empty (the NEW instance's master secret)"
  [ "$NEW_MASTER_USER" != "$DB_ROLE" ] || fail 2 "the NEW master is $DB_ROLE: refusing"
  return 0
}
need_usw2() { # <mode>
  [ "$CONTROL_HOME" = usw2 ] || fail 15 "$1: the control plane's home is us-east-1 (CONTROL_HOME, as va-move was applied): NEW is the LIVE side; only verify, reach and fence run now"
}
# The two locks of the header, for every mode that writes to NEW (or judges it): home = usw2, and OLD not fenced.
need_open() { # <mode>
  need_usw2 "$1"
  cur="$(fence_comment)" || exit 3
  case "$cur" in
    "") ;;
    "$FENCE_TAG "*) fail 15 "$1: the OLD database is fenced ($cur): the copy on NEW is the FINAL one. Unfence first (BACK)" ;;
    *) fail 2 "$1: OLD $DB_NAME carries a comment that is not a fence record: '$cur'. The fence needs that place: a person decides" ;; # told in the rehearsal, not at S6
  esac
}

# The session settings every read uses on BOTH sides, so a row's text form (timestamps, floats, bytea, money, names)
# never depends on the role's or the database's own settings (which `settings` may not have carried yet).
READ_OPTS="-c default_transaction_read_only=on -c statement_timeout=600000 -c lock_timeout=5000 -c idle_in_transaction_session_timeout=120000 -c TimeZone=UTC -c DateStyle=ISO,YMD -c IntervalStyle=postgres -c extra_float_digits=3 -c bytea_output=hex -c lc_monetary=C -c search_path=pg_catalog"

# OLD: the app role, read-only, its own database. NEW as the app role (verify), read-only. NEW as the master (writes).
# qp: OLD's postgres database, read-only (it answers when the product's database is fenced, too).
# qf <database>: OLD as the app role, read-write: do_fence and do_unfence only (the database's CONNECT grants + comment).
qo() { PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB_NAME" "$@"; }
qa() { PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB_NAME" "$@"; }
qm() { PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$NEW_MASTER_USER" PGPASSWORD="$NEW_MASTER_PASSWORD" psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }
qp() { PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" psql -X -q -At -v ON_ERROR_STOP=1 -d postgres "$@"; }
qf() { fdb="$1"; shift; PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="-c statement_timeout=30000 -c lock_timeout=5000 -c search_path=pg_catalog" psql -X -q -At -v ON_ERROR_STOP=1 -d "$fdb" "$@"; }

# pg_dump sets the three timeouts to 0 itself: its own lock limit, and `timeout` for the whole.
dump_old() { # <pg_dump argument …>
  rc=0
  PGHOST="$PGHOST_OLD" PGPORT="${PGPORT_OLD:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" \
    timeout 600 pg_dump --lock-wait-timeout=5000 -d "$DB_NAME" "$@" 2> "$WORK/dump.err" || rc=$?
  [ "$rc" = 0 ] || lock_stop "$WORK/dump.err" "|due to statement timeout"
  return "$rc"
}
# <stderr file> [<more>]: prints it; exit 17 when it tells of a lock (pg_dump's lock limit is a statement timeout) or of
# the watcher's end of our session.
lock_stop() {
  cat "$1" >&2
  [ -z "${WATCH_PID:-}" ] || sleep 3 # the watcher notes what it ended a moment after we feel it
  if [ -f "$WORK/unblocked" ] || grep -qE "due to lock timeout|due to administrator command${2:-}" "$1"; then
    fail 17 "a schema change or lock was in progress on $DB_NAME (OLD); retry"
  fi
}

# The one-task-per-product lock (header). Its session sits on NEW's postgres database: advisory locks are per database,
# and there it is no session "on the product's database". It ends with this shell (fd 4), or when the host goes.
need_lock() { # <mode>
  [ -z "${LOCKED:-}" ] || return 0 # trial: held by the outer shell
  wait_host "$PGHOST_NEW" "${PGPORT_NEW:-5432}"
  rm -f "$WORK/lock.in" "$WORK/lock.out" "$WORK/lock.gone"
  mkfifo -m 600 "$WORK/lock.in"
  (
    PGOPTIONS="-c idle_session_timeout=0 -c tcp_keepalives_idle=30 -c tcp_keepalives_interval=10 -c tcp_keepalives_count=3" \
      qm -d postgres < "$WORK/lock.in" > "$WORK/lock.out"
    : > "$WORK/lock.gone"
  ) &
  exec 4> "$WORK/lock.in"
  echo "SELECT 'LOCK ' || pg_try_advisory_lock(hashtext('gkoi-move-db'), hashtext('$PRODUCT'));" >&4
  until grep -q '^LOCK ' "$WORK/lock.out" 2>/dev/null; do
    [ ! -f "$WORK/lock.gone" ] || fail 3 "$1: cannot sign in to the NEW host $PGHOST_NEW as the NEW master"
    sleep 0.1
  done
  grep -qx 'LOCK true' "$WORK/lock.out" || fail 18 "$1: another task for $PRODUCT is running (it holds the lock on NEW): nothing done"
  LOCKED=1
}
still_locked() { [ ! -f "$WORK/lock.gone" ] || fail 18 "this task's lock on NEW was lost (its session ended): stopping before the next write"; }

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

# The fence record of the OLD database (its COMMENT), read on the postgres database: it answers when fenced, too.
FENCE_TAG="gkoi-fence"
fence_comment() {
  wait_host "$PGHOST_OLD" "${PGPORT_OLD:-5432}"
  echo "SELECT coalesce(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = :'d';" | qp -v d="$DB_NAME" \
    || fail 3 "cannot sign in to postgres on the OLD host $PGHOST_OLD as $DB_ROLE"
}

# --- sessions and write counters -----------------------------------------------------------------------------------
# Other CLIENT sessions on the database, any role, as "role:count ..." (empty = none). RDS's own (rdsadmin) excepted.
# A non-superuser sees another role's row with usename and datname but backend_type NULL: a row with a user is a
# client session unless it says otherwise (autovacuum and other background workers carry no user).
SESSIONS_Q="SELECT coalesce(string_agg(u || ':' || n, ' ' ORDER BY u), '') FROM (SELECT usename u, count(*) n FROM pg_stat_activity WHERE datname = :'d' AND pid <> pg_backend_pid() AND usename IS NOT NULL AND usename <> 'rdsadmin' AND coalesce(backend_type, 'client backend') = 'client backend' GROUP BY 1) s"
SESSIONS_SQL="$SESSIONS_Q;"
sessions_old() { echo "$SESSIONS_SQL" | qo -v d="$DB_NAME" || fail 3 "reading pg_stat_activity on OLD failed"; }
sessions_new() { echo "$SESSIONS_SQL" | qm -d postgres -v d="$DB_NAME" || fail 3 "reading pg_stat_activity on NEW failed"; }
# The OLD database's cumulative write counters, over the USER tables. With no session open, every backend has flushed its
# counts at exit, so an unchanged triple means no row was inserted, updated or deleted in between (our own reads change
# none). Not pg_stat_database: that one also counts the catalog rows an autovacuum ANALYZE writes, and such a run is
# likely in the very minutes after the services stop.
COUNTERS_Q="SELECT 'ins=' || coalesce(sum(n_tup_ins), 0) || ',upd=' || coalesce(sum(n_tup_upd), 0) || ',del=' || coalesce(sum(n_tup_del), 0) FROM pg_stat_user_tables"
counters_old() { qo -c "$COUNTERS_Q" || fail 3 "reading the write counters on OLD failed"; }
sessions_opened_old() {
  echo "SELECT sessions FROM pg_stat_database WHERE datname = :'d';" | qo -v d="$DB_NAME" 2>/dev/null || echo "?"
}
require_no_old_sessions() { # <exit code> <what>
  s="$(sessions_old)" || exit $?
  [ -z "$s" ] || fail "$1" "$2: other session(s) on $DB_NAME (OLD): $s — the product is not parked (stop them; RDS's rdsadmin excepted)"
}

# --- the report: one "KEY<TAB>VALUE" line per fact, identical SQL on both sides, sorted -----------------------------
#   TABLE <schema.table>              rows=<n> sum=<a>:<b>   (sums of two 60-bit slices of md5(row text): order-free)
#   SEQ <schema.seq>                  last=<v> called=<t|f>
#   LO count | LO data                <n> | <a>:<b>          (large objects: count + the same checksum of their bytes)
#   OWNER <kind> <name>               <owner>                (relation, routine, type, schema; extension members
#                                                             excepted; pg_database_owner shown as the owner it means)
#   ACL <kind> <name> <grantee> <priv> grantable=<t|f>       (relation, sequence, schema, routine, type, lo: every
#                                                             grant; a NULL ACL = acldefault; grantor dropped)
#   DEFACL <role> <schema|*> <type> <grantee> <priv>  grantable=<t|f>   (ALTER DEFAULT PRIVILEGES)
#   EXT <name>                        <version>
#   DB <name>                         encoding provider collate ctype owner
#   ROLE <name> <attribute>           <value>                (login, inherit, createdb, createrole, superuser, …)
#   LIMIT role | LIMIT db             <connection limit>
#   SET role|roledb|db <name>         <value>                (ALTER ROLE … SET, … IN DATABASE … SET, ALTER DATABASE … SET)
#   DBACL public                      connect=<t|f> temp=<t|f>
#   DBACL grantee <role> <priv>       (not carried)          (any other grant on the database)
SETTINGS_SQL="$(cat <<'SQL'
SELECT 'ROLE ' || r.rolname || ' ' || a.k || E'\t' || a.v
  FROM pg_roles r, LATERAL (VALUES ('login', r.rolcanlogin::text), ('inherit', r.rolinherit::text),
       ('createdb', r.rolcreatedb::text), ('createrole', r.rolcreaterole::text), ('superuser', r.rolsuper::text),
       ('replication', r.rolreplication::text), ('bypassrls', r.rolbypassrls::text),
       ('valid_until', coalesce(to_char(r.rolvaliduntil AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS'), 'none'))) a(k, v)
 WHERE r.rolname = :'r';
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
SELECT 'DBACL public' || E'\t' || 'connect=' || has_database_privilege('public', :'d', 'CONNECT')
       || ' temp=' || has_database_privilege('public', :'d', 'TEMPORARY');
SELECT 'DBACL grantee ' || pg_get_userbyid(a.grantee) || ' ' || a.privilege_type || E'\t' || '(not carried)'
  FROM pg_database d, aclexplode(d.datacl) a
 WHERE d.datname = :'d' AND a.grantee <> 0 AND a.grantee <> d.datdba;
SQL
)"
# The grantee as a name: PUBLIC for 0, and pg_database_owner as the database owner it stands for (as OWNER does).
GRANTEE="CASE WHEN a.grantee = 0 THEN 'PUBLIC' WHEN pg_get_userbyid(a.grantee) = 'pg_database_owner' THEN (SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = current_database()) ELSE pg_get_userbyid(a.grantee) END"
USER_NS="n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'"
REPORT_SQL="$(cat <<SQL
SELECT 'DB ' || datname || E'\t' || 'encoding=' || pg_encoding_to_char(encoding) || ' provider=' || datlocprovider::text
       || ' collate=' || datcollate || ' ctype=' || datctype || ' owner=' || pg_get_userbyid(datdba)
  FROM pg_database WHERE datname = :'d';
SELECT 'EXT ' || extname || E'\t' || extversion FROM pg_extension;
SELECT 'OWNER relation ' || c.oid::regclass::text || E'\t' || pg_get_userbyid(c.relowner)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE $USER_NS AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e');
SELECT 'OWNER routine ' || p.oid::regprocedure::text || E'\t' || pg_get_userbyid(p.proowner)
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
 WHERE $USER_NS
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e');
SELECT 'OWNER type ' || t.oid::regtype::text || E'\t' || pg_get_userbyid(t.typowner)
  FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
 WHERE $USER_NS
   AND (t.typtype IN ('e', 'r', 'm', 'd') OR (t.typtype = 'c' AND (SELECT c.relkind FROM pg_class c WHERE c.oid = t.typrelid) = 'c'))
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype IN ('e', 'i'));
SELECT 'OWNER schema ' || n.nspname || E'\t' || CASE WHEN pg_get_userbyid(n.nspowner) = 'pg_database_owner'
         THEN (SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = current_database()) ELSE pg_get_userbyid(n.nspowner) END
  FROM pg_namespace n
 WHERE $USER_NS;
SELECT 'ACL ' || CASE WHEN c.relkind = 'S' THEN 'sequence ' ELSE 'relation ' END || c.oid::regclass::text || ' ' || $GRANTEE || ' '
       || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace,
       aclexplode(coalesce(c.relacl, acldefault(CASE WHEN c.relkind = 'S' THEN 's' ELSE 'r' END::"char", c.relowner))) a
 WHERE $USER_NS AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e');
SELECT 'ACL schema ' || n.nspname || ' ' || $GRANTEE || ' ' || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a
 WHERE $USER_NS;
SELECT 'ACL routine ' || p.oid::regprocedure::text || ' ' || $GRANTEE || ' ' || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
 WHERE $USER_NS
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e');
SELECT 'ACL type ' || t.oid::regtype::text || ' ' || $GRANTEE || ' ' || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace, aclexplode(coalesce(t.typacl, acldefault('T', t.typowner))) a
 WHERE $USER_NS AND t.typtype IN ('e', 'r', 'm', 'd')
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype IN ('e', 'i'));
SELECT 'ACL lo ' || l.oid || ' ' || $GRANTEE || ' ' || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_largeobject_metadata l, aclexplode(coalesce(l.lomacl, acldefault('L', l.lomowner))) a;
SELECT 'DEFACL ' || pg_get_userbyid(d.defaclrole) || ' ' || coalesce(n.nspname, '*') || ' ' || d.defaclobjtype::text || ' ' || $GRANTEE
       || ' ' || a.privilege_type || E'\t' || 'grantable=' || a.is_grantable
  FROM pg_default_acl d LEFT JOIN pg_namespace n ON n.oid = d.defaclnamespace, aclexplode(d.defaclacl) a;
SELECT 'LO count' || E'\t' || count(*) FROM pg_largeobject_metadata;
SELECT 'LO data' || E'\t' || coalesce(sum(('x' || substr(h, 1, 15))::bit(60)::bigint), 0) || ':'
       || coalesce(sum(('x' || substr(h, 16, 15))::bit(60)::bigint), 0)
  FROM (SELECT md5(l.oid::text || ':' || md5(lo_get(l.oid))) AS h FROM pg_largeobject_metadata l) s;
SELECT format('SELECT %L || E''\t'' || ''last='' || last_value || '' called='' || is_called FROM %I.%I',
              'SEQ ' || n.nspname || '.' || c.relname, n.nspname, c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind = 'S' AND $USER_NS ORDER BY 1 \gexec
SELECT format('SELECT %L || E''\t'' || ''rows='' || count(*) || '' sum='' || coalesce(sum((''x'' || substr(h, 1, 15))::bit(60)::bigint), 0)'
              ' || '':'' || coalesce(sum((''x'' || substr(h, 16, 15))::bit(60)::bigint), 0) FROM (SELECT md5(t::text) AS h FROM %I.%I t) s',
              'TABLE ' || n.nspname || '.' || c.relname, n.nspname, c.relname)
  FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p') AND $USER_NS ORDER BY 1 \gexec
SQL
)"

# <side> <outfile>: the full report (settings + objects) of one side, sorted.
report() {
  case "$1" in
    old) printf '%s\n%s\n' "$SETTINGS_SQL" "$REPORT_SQL" | qo -v r="$DB_ROLE" -v d="$DB_NAME" > "$2.raw" 2> "$WORK/read.err" || { lock_stop "$WORK/read.err"; fail 3 "reading the OLD database failed"; } ;;
    new) printf '%s\n%s\n' "$SETTINGS_SQL" "$REPORT_SQL" | qa -v r="$DB_ROLE" -v d="$DB_NAME" > "$2.raw" || fail 3 "reading the NEW database as $DB_ROLE failed (its sign-in, or the database is missing)" ;;
  esac
  sed '/^$/d' "$2.raw" | LC_ALL=C sort > "$2" || fail 3 "writing the $1 report failed"
  rm -f "$2.raw"
  whole_report "$2"
}
whole_report() { grep -q "^DB $DB_NAME	" "$1" || fail 3 "the report $1 is incomplete"; } # two empty reports would be equal

# --- the schema: tables, columns, defaults, constraints, indexes, views, functions, triggers … as pg_dump writes them ---
# Left out: owners and grants (facts of the report above), schema public itself (template0 brings it; its owner is a fact),
# plpgsql, blank lines, the "Dumped from / by" lines. One rewrite: `varchar IN (…)` prints its casts another way after
# every restore, so on such lines the casts and brackets go, on both sides.
schema() { # <old | new> [<pg_dump argument>] → $WORK/schema.<side>
  set -- "$1" --schema-only --no-owner --no-privileges --restrict-key=move -f "$WORK/schema.raw" ${2:+"$2"}
  side="$1"; shift
  case "$side" in
    old) dump_old "$@" || fail 3 "reading the OLD schema failed" ;;
    new) PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$DB_ROLE" PGPASSWORD="$APP_PASSWORD" PGOPTIONS="$READ_OPTS" \
           timeout 600 pg_dump --lock-wait-timeout=5000 -d "$DB_NAME" "$@" || fail 3 "reading the NEW schema as $DB_ROLE failed" ;;
  esac
  grep -q '^-- PostgreSQL database dump complete' "$WORK/schema.raw" || fail 3 "the $side schema dump is incomplete"
  awk '/^-- (Dumped (from|by) |PostgreSQL database dump)/ || /^\\(un)?restrict / || /^(--)?$/ { next }
       /^-- Name: / { skip = ($0 ~ /^-- Name: (public; Type: SCHEMA|SCHEMA public; Type: COMMENT|(EXTENSION )?plpgsql; Type: )/) }
       !skip' "$WORK/schema.raw" \
    | sed '/ARRAY\[.*::character varying/{s/::character varying//g;s/::text\[\]//g;s/::text//g;s/[()]//g;}' > "$WORK/schema.$side" \
    || fail 3 "writing the $side schema failed"
  rm -f "$WORK/schema.raw"
}
compare_schema() {
  rc=0
  diff -U 3 "$WORK/schema.old" "$WORK/schema.new" > "$WORK/schema.diff" || rc=$?
  [ "$rc" -le 1 ] || fail 3 "comparing the schemas failed"
  if [ "$rc" = 0 ]; then
    log "SCHEMA same ($(wc -l < "$WORK/schema.old" | tr -d ' ') lines of definitions)"
  else
    log "SCHEMA DIFFERENT (- OLD, + NEW; the first 60 lines):"
    head -60 "$WORK/schema.diff" | sed 's/^/copy:   /'
  fi
  rm -f "$WORK/schema.old" "$WORK/schema.new" "$WORK/schema.diff"
  return "$rc"
}

# The FRESHNESS token of the OLD database: its write counters + a hash of its table / sequence / large-object facts.
freshness() { # <counters> <old report file>
  printf '%s,sha=%s' "$1" "$(grep -E '^(TABLE|SEQ|LO) ' "$2" | sha256sum | cut -c1-16)"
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
    }' "$1" "$2" | LC_ALL=C sort > "$WORK/compare.out" || fail 3 "writing the comparison failed"
  printf 'copy: %-48s | %-44s | %-44s | %s\n' FACT OLD NEW RESULT
  awk -F '\t' '{ printf "copy: %-48s | %-44s | %-44s | %s\n", $1, $2, $3, $4 }' "$WORK/compare.out"
  same="$(awk -F '\t' '$4 == "same"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  drift="$(awk -F '\t' '$4 == "DRIFT"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  bad="$(awk -F '\t' '$4 == "DIFFERENT"' "$WORK/compare.out" | wc -l | tr -d ' ')"
  log "compared $((same + drift + bad)) facts: $same same, $drift drift (sequences moved by live writes), $bad different"
  [ "$bad" = 0 ] || log "DIFFERENT: $(awk -F '\t' '$4 == "DIFFERENT" { printf "%s; ", $1 }' "$WORK/compare.out")"
  rm -f "$WORK/compare.out"
  [ "$bad" = 0 ]
}

# --- the OLD side in one exported snapshot (trial): the dump and the OLD report read the SAME data -------------------
# While a trial holds locks on the live side: ends each session of this task that another session waits for.
UNBLOCK_Q="SELECT count(pg_terminate_backend(t.pid)) FROM pg_stat_activity t WHERE t.datname = current_database() AND t.usename = current_user AND t.application_name = 'gkoi-move-db' AND t.pid <> pg_backend_pid() AND EXISTS (SELECT 1 FROM pg_stat_activity w WHERE w.application_name <> 'gkoi-move-db' AND (w.wait_event_type = 'Lock' OR w.usename <> current_user) AND t.pid = ANY (pg_blocking_pids(w.pid)))"
watch_begin() {
  ( while sleep 2; do
      ended="$(qo -c "$UNBLOCK_Q" 2>/dev/null)" || continue
      [ "$ended" = 0 ] || { : > "$WORK/unblocked"; log "OLD: a session of the product waited for this trial: ended $ended session(s) of ours"; }
    done ) 3>&- 4>&- &
  WATCH_PID=$!
}
watch_end() { kill "$WATCH_PID" 2>/dev/null || true; }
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
  # It idles for as long as the dump may take (dump_old: 10 min), holding a snapshot and no table.
  printf '%s\n' "SET idle_in_transaction_session_timeout = '11min';" "BEGIN ISOLATION LEVEL REPEATABLE READ, READ ONLY;" "SELECT 'SNAPSHOT ' || pg_export_snapshot();" >&3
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
  printf '\\i %s\nCOMMIT;\n' "$WORK/report.sql" >&3 || true # a dead session shows in old.rc
  exec 3>&-
  wait "$SNAP_PID" || true
  rc="$(cat "$WORK/old.rc" 2>/dev/null || echo 1)"
  [ "$rc" = 0 ] || { lock_stop "$WORK/old.err"; fail 3 "the OLD report in the snapshot failed"; }
  grep -v '^SNAPSHOT ' "$WORK/old.out" | sed '/^$/d' | LC_ALL=C sort > "$1" || fail 3 "writing the OLD report failed"
  whole_report "$1"
  rm -f "$WORK/old.in" "$WORK/old.out" "$WORK/old.err" "$WORK/old.rc" "$WORK/report.sql"
}

# --- the NEW database ------------------------------------------------------------------------------------------------
new_db_state() { # prints absent | empty | <n> (relations)
  has="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | qm -d postgres -v d="$DB_NAME")" || fail 3 "reading pg_database on NEW failed"
  if [ "$has" = 0 ]; then echo absent; return 0; fi
  rels="$(qm -d "$DB_NAME" -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'")" \
    || fail 3 "reading $DB_NAME on NEW failed"
  if [ "$rels" = 0 ]; then echo empty; else echo "$rels"; fi
}
# Drops the product's database on NEW (never WITH FORCE: a session makes it refuse, exit 13). The caller has passed
# need_product (the host guards) and need_open (the locks).
drop_new_db() {
  has="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | qm -d postgres -v d="$DB_NAME")" || fail 3 "reading pg_database on NEW failed"
  if [ "$has" = 0 ]; then log "NEW: database $DB_NAME absent: nothing to drop"; return 0; fi
  sess="$(sessions_new)" || exit $?
  still_locked
  [ -z "$sess" ] || fail 13 "sessions on $DB_NAME (NEW): $sess — refusing (nothing dropped)"
  echo "SELECT format('DROP DATABASE %I', :'d') \gexec" | qm -d postgres -v d="$DB_NAME" \
    || fail 13 "DROP DATABASE $DB_NAME on NEW refused (a session arrived?): nothing dropped"
  log "NEW: dropped database $DB_NAME on $PGHOST_NEW (role $DB_ROLE kept)"
}

# A run that fails leaves NEW as it found it: drops the database, but only when THIS run made or filled it (restore.sh
# writes new.mine). A database that was there before (an earlier copy) is never touched.
drop_mine() {
  [ -f "$WORK/new.mine" ] || { log "NEW: this run wrote no database: nothing to drop"; return 0; }
  ( drop_new_db ) || log "NEW: the database could not be dropped (above): run reset"
}
# NEW must hold no relation of the product; reads OLD's encoding / collation into DB_LC_*. As the first step on NEW.
prepare_new() {
  reach_old
  reach_new_master
  st="$(new_db_state)" || exit $?
  case "$st" in
    absent) log "NEW: database $DB_NAME absent (it will be created)" ;;
    empty) log "NEW: database $DB_NAME exists and is empty: using it" ;;
    *) fail 4 "NEW: database $DB_NAME exists and holds $st relation(s) — nothing changed (run reset first)" ;;
  esac
  enc="$(echo "SELECT pg_encoding_to_char(encoding) || ' ' || datlocprovider::text || ' ' || datcollate || ' ' || datctype FROM pg_database WHERE datname = :'d';" | qo -v d="$DB_NAME")" \
    || fail 3 "reading the OLD database's encoding failed"
  # shellcheck disable=SC2086 # the four words split on purpose (set -f: no globbing)
  set -- $enc
  [ "$1" = UTF8 ] || fail 2 "the OLD database's encoding is $1, not UTF8 (restore.sh creates UTF8)"
  [ "$2" = c ] || fail 2 "the OLD database's locale provider is $2, not libc (restore.sh creates libc)"
  DB_LC_COLLATE="$3" DB_LC_CTYPE="$4"
  log "OLD $DB_NAME: UTF8, libc, collate $DB_LC_COLLATE, ctype $DB_LC_CTYPE"
}
# restore_db, or base_db + login_ok, on NEW as the NEW master, in a subshell.
on_new() { # <function …>
  still_locked
  printf '%s' "$APP_PASSWORD" > "$WORK/app.pw"
  rc=0
  ( export PGHOST="$PGHOST_NEW" PGPORT="${PGPORT_NEW:-5432}" PGUSER="$NEW_MASTER_USER" PGPASSWORD="$NEW_MASTER_PASSWORD" \
           PRODUCT DB_NAME DB_ROLE DB_LC_COLLATE DB_LC_CTYPE WORK
    for f in "$@"; do "$f" || exit $?; done ) || rc=$?
  rm -f "$WORK/app.pw" "$WORK/db.dump" "$WORK/dump.ok"
  return "$rc"
}

# --- create-empty (the engine's idle boot) --------------------------------------------------------------------------
do_create_empty() {
  need_product
  [ "$PRODUCT" = engine ] || fail 2 "create-empty is for the engine only (the others boot on a trial-keep copy)"
  need_master; need_lock create-empty; need_open create-empty
  t="$(now)"
  umask 077
  prepare_new
  on_new base_db login_ok || { rc=$?; drop_mine; fail "$rc" "create-empty on NEW failed (exit $rc; its lines above)"; }
  timed create-empty "$t"
  log "EMPTY_OK db=$DB_NAME role=$DB_ROLE on $PGHOST_NEW"
}

# --- copy ----------------------------------------------------------------------------------------------------------
do_copy() { # <strict 0|1>
  need_product; need_master; need_lock copy; need_open copy
  strict="$1"
  prepare_new
  if [ "$strict" = 1 ]; then
    require_no_old_sessions 9 "copy (before the dump)"
    c1="$(counters_old)" || exit $?
    o1="$(sessions_opened_old)"
    log "OLD: no other session on $DB_NAME (parked); write counters $c1"
  else
    s="$(sessions_old)" || exit $?
    log "OLD: sessions now: $s (trial: the site stays up; the dump is one snapshot)"
  fi

  umask 077
  rm -f "$WORK/db.dump" "$WORK/dump.ok" "$WORK/app.pw"
  t="$(now)"
  snapopt=""
  if [ "$strict" = 0 ]; then snap_begin; snapopt="--snapshot=$SNAPSHOT"; watch_begin; fi
  dump_old -Fc -f "$WORK/db.dump" ${snapopt:+"$snapopt"} || fail 10 "pg_dump of $DB_NAME from OLD as $DB_ROLE failed (nothing written on NEW)"
  timed dump "$t"
  log "dump: $(wc -c < "$WORK/db.dump" | tr -d ' ') bytes, $(pg_restore -l "$WORK/db.dump" | grep -Ec '^[0-9]+;') TOC entries"
  if [ "$strict" = 0 ]; then
    t="$(now)"; schema old "$snapopt"; snap_report_end "$WORK/report.old"; watch_end; timed old-report-in-snapshot "$t"
  else
    # Nothing may have touched the OLD database while it was dumped — checked BEFORE anything is written.
    require_no_old_sessions 9 "copy (after the dump)"
    c2="$(counters_old)" || exit $?
    o2="$(sessions_opened_old)"
    [ "$c2" = "$c1" ] || fail 9 "the OLD write counters moved during the dump ($c1 -> $c2): a write reached $DB_NAME; nothing written on NEW. Park everything and copy again"
    log "OLD: still no other session, write counters unchanged ($c2); sessions opened on $DB_NAME meanwhile: $o1 -> $o2 (this task's own dump + checks included)"
  fi
  : > "$WORK/dump.ok"

  t="$(now)"
  on_new restore_db || {
    rc=$?
    # The NEW side is never left half there (a trial drops in trial_fail).
    [ "$strict" = 0 ] || drop_mine
    fail "$rc" "restore_db on NEW failed (exit $rc; its lines above)"
  }
  timed restore "$t"
  log "COPY_OK db=$DB_NAME role=$DB_ROLE $PGHOST_OLD -> $PGHOST_NEW"
}

# --- settings ------------------------------------------------------------------------------------------------------
hex() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
# A value from the catalog reaches SQL only as hex (decoded by the server), never spliced as text.
unhex() { printf "convert_from(decode('%s', 'hex'), 'UTF8')" "$(hex "$1")"; }

do_settings() {
  need_product; need_master; need_lock settings; need_open settings
  t="$(now)"
  reach_old
  reach_new_master
  echo "$SETTINGS_SQL" | qo -v r="$DB_ROLE" -v d="$DB_NAME" > "$WORK/settings.raw" || fail 3 "reading the OLD settings failed"
  sed '/^$/d' "$WORK/settings.raw" | LC_ALL=C sort > "$WORK/settings.old"
  sed 's/^/copy: OLD /' "$WORK/settings.old"
  if grep -q '^DBACL grantee ' "$WORK/settings.old"; then
    fail 12 "the OLD database grants privileges to another role (DBACL grantee lines above): not carried; a person decides"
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
        "DBACL public")
          case "$val" in *connect=false*) echo "SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'d') \gexec" ;;
                         *) echo "SELECT format('GRANT CONNECT ON DATABASE %I TO PUBLIC', :'d') \gexec" ;; esac
          case "$val" in *temp=false*) echo "SELECT format('REVOKE TEMPORARY ON DATABASE %I FROM PUBLIC', :'d') \gexec" ;;
                         *) echo "SELECT format('GRANT TEMPORARY ON DATABASE %I TO PUBLIC', :'d') \gexec" ;; esac ;;
        "ROLE "*) ;; # the attributes are restore_db's (re-asserted there); compared below, never copied
      esac
    done < "$WORK/settings.old"
  } > "$WORK/settings.apply.sql"
  if grep -q 'SKIP_BAD' "$WORK/settings.apply.sql"; then fail 12 "a connection limit or setting scope on OLD is malformed: not carried"; fi
  still_locked
  qm -d postgres -v r="$DB_ROLE" -v d="$DB_NAME" -f "$WORK/settings.apply.sql" || fail 12 "applying the settings on NEW failed (nothing after the failing statement ran)"
  echo "$SETTINGS_SQL" | qm -d postgres -v r="$DB_ROLE" -v d="$DB_NAME" > "$WORK/settings.raw" || fail 3 "reading the NEW settings failed"
  sed '/^$/d' "$WORK/settings.raw" | LC_ALL=C sort > "$WORK/settings.new"
  rm -f "$WORK/settings.apply.sql" "$WORK/settings.raw"
  compare "$WORK/settings.old" "$WORK/settings.new" 0 || fail 12 "the NEW settings or role attributes differ from the OLD ones after the apply (DIFFERENT above)"
  rm -f "$WORK/settings.old" "$WORK/settings.new"
  timed settings "$t"
  log "SETTINGS_OK db=$DB_NAME role=$DB_ROLE"
}

# --- verify / ready ------------------------------------------------------------------------------------------------
# <mode: strict | trial | ready>: trial reads the OLD side from the dump's snapshot (report.old already there).
do_verify() {
  need_product; need_master; need_lock "$1"
  t="$(now)"
  if [ "$1" = trial ]; then
    log "OLD side: read in the dump's snapshot"
  else
    reach_old
    require_no_old_sessions "$([ "$1" = ready ] && echo 14 || echo 9)" "$1"
    c1="$(counters_old)" || exit $?
    schema old
    report old "$WORK/report.old"
  fi
  wait_host "$PGHOST_NEW" "${PGPORT_NEW:-5432}"
  if [ "$1" = ready ]; then
    s="$(sessions_new_as_app)" || exit $?
    [ -z "$s" ] || fail 14 "ready: other session(s) on $DB_NAME (NEW): $s — the switch is not ready"
  fi
  schema new
  report new "$WORK/report.new"
  log "NEW side read as $DB_ROLE (its own sign-in on NEW: ok)"
  ok=0
  compare "$WORK/report.old" "$WORK/report.new" "$([ "$1" = trial ] && echo 1 || echo 0)" || ok=11
  compare_schema || ok=11
  if [ "$1" != trial ]; then
    require_no_old_sessions "$([ "$1" = ready ] && echo 14 || echo 9)" "$1 (after the read)"
    c2="$(counters_old)" || exit $?
    [ "$c2" = "$c1" ] || fail "$([ "$1" = ready ] && echo 14 || echo 9)" "$1: the OLD write counters moved during the read ($c1 -> $c2): a write reached $DB_NAME"
    fresh="$(freshness "$c2" "$WORK/report.old")"
    log "FRESHNESS $fresh"
  fi
  timed "$1" "$t"
  [ "$ok" = 0 ] || return 11
  log "VERIFY_OK db=$DB_NAME: $(grep -c '^TABLE ' "$WORK/report.new") tables, $(grep -c '^SEQ ' "$WORK/report.new") sequences, $(grep -Ec '^(ACL|DEFACL) ' "$WORK/report.new") grants, $(grep -c '^OWNER ' "$WORK/report.new") owned objects equal"
  rm -f "$WORK/report.old" "$WORK/report.new"
  return 0
}
# NEW sessions as seen by the app role (ready runs without the NEW master being needed for anything else).
sessions_new_as_app() { echo "$SESSIONS_SQL" | qa -v d="$DB_NAME" || fail 3 "reading pg_stat_activity on NEW failed"; }

need_token() {
  printf '%s' "${READY_FRESHNESS:-}" | grep -Eq '^ins=[0-9]+,upd=[0-9]+,del=[0-9]+,sha=[0-9a-f]{16}$' \
    || fail 2 "READY_FRESHNESS is not a verify's FRESHNESS token (ins=…,upd=…,del=…,sha=<16 hex>)"
}
do_ready() {
  need_product; need_token; need_master; need_lock ready; need_open ready
  rc=0
  do_verify ready || rc=$?
  [ "$rc" = 0 ] || fail "$rc" "ready: OLD and NEW differ (DIFFERENT above)"
  [ "$fresh" = "$READY_FRESHNESS" ] || fail 14 "ready: the OLD database changed since the verify (then $READY_FRESHNESS, now $fresh): copy again"
  log "READY_OK product=$PRODUCT: verified equal, no write since the verify ($fresh), no other session on OLD or NEW. Next: fence"
}

# --- reset ---------------------------------------------------------------------------------------------------------
do_reset() {
  need_product; need_master; need_lock reset; need_open reset
  t="$(now)"
  reach_new_master
  drop_new_db
  timed reset "$t"
  log "RESET_OK database $DB_NAME on $PGHOST_NEW: absent"
}

# --- fence / unfence: the OLD database's CONNECT grants, recorded in its comment -----------------------------------
# One session on the OLD database itself does it all, because after the REVOKE nobody can open another one: judge,
# revoke, end the stragglers, judge again; whole ("… public_connect=t") or taken off again. A run cut off in between
# leaves "… public_connect=t pending", which only unfence accepts.
UNDO_SQL="$(cat <<'SQL'
BEGIN;
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'d', :'r') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO PUBLIC', :'d') WHERE :'pc' = 't' \gexec
SELECT format('COMMENT ON DATABASE %I IS NULL', :'d') \gexec
COMMIT;
SQL
)"
FENCE_SQL="$(cat <<SQL
SELECT ($COUNTERS_Q) = :'want' AS same, has_database_privilege('public', :'d', 'CONNECT') AS pc \gset
\if :same
BEGIN;
SELECT format('COMMENT ON DATABASE %I IS %L', :'d', :'tag' || ' public_connect=' || :'pc' || ' pending') \gexec
SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'d') \gexec
SELECT format('REVOKE CONNECT ON DATABASE %I FROM %I', :'d', :'r') \gexec
COMMIT;
SELECT count(pg_terminate_backend(pid)) AS ended FROM pg_stat_activity WHERE datname = :'d' AND usename = :'r' AND pid <> pg_backend_pid() \gset
SELECT pg_sleep(1) \g /dev/null
SELECT ($COUNTERS_Q) = :'want' AS same, ($SESSIONS_Q) AS others \gset
SELECT :'others' = '' AS alone, has_database_privilege(:'r', :'d', 'CONNECT') AS can \gset
\if :same
\if :alone
SELECT format('COMMENT ON DATABASE %I IS %L', :'d', :'tag' || ' public_connect=' || :'pc') \gexec
\echo DONE public_connect=:pc ended=:ended app_can_connect=:can
\else
$UNDO_SQL
\echo OTHERS :others
\endif
\else
$UNDO_SQL
\echo WRITE
\endif
\else
\echo WRITE
\endif
SQL
)"
do_fence() {
  need_product; need_token; need_master; need_lock fence
  t="$(now)"
  cur="$(fence_comment)" || exit 3
  case "$cur" in
    "$FENCE_TAG "*" pending") fail 14 "fence: an earlier fence was cut off ($cur). Run, in this order: gkoi-move-db unfence $PRODUCT --yes · verify $PRODUCT · ready $PRODUCT · fence $PRODUCT --yes" ;;
    "$FENCE_TAG "*) log "OLD $DB_NAME already fenced ($cur)" ;;
    "") out="$(printf '%s\n' "$FENCE_SQL" | qf "$DB_NAME" -v d="$DB_NAME" -v r="$DB_ROLE" -v tag="$FENCE_TAG" -v want="${READY_FRESHNESS%,sha=*}")" \
          || fail 3 "the fence statements failed (run fence again: it says what is there)"
        case "$out" in
          "DONE "*" app_can_connect=f") log "OLD $DB_NAME fenced: CONNECT revoked from PUBLIC and $DB_ROLE (${out#DONE })" ;;
          "OTHERS "*) fail 16 "fence: other session(s) on $DB_NAME (OLD): ${out#OTHERS } — the fence is OFF again" ;;
          WRITE) fail 14 "fence: a write reached $DB_NAME (OLD) since the ready — not fenced. The copy is stale: reset and copy again" ;;
          *) fail 3 "fence: unexpected answer '$out'" ;;
        esac ;;
    *) fail 2 "OLD $DB_NAME carries a comment that is not a fence record: '$cur' — a person decides (nothing changed)" ;;
  esac
  timed fence "$t"
  log "FENCE_OK $DB_NAME on $PGHOST_OLD: $DB_ROLE can no longer connect (unfence to undo)"
}
do_unfence() {
  need_product; need_usw2 unfence
  t="$(now)"
  cur="$(fence_comment)" || exit 3
  pc="${cur#"$FENCE_TAG public_connect="}"; pc="${pc% pending}"
  case "$cur" in
    "$FENCE_TAG public_connect=$pc" | "$FENCE_TAG public_connect=$pc pending")
      case "$pc" in t | f) ;; *) fail 2 "the fence record '$cur' is malformed: a person decides" ;; esac
      printf '%s\n' "$UNDO_SQL" | qf postgres -v d="$DB_NAME" -v r="$DB_ROLE" -v pc="$pc" || fail 3 "the unfence statements failed (nothing after the failing one ran)"
      log "OLD $DB_NAME unfenced: CONNECT re-granted to $DB_ROLE$([ "$pc" = f ] || echo ' and PUBLIC')" ;;
    "") log "OLD $DB_NAME is not fenced: nothing to do" ;;
    *) fail 2 "OLD $DB_NAME carries a comment that is not a fence record: '$cur' — a person decides (nothing changed)" ;;
  esac
  timed unfence "$t"
  log "UNFENCE_OK $DB_NAME on $PGHOST_OLD"
}

# --- reach ---------------------------------------------------------------------------------------------------------
do_reach() {
  need_product; need_master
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
  reach_old
  reach_new_master
  log "REACH_OK open={ $have}, both sign-ins ok"
}

trial_fail() { # <exit code>
  log "TRIAL failed (exit $1)"
  drop_mine
  times_summary
  fail "$1" "TRIAL failed (exit $1; the lines above)"
}
do_trial() { # <keep 0|1>
  need_product
  [ "$1" = 0 ] || [ "$PRODUCT" != engine ] || fail 2 "trial-keep is not for the engine: its API ends streams it finds in its database (use trial, and create-empty for the idle boot)"
  need_master; need_lock "$MODE"; need_open "$MODE"
  ( do_copy 0 ) || trial_fail $?
  ( do_settings ) || trial_fail $?
  ( do_verify trial ) || trial_fail $?
  if [ "$1" = 0 ]; then do_reset; fi
  times_summary
  if [ "$1" = 0 ]; then log "TRIAL_OK product=$PRODUCT (the NEW database was dropped again: ready for the real copy)"
  else log "TRIAL_OK product=$PRODUCT (the copy is KEPT on NEW: reset it before the real copy)"; fi
}

mkdir -p "$WORK"
rm -f "$WORK/new.mine" "$WORK/unblocked"
: > "$WORK/times.txt"
case "$MODE" in
  copy) log "MODE=copy product=${PRODUCT:-?}"; do_copy 1; times_summary ;;
  trial) log "MODE=trial product=${PRODUCT:-?} (copy -> settings -> verify -> reset; the site stays up)"; do_trial 0 ;;
  trial-keep) log "MODE=trial-keep product=${PRODUCT:-?} (copy -> settings -> verify, kept; the site stays up)"; do_trial 1 ;;
  create-empty) log "MODE=create-empty product=${PRODUCT:-?}"; do_create_empty; times_summary ;;
  settings) log "MODE=settings product=${PRODUCT:-?}"; do_settings; times_summary ;;
  verify)
    log "MODE=verify product=${PRODUCT:-?} (home: ${CONTROL_HOME:-?})"
    rc=0; do_verify strict || rc=$?
    times_summary
    [ "$rc" = 0 ] || fail "$rc" "VERIFY: OLD and NEW differ (DIFFERENT lines above)"
    ;;
  ready) log "MODE=ready product=${PRODUCT:-?}"; do_ready; times_summary ;;
  reset) log "MODE=reset product=${PRODUCT:-?}"; do_reset; times_summary ;;
  fence) log "MODE=fence product=${PRODUCT:-?}"; do_fence; times_summary ;;
  unfence) log "MODE=unfence product=${PRODUCT:-?}"; do_unfence; times_summary ;;
  reach) log "MODE=reach product=${PRODUCT:-?}"; do_reach ;;
  "") fail 2 "MODE is not set (trial | trial-keep | create-empty | copy | settings | verify | ready | reset | fence | unfence | reach): nothing done" ;;
  *) fail 2 "unknown MODE '$MODE'" ;;
esac
