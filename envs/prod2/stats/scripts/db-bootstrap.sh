#!/bin/sh
# The ONE-OFF stats database bootstrap (task gkoi-prod2-stats-db-bootstrap, image gkoi/ci-postgres = postgres:16-alpine,
# user postgres). Connects to RDS as the MASTER (ECS injects PGUSER / PGPASSWORD from the RDS-managed master secret —
# the only task that ever holds it besides db-restore) and makes, IDEMPOTENTLY (a re-run changes nothing but the
# password, re-set from the secret):
#   - the role stats_app: LOGIN, no superuser / createdb / createrole, CONNECTION LIMIT 25 (the app's pool is 10 + 1
#     LISTEN client per task: 22 during a deploy surge), its password = STATS_APP_PASSWORD (gkoi/prod2/stats/DB_PASSWORD),
#     statement_timeout 30 s; granted to the master WITH INHERIT, SET (PostgreSQL 16: a CREATEROLE creator holds only
#     ADMIN, and CREATE DATABASE … OWNER needs SET — db-restore's rule);
#   - the database stats, OWNER stats_app (TEMPLATE template0, UTF8); CONNECT revoked from PUBLIC (only its owner and
#     the master connect). The app creates its own tables at start (its migrations).
# Then proves it: stats_app signs in over TLS to stats with its own password.
# Never prints a secret: the password travels in the ENVIRONMENT only (psql \getenv), never on an argv or in a log line.
# Exit: 0 ok · 2 bad input (incl. a product instance host: never there, the copy task makes that database) · 3 RDS
#   unreachable · 5 a statement failed · 7 stats_app cannot sign in.
set -eu

say() { printf 'db-bootstrap: %s\n' "$*"; }
die() { c="$1"; shift; printf 'db-bootstrap: ERROR: %s\n' "$*" >&2; exit "$c"; }

ROLE=stats_app
DB=stats
: "${PGHOST:?PGHOST is not set}"
[ -n "${PGUSER:-}" ] || die 2 "PGUSER is empty (the RDS master secret)"
[ -n "${PGPASSWORD:-}" ] || die 2 "PGPASSWORD is empty (the RDS master secret)"
[ -n "${STATS_APP_PASSWORD:-}" ] || die 2 "STATS_APP_PASSWORD is empty (put a value in gkoi/prod2/stats/DB_PASSWORD)"
[ "${#STATS_APP_PASSWORD}" -ge 24 ] || die 2 "gkoi/prod2/stats/DB_PASSWORD is shorter than 24 characters"
[ "$PGUSER" != "$ROLE" ] || die 2 "the master user is $ROLE: refusing"
# SPEC-PROD-NO-CROSSOVER-V1 revision 5 (audit B1): never on a product's OWN instance. There the stats database is made
# by the split's copy task alone (with its data); an empty one made here could become the live app's database.
case "$(printf '%s' "$PGHOST" | tr '[:upper:]' '[:lower:]')" in
  gkoi-prod2-pg-*) die 2 "PGHOST '$PGHOST' is a product's own instance: the bootstrap runs on the shared instance only (the copy task makes the stats database there)" ;;
esac

export PGSSLMODE="${PGSSLMODE:-require}" PGCONNECT_TIMEOUT=10 PGAPPNAME=gkoi-stats-db-bootstrap
q() { psql -X -q -At -v ON_ERROR_STOP=1 "$@"; }

say "@@BEGIN"
n=0
until pg_isready -q -d postgres -t 5; do
  n=$((n + 1))
  [ "$n" -lt 12 ] || die 3 "RDS at $PGHOST does not answer (12 tries): the task's SG / subnets, or the instance"
  sleep 5
done
q -d postgres -c 'SELECT 1' >/dev/null || die 3 "cannot sign in to $PGHOST as the master user"
say "connected: $(q -d postgres -c "SELECT current_user || ' on PostgreSQL ' || current_setting('server_version') || ', ssl ' || CASE WHEN (SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid()) THEN 'on' ELSE 'OFF' END")"

# (psql substitutes :'x' variables in what it READS, not in a -c string: hence echo | q, as db-restore does)
had_role="$(echo "SELECT count(*) FROM pg_roles WHERE rolname = :'r';" | q -d postgres -v r="$ROLE")" || die 5 "reading pg_roles failed"
had_db="$(echo "SELECT count(*) FROM pg_database WHERE datname = :'d';" | q -d postgres -v d="$DB")" || die 5 "reading pg_database failed"

# --- the role ------------------------------------------------------------------------------------------------------
q -d postgres -v r="$ROLE" <<'SQL' || die 5 "the role statements failed (nothing after them ran)"
\getenv pw STATS_APP_PASSWORD
SELECT format('CREATE ROLE %I LOGIN', :'r')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'r') \gexec
SELECT rolsuper AS role_is_super FROM pg_roles WHERE rolname = :'r' \gset
\if :role_is_super
DO $$ BEGIN RAISE EXCEPTION 'db-bootstrap: stats_app is a superuser — refusing'; END $$;
\endif
SELECT format('ALTER ROLE %I WITH LOGIN NOCREATEDB NOCREATEROLE INHERIT %s CONNECTION LIMIT 25 PASSWORD %L',
              :'r',
              CASE WHEN (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
                   THEN 'NOSUPERUSER NOREPLICATION NOBYPASSRLS' ELSE '' END,
              :'pw') \gexec
SELECT format('ALTER ROLE %I SET statement_timeout = %L', :'r', '30s') \gexec
SELECT format('GRANT %I TO %I WITH INHERIT TRUE, SET TRUE', :'r', current_user)
 WHERE NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user)
   AND NOT (pg_has_role(current_user, :'r', 'SET') AND pg_has_role(current_user, :'r', 'USAGE')) \gexec
SQL
if [ "$had_role" = 1 ]; then say "role $ROLE: existed; re-asserted (LOGIN, CONNECTION LIMIT 25, statement_timeout 30s, password from the secret)"
else say "role $ROLE: created (LOGIN, CONNECTION LIMIT 25, statement_timeout 30s, password from the secret)"; fi

# --- the database --------------------------------------------------------------------------------------------------
if [ "$had_db" = 0 ]; then
  echo "SELECT format('CREATE DATABASE %I OWNER %I TEMPLATE template0 ENCODING %L', :'d', :'r', 'UTF8')
         WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'d') \gexec" \
    | q -d postgres -v d="$DB" -v r="$ROLE" || die 5 "CREATE DATABASE $DB failed"
  say "database $DB: created (owner $ROLE, UTF8)"
else
  echo "SELECT format('ALTER DATABASE %I OWNER TO %I', :'d', :'r') \gexec" | q -d postgres -v d="$DB" -v r="$ROLE" \
    || die 5 "ALTER DATABASE $DB OWNER failed"
  say "database $DB: existed; owner re-asserted ($ROLE)"
fi
echo "SELECT format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', :'d') \gexec" | q -d postgres -v d="$DB" \
  || die 5 "REVOKE on $DB failed"

# --- the proof: the app's own sign-in ------------------------------------------------------------------------------
who="$(PGUSER="$ROLE" PGPASSWORD="$STATS_APP_PASSWORD" q -d "$DB" -c "SELECT current_user || ' ' || current_database() || ' limit=' || (SELECT rolconnlimit FROM pg_roles WHERE rolname = current_user) || ' timeout=' || current_setting('statement_timeout') || ' ssl=' || (SELECT ssl FROM pg_stat_ssl WHERE pid = pg_backend_pid())" </dev/null)" \
  || die 7 "$ROLE cannot sign in to $DB with gkoi/prod2/stats/DB_PASSWORD"
say "proof: $who"
say "@@END rc=0"
