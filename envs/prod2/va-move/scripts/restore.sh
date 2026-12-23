#!/bin/sh
# The NEW half of the move's database copy (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10). A LIBRARY: it defines functions and runs
# nothing. The copy task's command is this file followed by copy.sh (main: envs/prod2/va-move/db.tf). copy.sh calls
# restore_db or base_db in a subshell with PGHOST / PGPORT / PGUSER / PGPASSWORD naming the NEW host and its NEW master.
#   base_db     1. the app role: created LOGIN when missing; re-asserted NOCREATEDB NOCREATEROLE INHERIT (+ NOSUPERUSER
#                  NOREPLICATION NOBYPASSRLS only when the runner is a superuser: a CREATEROLE admin may not name them)
#                  with the password copy.sh left in $WORK/app.pw (the app's OWN secret: the SAME password), set with
#                  psql's \password: it computes the SCRAM-SHA-256 verifier HERE and sends only that, so the clear
#                  password is in no statement and no server log; granted to the master WITH INHERIT, SET (PostgreSQL 16: a CREATEROLE creator holds only ADMIN, and CREATE
#                  DATABASE … OWNER / pg_restore --role need SET). ONE role per app: the OWNER of its database and of
#                  every object in it, never a superuser.
#               2. the database: refused when it exists and holds relations (exit 4: nothing is ever dropped here); else
#                  created OWNER the role, TEMPLATE template0, UTF8, the collation read from the OLD database; an
#                  existing EMPTY one is used, its owner re-asserted. $WORK/new.mine is written once this run owns what
#                  the database holds: only then may a failure drop it again.
#               3. stats only, as envs/prod2/stats/scripts/db-bootstrap.sh: connection limit 25, statement timeout 30 s,
#                  CONNECT / TEMPORARY revoked from PUBLIC.
#   login_ok    the role signs in with its password, over TLS (what the services will do).
#   restore_db  base_db, then pg_restore --no-owner --role=<role> --single-transaction --exit-on-error WITH the grants (a
#               grantee missing on the NEW instance fails the restore), minus the TOC entries a non-superuser cannot (and
#               need not) replay: the plpgsql extension + its comment, schema public + its comment; then every schema
#               owned by the role, ANALYZE, the proof (nothing owned by anyone else, extension members excepted; the role
#               not a superuser), login_ok.
# Every step stops the run on its own failure (`|| die`): these run in a subshell under `||`, where `set -e` is OFF.
# Environment: PRODUCT, DB_NAME, DB_ROLE, PGHOST, PGPORT, PGSSLMODE, PGUSER + PGPASSWORD (the NEW master), DB_LC_COLLATE,
#   DB_LC_CTYPE, WORK (holding app.pw; for restore_db also dump.ok, db.dump).
# Never prints a secret. Exit (of the subshell): 0 ok · 2 bad input · 3 RDS unreachable · 4 database not empty ·
#   5 a statement or the restore failed · 6 ownership proof failed · 7 the role cannot sign in.
set -eu

say() { printf 'restore: %s\n' "$*"; }
die() { c="$1"; shift; printf 'restore: ERROR: %s\n' "$*" >&2; exit "$c"; }

ident_ok() { printf '%s' "$1" | grep -Eq '^[a-z_][a-z0-9_]{0,62}$'; }
# psql as whatever PGHOST / PGUSER / PGPASSWORD say (the caller sets them for the NEW host + master).
q() { psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

# The bodies are not indented: their here-documents end at column 0.
base_db() {
WORK="${WORK:-/work}"
: "${DB_NAME:?DB_NAME is not set}" "${DB_ROLE:?DB_ROLE is not set}" "${PGHOST:?PGHOST is not set}"
: "${PGUSER:?PGUSER is not set (the master secret)}" "${PGPASSWORD:?PGPASSWORD is not set (the master secret)}"
: "${DB_LC_COLLATE:?DB_LC_COLLATE is not set}" "${DB_LC_CTYPE:?DB_LC_CTYPE is not set}"

ident_ok "$DB_NAME" || die 2 "DB_NAME '$DB_NAME' is not a plain identifier"
ident_ok "$DB_ROLE" || die 2 "DB_ROLE '$DB_ROLE' is not a plain identifier"
[ "$DB_ROLE" != "$PGUSER" ] || die 2 "DB_ROLE is the master user — the app role must be a separate role"
case "$DB_NAME" in postgres | template0 | template1 | rdsadmin) die 2 "DB_NAME '$DB_NAME' is a system database" ;; esac
[ -s "$WORK/app.pw" ] || die 2 "no app password in $WORK"

export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10 PGAPPNAME=gkoi-move-db
# A shell variable, not exported: never on an argv (`ps`), never in a log line, never in a statement.
APP_PW="$(cat "$WORK/app.pw")"
rm -f "$WORK/app.pw"

# --- 0. reach RDS ------------------------------------------------------------------------------------------------
n=0
until pg_isready -q -d postgres -t 5; do
  n=$((n + 1))
  [ "$n" -lt 12 ] || die 3 "RDS at $PGHOST does not answer (12 tries) — the task's SG / subnets, or the instance"
  sleep 5
done
q -d postgres -c 'SELECT 1' >/dev/null || die 3 "cannot sign in to $PGHOST as the master user"
say "connected: $(q -d postgres -c "SELECT current_user || ' on PostgreSQL ' || current_setting('server_version') || ', ssl ' || CASE WHEN (SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()) THEN 'on' ELSE 'OFF' END")"

# --- 1. the role ---------------------------------------------------------------------------------------------------
q -d postgres -v r="$DB_ROLE" <<'SQL' || die 5 "the role step failed (a superuser app role is refused): nothing was restored"
SELECT format('CREATE ROLE %I LOGIN', :'r')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'r') \gexec
SELECT rolsuper AS role_is_super FROM pg_roles WHERE rolname = :'r' \gset
\if :role_is_super
DO $$ BEGIN RAISE EXCEPTION 'move-db: the app role is a superuser — refusing (name another role)'; END $$;
\endif
SELECT format('ALTER ROLE %I WITH LOGIN NOCREATEDB NOCREATEROLE INHERIT %s',
              :'r',
              CASE WHEN (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
                   THEN 'NOSUPERUSER NOREPLICATION NOBYPASSRLS' ELSE '' END) \gexec
SELECT format('GRANT %I TO %I WITH INHERIT TRUE, SET TRUE', :'r', current_user)
 WHERE NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
   AND NOT (pg_has_role(current_user, :'r', 'SET') AND pg_has_role(current_user, :'r', 'USAGE')) \gexec
SQL
# \password asks twice and, without a terminal, reads stdin; its prompts go to stderr.
printf '%s\n%s\n' "$APP_PW" "$APP_PW" | PGOPTIONS="-c password_encryption=scram-sha-256" q -d postgres -c "\\password $DB_ROLE" 2>"$WORK/pw.err" \
  || { cat "$WORK/pw.err" >&2; die 5 "setting the password of $DB_ROLE failed: nothing was restored"; }
rm -f "$WORK/pw.err"
say "role $DB_ROLE: LOGIN, no superuser/createdb/createrole, password set from the secret (as a SCRAM verifier)"

# --- 2. the database -----------------------------------------------------------------------------------------------
exists="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | q -d postgres -v d="$DB_NAME")" || die 3 "reading pg_database failed"
if [ "$exists" = 1 ]; then
  rels="$(q -d "$DB_NAME" -c "SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'")" || die 3 "reading $DB_NAME failed"
  if [ "$rels" != 0 ]; then
    die 4 "database $DB_NAME exists and holds $rels relation(s) — nothing changed (run reset first)"
  fi
  say "database $DB_NAME exists and is empty: using it"
  echo "SELECT format('ALTER DATABASE %I OWNER TO %I', :'d', :'r') \gexec" | q -d postgres -v d="$DB_NAME" -v r="$DB_ROLE" \
    || die 5 "ALTER DATABASE $DB_NAME OWNER failed: nothing was restored"
fi
if [ "$exists" = 0 ]; then
  echo "SELECT format('CREATE DATABASE %I OWNER %I TEMPLATE template0 ENCODING %L LOCALE_PROVIDER libc LC_COLLATE %L LC_CTYPE %L',
                   :'d', :'r', 'UTF8', :'co', :'ct') \gexec" \
    | q -d postgres -v d="$DB_NAME" -v r="$DB_ROLE" -v co="$DB_LC_COLLATE" -v ct="$DB_LC_CTYPE" \
    || die 5 "CREATE DATABASE $DB_NAME failed: nothing was restored"
  say "database $DB_NAME created (owner $DB_ROLE, UTF8, collate $DB_LC_COLLATE, ctype $DB_LC_CTYPE)"
fi
: > "$WORK/new.mine"

# --- 3. the stats rules --------------------------------------------------------------------------------------------
if [ "${PRODUCT:-}" = stats ]; then
  q -d postgres -v d="$DB_NAME" -v r="$DB_ROLE" <<'SQL' || die 5 "the stats limits failed: nothing was restored"
SELECT format('ALTER ROLE %I CONNECTION LIMIT 25', :'r') \gexec
SELECT format('ALTER ROLE %I SET statement_timeout = %L', :'r', '30s') \gexec
SELECT format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', :'d') \gexec
SQL
  say "stats: connection limit 25, statement timeout 30s, CONNECT / TEMPORARY revoked from PUBLIC"
fi
}

login_ok() {
who="$(PGUSER="$DB_ROLE" PGPASSWORD="$APP_PW" q -d "$DB_NAME" \
        -c "SELECT current_user || ' ssl=' || (SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid())")" \
  || die 7 "$DB_ROLE cannot sign in to $DB_NAME with the secret's password"
say "sign-in as the app role: $who"
unset APP_PW
}

restore_db() {
[ -f "$WORK/dump.ok" ] || die 2 "the dump did not finish ($WORK/dump.ok missing)"
[ -s "$WORK/db.dump" ] || die 2 "no dump in $WORK"
base_db

# --- the restore ---------------------------------------------------------------------------------------------------
pg_restore -l "$WORK/db.dump" > "$WORK/toc.all" || die 5 "pg_restore cannot read the archive's table of contents"
# A TOC line: "<id>; <catalog oid> <oid> <TYPE> <schema|-> <name> <owner>". Skipped: what a non-superuser cannot
# replay on RDS and what template0 already holds.
grep -Ev '^[0-9]+; [0-9]+ [0-9]+ (EXTENSION - plpgsql( |$)|COMMENT - EXTENSION plpgsql( |$)|SCHEMA - public( |$)|COMMENT - SCHEMA public( |$))' \
  "$WORK/toc.all" > "$WORK/toc.use" || true
total="$(grep -Ec '^[0-9]+;' "$WORK/toc.all" || true)"
kept="$(grep -Ec '^[0-9]+;' "$WORK/toc.use" || true)"
say "archive: $(grep -E '^;[[:space:]]+(Dumped from database version|Archive created at|Format)' "$WORK/toc.all" | sed 's/^;[[:space:]]*//' | tr '\n' ' ')"
say "restoring $kept of $total TOC entries as $DB_ROLE (single transaction)"
pg_restore --dbname="$DB_NAME" --no-owner --role="$DB_ROLE" --single-transaction --exit-on-error \
  --use-list="$WORK/toc.use" "$WORK/db.dump" || die 5 "pg_restore FAILED — the transaction rolled back; $DB_NAME is empty"
say "pg_restore ok"

# --- ownership + proof ---------------------------------------------------------------------------------------------
out="$(q -d "$DB_NAME" -v r="$DB_ROLE" <<'SQL'
SELECT format('SET ROLE %I', :'r') \gexec
SELECT format('ALTER SCHEMA %I OWNER TO %I', n.nspname, :'r')
  FROM pg_namespace n
 WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'
   AND pg_get_userbyid(n.nspowner) <> :'r'
   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_namespace'::regclass AND d.objid = n.oid AND d.deptype = 'e') \gexec
-- the planner's statistics (pg_restore leaves none); the user tables only, so no "skipping pg_…" warnings
SELECT format('ANALYZE %I.%I', n.nspname, c.relname) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
 WHERE c.relkind IN ('r', 'p', 'm') AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' \gexec
RESET ROLE;
CREATE TEMP VIEW leftover AS
  SELECT 'relation' AS kind, c.oid::regclass::text AS name FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' AND c.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
     AND pg_get_userbyid(c.relowner) <> :'r'
     AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e')
  UNION ALL
  SELECT 'routine', p.oid::regprocedure::text FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' AND pg_get_userbyid(p.proowner) <> :'r'
     AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e')
  UNION ALL
  SELECT 'type', t.oid::regtype::text FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' AND pg_get_userbyid(t.typowner) <> :'r'
     AND (t.typtype IN ('e', 'r', 'm', 'd') OR (t.typtype = 'c' AND (SELECT c.relkind FROM pg_class c WHERE c.oid = t.typrelid) = 'c'))
     AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_type'::regclass AND d.objid = t.oid AND d.deptype IN ('e', 'i'))
  UNION ALL
  SELECT 'schema', n.nspname::text FROM pg_namespace n
   WHERE n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema' AND pg_get_userbyid(n.nspowner) <> :'r'
     AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_namespace'::regclass AND d.objid = n.oid AND d.deptype = 'e')
  UNION ALL
  SELECT 'database', datname::text FROM pg_database WHERE datname = current_database() AND pg_get_userbyid(datdba) <> :'r';
SELECT format('LEFTOVER %s %s', kind, name) FROM leftover;
SELECT format('SUMMARY tables=%s sequences=%s schemas=%s extensions=%s live_rows=%s',
  (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind IN ('r', 'p') AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'),
  (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE c.relkind = 'S' AND n.nspname NOT LIKE 'pg\_%' AND n.nspname <> 'information_schema'),
  (SELECT string_agg(nspname, ',' ORDER BY nspname) FROM pg_namespace
    WHERE nspname NOT LIKE 'pg\_%' AND nspname <> 'information_schema'),
  (SELECT string_agg(extname || ':' || pg_get_userbyid(extowner), ',' ORDER BY extname) FROM pg_extension),
  (SELECT coalesce(sum(n_live_tup), 0) FROM pg_stat_user_tables));
SELECT CASE WHEN (SELECT count(*) FROM leftover) = 0 AND NOT (SELECT rolsuper FROM pg_roles WHERE rolname = :'r')
            THEN 'OWNER_OK' ELSE 'OWNER_FAILED' END;
SQL
)" || die 6 "the ownership step failed"
printf '%s\n' "$out" | sed 's/^/restore: /'
printf '%s\n' "$out" | grep -qx OWNER_OK || die 6 "objects are left owned by another role (LEFTOVER lines above)"

login_ok
rm -f "$WORK/toc.all" "$WORK/toc.use"
say "RESTORE_OK db=$DB_NAME role=$DB_ROLE"
}
