#!/usr/bin/env bash
# The move's task scripts (envs/prod2/va-move/scripts) against real servers: two PostgreSQL 16 and two Valkey 8 containers
# whose network aliases are host names the guards accept. A task runs as ECS runs it: the joined script without comment
# lines as `/bin/sh -c <script>`, in the image PROD uses. As on RDS, the NEW master is NOT a superuser and the app role owns
# its database. No TLS here (PGSSLMODE=prefer; the task definition says require: the terraform test pins that).
# Needs Docker and the images below. It makes and removes its own network and containers, by name, on cores 2-19.
# Run: tools/tests/move-db/local-proof.sh   (exit 0 = all as expected)
set -u
SCRIPTS="$(cd "$(dirname "$(readlink -f "$0")")/../../../envs/prod2/va-move/scripts" && pwd)"
PG_SERVER="${PG_SERVER_IMAGE:-postgres:16}" PG_TASK="${PG_TASK_IMAGE:-postgres:16.15-alpine}"
VK="${VALKEY_IMAGE:-valkey/valkey:8}" ENGINE="${ENGINE_API_IMAGE:-mikaido/api:d0e7143}"
N="gkoi-move-proof-$$"
CPUS=--cpuset-cpus=2-19
W="$(mktemp -d)"
cleanup() {
  docker rm -f -v "$N-bg" "$N-bg2" "$N-old" "$N-new" "$N-vkold" "$N-vknew" "$N-task" >/dev/null 2>&1
  docker network rm "$N" >/dev/null 2>&1
  rm -rf "$W"
}
trap cleanup EXIT
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>
stop() { echo "local proof: $*" >&2; exit 1; }

grep -hvE '^[[:space:]]*#' "$SCRIPTS/restore.sh" "$SCRIPTS/copy.sh" >"$W/copy"
grep -vE '^[[:space:]]*#' "$SCRIPTS/valkey-keys.sh" >"$W/keys"

declare -A DB=([cms]=aisolver_cms [engine]=mikaido [fm]=filemanager [stats]=stats)
declare -A ROLE=([cms]=cms [engine]=mikaido_app [fm]=filemanager_app [stats]=stats_app)
old_host() { echo "gkoi-prod2-pg-$1.o.us-west-2.rds.amazonaws.com"; }
new_host() { echo "gkoi-prod2-pg-$1.n.us-east-1.rds.amazonaws.com"; }

# --- the servers -----------------------------------------------------------------------------------------------------
old_alias=() new_alias=()
for p in cms engine fm stats; do
  old_alias+=(--network-alias "$(old_host "$p")"); new_alias+=(--network-alias "$(new_host "$p")")
done
docker network create "$N" >/dev/null || stop "no network"
docker run -d --name "$N-old" $CPUS --network "$N" "${old_alias[@]}" -e POSTGRES_PASSWORD=proof "$PG_SERVER" -c log_statement=all >/dev/null || stop "OLD did not start"
docker run -d --name "$N-new" $CPUS --network "$N" "${new_alias[@]}" -e POSTGRES_PASSWORD=proof "$PG_SERVER" -c log_statement=all >/dev/null || stop "NEW did not start"
sql() { # <old|new> <database> <sql>: as the superuser
  docker exec "$N-$1" psql -X -q -At -v ON_ERROR_STOP=1 -U postgres -d "$2" -c "$3"
}
for s in old new; do
  for ((i = 0; i < 60; i++)); do # over TCP: the image's first, temporary server listens on the socket only
    if docker exec "$N-$s" pg_isready -q -h 127.0.0.1; then break; fi
    sleep 1
  done
  [ "$i" -lt 60 ] || stop "$s does not answer"
done
sql new postgres "CREATE ROLE newmaster LOGIN CREATEDB CREATEROLE PASSWORD 'masterpw'; GRANT pg_monitor, pg_signal_backend TO newmaster" || stop "the NEW master"
sql old postgres "CREATE ROLE outsider LOGIN PASSWORD 'x'" || stop "the outsider role"

cat >"$W/fixture.sql" <<'SQL'
CREATE EXTENSION pgcrypto;
CREATE SCHEMA extra;
CREATE TYPE mood AS ENUM ('ok', 'bad');
CREATE TABLE items (id bigserial PRIMARY KEY, name text, at timestamptz DEFAULT now(), price numeric(10, 2), raw bytea, m mood, j jsonb);
INSERT INTO items (name, price, raw, m, j) SELECT 'item ' || g, g / 3.0, decode(md5(g::text), 'hex'), 'ok', jsonb_build_object('g', g) FROM generate_series(1, 500) g;
CREATE TABLE extra.notes (id int PRIMARY KEY, body text);
INSERT INTO extra.notes VALUES (1, 'one'), (2, NULL), (3, E'tab\tand\nline');
CREATE TABLE empty_one (id int);
CREATE TABLE kinds (id int PRIMARY KEY, kind varchar(20) NOT NULL DEFAULT 'a' CHECK (kind IN ('a', 'b', 'c')), item bigint REFERENCES items (id));
CREATE INDEX kinds_lower ON kinds (lower(kind)) WHERE kind IN ('a', 'b');
COMMENT ON TABLE kinds IS 'a table comment';
CREATE VIEW item_names AS SELECT name FROM items;
CREATE FUNCTION twice(i int) RETURNS int LANGUAGE sql AS 'SELECT i * 2';
REVOKE EXECUTE ON FUNCTION twice(int) FROM PUBLIC;
GRANT SELECT ON extra.notes TO PUBLIC;
SELECT lo_from_bytea(0, 'a large object');
SQL
docker cp -q "$W/fixture.sql" "$N-old:/tmp/fixture.sql" || stop "the fixture"
for p in cms engine fm stats; do
  d="${DB[$p]}" r="${ROLE[$p]}"
  sql old postgres "CREATE ROLE $r LOGIN PASSWORD 'pw-$p'" || stop "the $p role"
  sql old postgres "CREATE DATABASE $d OWNER $r" || stop "the $p database"
  docker exec "$N-old" psql -X -q -v ON_ERROR_STOP=1 -U "$r" -d "$d" -f /tmp/fixture.sql >/dev/null || stop "the $p fixture"
done
sql old postgres "ALTER ROLE filemanager_app SET statement_timeout = '45s'; ALTER DATABASE filemanager SET timezone = 'Europe/London'; ALTER ROLE filemanager_app IN DATABASE filemanager SET search_path = public, extra" || stop "the fm settings"
sql old postgres "ALTER ROLE stats_app CONNECTION LIMIT 25; ALTER ROLE stats_app SET statement_timeout = '30s'; REVOKE CONNECT, TEMPORARY ON DATABASE stats FROM PUBLIC" || stop "the stats settings"

# --- one task --------------------------------------------------------------------------------------------------------
OUT="" TOKEN="" TASK_NAME="$N-task" # bg runs one beside the others
task() { # <expected rc> <expected text> <product> <MODE> [NAME=value …]
  local want="$1" text="$2" p="$3" mode="$4" rc e; shift 4
  local env=(-e "MODE=$mode" -e "PRODUCT=$p" -e CONTROL_HOME=usw2 -e "DB_NAME=${DB[$p]}" -e "DB_ROLE=${ROLE[$p]}"
    -e "PGHOST_OLD=$(old_host "$p")" -e "PGHOST_NEW=$(new_host "$p")" -e PGSSLMODE=prefer -e WORK=/work
    -e "APP_PASSWORD=pw-$p" -e NEW_MASTER_USER=newmaster -e NEW_MASTER_PASSWORD=masterpw)
  for e in "$@"; do env+=(-e "$e"); done
  OUT="$(timeout -k 5 120 docker run --rm --name "$TASK_NAME" $CPUS --network "$N" --tmpfs /work "${env[@]}" --entrypoint /bin/sh "$PG_TASK" -c "$(cat "$W/copy")" 2>&1)"
  rc=$?
  case "$rc" in 124 | 137) docker rm -f -v "$TASK_NAME" >/dev/null 2>&1 ;; esac # it hung: the container outlives its client
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$p $mode ${*} -> rc $rc · $text"
  else bad "$p $mode ${*} -> rc $rc (want $want), want text '$text'"; tail -30 <<<"$OUT" | sed 's/^/     /'; fi
  if grep -qE 'masterpw|pw-(cms|engine|fm|stats)' <<<"$OUT"; then bad "a password is in the output"; fi
}
bg() { # <name> <product> <MODE> [NAME=value …]: a task in the background; its result: bg_result <name>
  local name="$1"; shift
  ( TASK_NAME="$N-$name"; task 0 "" "$@" >/dev/null; printf '%s\n' "$OUT" >"$W/$name.out" ) &
}
bg_result() { grep -E '_OK|ERROR' "$W/$1.out" | tail -1; }
till() { # <what> <seconds> <command …>: waits until the command prints a non-zero number
  local what="$1" i max=$(($2 * 10)); shift 2
  for ((i = 0; i < max; i++)); do [ "$("$@" 2>/dev/null || echo 0)" = 0 ] || return 0; sleep 0.1; done
  bad "never seen: $what"
}
ours() { sql old "$1" "SELECT count(*) FROM pg_stat_activity WHERE application_name = 'gkoi-move-db' AND datname = '$1' AND $2"; } # <database> <condition>
verify_green() { task 0 VERIFY_OK "$1" verify; TOKEN="$(sed -n 's/.*FRESHNESS //p' <<<"$OUT" | tail -1)"; }
has_db() { sql new postgres "SELECT count(*) FROM pg_database WHERE datname = '$1'"; }
sleeper() { # <database> <role>: an open session on OLD
  docker exec -d "$N-old" psql -X -U "$2" -d "$1" -c "SELECT pg_sleep(600)"
  for ((i = 0; i < 50; i++)); do
    [ "$(sql old postgres "SELECT count(*) FROM pg_stat_activity WHERE datname = '$1' AND query LIKE '%pg_sleep(600)%'")" = 0 ] || return 0
    sleep 0.1
  done
  stop "the test session did not open"
}
wake() { sql old postgres "SELECT count(pg_terminate_backend(pid, 5000)) FROM pg_stat_activity WHERE datname = '$1' AND query LIKE '%pg_sleep(600)%'" >/dev/null; }
app_on_old() { # <product>: can the app role sign in to its OLD database?
  if docker exec "$N-old" psql -X -q -At -U "${ROLE[$1]}" -d "${DB[$1]}" -c 'SELECT 1' >/dev/null 2>&1; then echo yes; else echo no; fi
}

echo "--- wrong hosts and bad input: refused before any connection"
task 2 "PGHOST_NEW" fm copy "PGHOST_NEW=$(old_host fm)"
task 2 "PGHOST_NEW" fm reset "PGHOST_NEW=$(new_host cms)"
task 2 "PGHOST_NEW" fm reset "PGHOST_NEW=$(new_host fm),$(old_host fm)"
task 2 "PGHOST_NEW" fm reset "PGHOST_NEW=127.0.0.1"
task 2 "PGHOST_OLD" fm copy "PGHOST_OLD=$(new_host fm)"
task 2 "PGHOST_OLD" fm verify "PGHOST_OLD=$(old_host engine)"
task 2 "MODE is not set" fm ""
task 2 "trial-keep is not for the engine" engine trial-keep
task 2 "create-empty is for the engine only" fm create-empty
task 2 "not a verify's FRESHNESS token" fm ready
eq "databases on NEW" "$(sql new postgres "SELECT count(*) FROM pg_database WHERE NOT datistemplate")" 1

echo "--- rehearsal, with the product up"
sleeper mikaido mikaido_app
task 0 TRIAL_OK engine trial; eq "engine database after the trial" "$(has_db mikaido)" 0
wake mikaido
task 0 TRIAL_OK cms trial-keep; eq "cms copy kept" "$(sql new aisolver_cms 'SELECT count(*) FROM items')" 500
task 4 "holds" cms trial; eq "a second trial leaves the first copy" "$(sql new aisolver_cms 'SELECT count(*) FROM items')" 500
task 3 "cannot sign in" cms trial APP_PASSWORD=wrong; eq "a trial that cannot read OLD leaves it too" "$(sql new aisolver_cms 'SELECT count(*) FROM items')" 500
task 0 RESET_OK cms reset; eq "cms after the reset" "$(has_db aisolver_cms)" 0
task 0 EMPTY_OK engine create-empty
eq "engine: empty, owned by its role" "$(sql new mikaido "SELECT (SELECT count(*) FROM pg_class WHERE relnamespace = 'public'::regnamespace) || ' ' || pg_get_userbyid(datdba) FROM pg_database WHERE datname = 'mikaido'")" "0 mikaido_app"
task 0 RESET_OK engine reset

echo "--- a rehearsal beside a live product"
sql old aisolver_cms "SET ROLE cms; CREATE TABLE big AS SELECT g AS id, md5(g::text) AS a, repeat(md5(g::text), 4) AS b FROM generate_series(1, 400000) g" || stop "the big table"
cat >"$W/writer.sql" <<'SQL'
INSERT INTO items (name, price, m) VALUES ('live', 1, 'ok');
UPDATE items SET price = price + 1 WHERE id % 50 = 1;
DELETE FROM items WHERE id = (SELECT min(id) FROM items);
SQL
docker cp -q "$W/writer.sql" "$N-old:/tmp/writer.sql" || stop "the writer"
docker exec -d "$N-old" sh -c 'touch /tmp/run; while [ -f /tmp/run ]; do psql -X -q -U cms -d aisolver_cms -f /tmp/writer.sql >/dev/null 2>&1; done'
before="$(sql old aisolver_cms "SELECT max(id) FROM items")"
task 0 TRIAL_OK cms trial
docker exec "$N-old" rm -f /tmp/run
after="$(sql old aisolver_cms "SELECT max(id) FROM items")"
if [ "$after" -gt "$before" ]; then ok "the product wrote during the trial"; else bad "the writer wrote nothing"; fi

docker exec -d "$N-old" psql -X -U cms -d aisolver_cms -c "BEGIN" -c "LOCK TABLE extra.notes" -c "SELECT pg_sleep(600)"
till "the migration's lock" 5 sql old aisolver_cms "SELECT count(*) FROM pg_locks WHERE mode = 'AccessExclusiveLock' AND relation = 'extra.notes'::regclass"
t="$SECONDS"
task 17 "a schema change or lock was in progress on aisolver_cms (OLD); retry" cms trial
if [ $((SECONDS - t)) -lt 25 ]; then ok "it gave up after the lock limit"; else bad "it waited $((SECONDS - t)) s"; fi
eq "nothing on NEW" "$(has_db aisolver_cms)" 0
wake aisolver_cms

# The other way round: OUR locks in a migration's way. A tenth of a core makes the dump of the big table last.
bg bg cms trial
till "the dump of the big table" 30 ours aisolver_cms "query LIKE 'COPY public.big%'"
docker update --cpus 0.1 "$N-bg" >/dev/null || stop "the slow task"
t="$SECONDS"
docker exec -d "$N-old" psql -X -U cms -d aisolver_cms -c "ALTER TABLE items ADD COLUMN zz int"
till "the migration" 60 sql old aisolver_cms "SELECT count(*) FROM pg_attribute WHERE attrelid = 'items'::regclass AND attname = 'zz' AND NOT attisdropped"
took=$((SECONDS - t))
if [ "$took" -lt 12 ]; then ok "a migration got through beside a trial in ${took}s"; else bad "a migration waited ${took}s"; fi
docker update --cpus 4 "$N-bg" >/dev/null
wait
eq "that trial" "$(bg_result bg)" "copy: ERROR: TRIAL failed (exit 17; the lines above)"
sql old aisolver_cms "ALTER TABLE items DROP COLUMN zz; DROP TABLE big"
eq "the limits of our reads on OLD" "$(grep -o 'READ_OPTS="[^"]*"' "$W/copy" | grep -oE '(statement|lock|session)_timeout=[0-9]+' | paste -sd' ')" "statement_timeout=600000 lock_timeout=5000 session_timeout=120000"
eq "read-write sessions on OLD are opened by" "$(awk '/^[a-z_]+\(\) \{/ { f = $1 } /(^|[^a-z_])qf / && f != "qf()" { print f }' "$W/copy" | sort -u | paste -sd' ')" "do_fence() do_unfence()"
task 0 RESET_OK cms reset

echo "--- two tasks for one product"
sql old mikaido "SET ROLE mikaido_app; CREATE TABLE big AS SELECT g AS id, md5(g::text) AS a FROM generate_series(1, 1500000) g" || stop "the big table"
bg bg engine copy
till "the first task's lock" 30 sql new postgres "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND granted"
task 18 "another task for engine is running" engine copy
task 18 "another task for engine is running" engine reset
task 0 RESET_OK cms reset # another product is not in its way
wait
eq "the first task" "$(bg_result bg | grep -o COPY_OK)" COPY_OK
eq "its copy is whole" "$(sql new mikaido 'SELECT count(*) FROM big')" 1500000
eq "no lock is left" "$(sql new postgres "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory'")" 0
bg bg engine verify
till "the lock" 30 sql new postgres "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND granted"
docker kill "$N-bg" >/dev/null; wait; sleep 1
task 0 RESET_OK engine reset # a killed task leaves no lock behind
sql old mikaido "DROP TABLE big"

echo "--- the final copy"
sleeper filemanager filemanager_app
task 9 "other session(s) on filemanager (OLD): filemanager_app:1" fm copy; eq "nothing on NEW" "$(has_db filemanager)" 0
wake filemanager
sleeper filemanager postgres
task 9 "other session(s) on filemanager (OLD): postgres:1" fm copy
wake filemanager
sql old filemanager "GRANT SELECT ON items TO outsider"
task 5 "pg_restore FAILED" fm copy; eq "a failed copy leaves nothing" "$(has_db filemanager)" 0
sql old filemanager "REVOKE SELECT ON items FROM outsider"
task 0 COPY_OK fm copy
task 4 "holds" fm copy; eq "a second copy leaves the first" "$(sql new filemanager 'SELECT count(*) FROM items')" 500
task 11 "DIFFERENT: SET db TimeZone; SET role statement_timeout; SET roledb search_path; " fm verify # settings not carried yet
eq "the clear password on NEW's log" "$(docker logs "$N-new" 2>&1 | grep -v "CREATE ROLE newmaster" | grep -cE 'pw-(cms|engine|fm|stats)|masterpw')" 0
eq "the app role's password is a SCRAM verifier" "$(sql new postgres "SELECT left(rolpassword, 14) FROM pg_authid WHERE rolname = 'filemanager_app'")" 'SCRAM-SHA-256$'
task 0 SETTINGS_OK fm settings
verify_green fm

echo "--- each kind of difference is found (exit 11)"
differs() { # <what> <sql on NEW> <fact> <sql that undoes it>
  sql new filemanager "$2" >/dev/null || stop "$1"
  task 11 "DIFFERENT: $3; " fm verify
  sql new filemanager "$4" >/dev/null || stop "$1 (undo)"
}
differs "a row less" "CREATE TABLE extra.keep AS SELECT 1; DROP TABLE extra.keep; DELETE FROM extra.notes WHERE id = 1" "TABLE extra.notes" "INSERT INTO extra.notes VALUES (1, 'one')"
differs "same count, other content" "UPDATE extra.notes SET body = 'One' WHERE id = 1" "TABLE extra.notes" "UPDATE extra.notes SET body = 'one' WHERE id = 1"
differs "a sequence" "SELECT setval('items_id_seq', 499)" "SEQ public.items_id_seq" "SELECT setval('items_id_seq', 500)"
differs "an owner" "ALTER FUNCTION twice(int) OWNER TO newmaster; GRANT EXECUTE ON FUNCTION twice(int) TO filemanager_app; REVOKE EXECUTE ON FUNCTION twice(int) FROM newmaster" "OWNER routine public.twice(integer)" "ALTER FUNCTION twice(int) OWNER TO filemanager_app"
differs "a grant" "REVOKE SELECT ON extra.notes FROM PUBLIC" "ACL relation extra.notes PUBLIC SELECT" "SET ROLE filemanager_app; GRANT SELECT ON extra.notes TO PUBLIC"
differs "a setting" "ALTER DATABASE filemanager SET timezone = 'UTC'" "SET db TimeZone" "ALTER DATABASE filemanager SET timezone = 'Europe/London'"
differs "an extension" "CREATE EXTENSION citext" "EXT citext" "DROP EXTENSION citext"
sleeper filemanager filemanager_app; task 9 "other session(s)" fm verify; wake filemanager

echo "--- each kind of schema difference is found (exit 11)"
differs_schema() { # <sql on NEW> <a line of the difference> <sql that undoes it>
  sql new filemanager "SET ROLE filemanager_app; $1" >/dev/null || stop "$1"
  task 11 "$2" fm verify
  sql new filemanager "SET ROLE filemanager_app; $3" >/dev/null || stop "$3"
}
differs_schema "ALTER TABLE kinds DROP CONSTRAINT kinds_pkey" "ADD CONSTRAINT kinds_pkey PRIMARY KEY (id)" "ALTER TABLE kinds ADD CONSTRAINT kinds_pkey PRIMARY KEY (id)"
differs_schema "ALTER TABLE items ALTER at DROP DEFAULT" "at timestamp with time zone DEFAULT now()" "ALTER TABLE items ALTER at SET DEFAULT now()"
differs_schema "CREATE OR REPLACE VIEW item_names AS SELECT 'x'::text AS name FROM items" "'x'::text AS name" "CREATE OR REPLACE VIEW item_names AS SELECT name FROM items"
differs_schema "CREATE OR REPLACE FUNCTION twice(i int) RETURNS int LANGUAGE sql AS 'SELECT i * 3'" "SELECT i * 3" "CREATE OR REPLACE FUNCTION twice(i int) RETURNS int LANGUAGE sql AS 'SELECT i * 2'"
differs_schema "ALTER TABLE kinds DROP CONSTRAINT kinds_kind_check; ALTER TABLE kinds ADD CONSTRAINT kinds_kind_check CHECK (kind IN ('a', 'b', 'd'))" "'d'" "ALTER TABLE kinds DROP CONSTRAINT kinds_kind_check; ALTER TABLE kinds ADD CONSTRAINT kinds_kind_check CHECK (kind IN ('a', 'b', 'c'))"
differs_schema "DROP INDEX kinds_lower" "CREATE INDEX kinds_lower" "CREATE INDEX kinds_lower ON kinds (lower(kind)) WHERE kind IN ('a', 'b')"

echo "--- a read that fails is not 'nobody there'"
verify_green fm
sql new filemanager "REVOKE SELECT ON pg_stat_activity FROM PUBLIC"
task 3 "reading pg_stat_activity on NEW failed" fm ready "READY_FRESHNESS=$TOKEN"
sql new filemanager "GRANT SELECT ON pg_stat_activity TO PUBLIC"
sql old filemanager "REVOKE SELECT ON pg_stat_activity FROM PUBLIC"
task 3 "reading pg_stat_activity on OLD failed" fm verify
sql old filemanager "GRANT SELECT ON pg_stat_activity TO PUBLIC; REVOKE SELECT ON pg_stat_user_tables FROM PUBLIC"
task 3 "reading the write counters on OLD failed" fm verify
sql old filemanager "GRANT SELECT ON pg_stat_user_tables TO PUBLIC"
sql new postgres "REVOKE SELECT ON pg_stat_activity FROM PUBLIC; REVOKE pg_monitor FROM newmaster"
task 3 "reading pg_stat_activity on NEW failed" fm reset
eq "the copy is still there" "$(has_db filemanager)" 1
sql new postgres "GRANT SELECT ON pg_stat_activity TO PUBLIC; GRANT pg_monitor TO newmaster"

echo "--- ready and fence"
verify_green fm
sql old filemanager "ANALYZE" # what an autovacuum does in the minutes after the stop: not a write
task 0 READY_OK fm ready "READY_FRESHNESS=$TOKEN"
sleeper filemanager filemanager_app; task 14 "other session(s)" fm ready "READY_FRESHNESS=$TOKEN"; wake filemanager
sql old filemanager "INSERT INTO extra.notes VALUES (9, 'late')"
task 14 "not fenced" fm fence "READY_FRESHNESS=$TOKEN"
eq "a refused fence is off" "$(app_on_old fm) $(sql old postgres "SELECT coalesce(shobj_description(oid, 'pg_database'), 'no comment') FROM pg_database WHERE datname = 'filemanager'")" "yes no comment"
sql old filemanager "DELETE FROM extra.notes WHERE id = 9"
task 14 "changed since the verify" fm ready "READY_FRESHNESS=$TOKEN"
verify_green fm
sleeper filemanager postgres
task 16 "the fence is OFF again" fm fence "READY_FRESHNESS=$TOKEN"
wake filemanager
eq "a fence taken off" "$(app_on_old fm) $(sql old postgres "SELECT has_database_privilege('public', 'filemanager', 'CONNECT')")" "yes t"
task 0 READY_OK fm ready "READY_FRESHNESS=$TOKEN"
sleeper filemanager filemanager_app # a leftover of the app itself is ended
task 0 "ended=1" fm fence "READY_FRESHNESS=$TOKEN"
eq "the app on the fenced database" "$(app_on_old fm)" no
task 0 "already fenced" fm fence "READY_FRESHNESS=$TOKEN"

echo "--- a fence that was cut off: the order the task names works"
task 0 UNFENCE_OK fm unfence
sql old filemanager "COMMENT ON DATABASE filemanager IS 'gkoi-fence public_connect=t pending'; REVOKE CONNECT ON DATABASE filemanager FROM PUBLIC, filemanager_app"
task 14 "unfence fm --yes · verify fm · ready fm · fence fm --yes" fm fence "READY_FRESHNESS=$TOKEN"
task 0 UNFENCE_OK fm unfence
verify_green fm
task 0 READY_OK fm ready "READY_FRESHNESS=$TOKEN"
task 0 FENCE_OK fm fence "READY_FRESHNESS=$TOKEN"

echo "--- the two locks"
for m in trial trial-keep copy settings reset; do task 15 "is fenced" fm "$m"; done
eq "the final copy" "$(sql new filemanager 'SELECT count(*) FROM items')" 500
for m in trial copy settings reset unfence; do task 15 "home is us-east-1" fm "$m" CONTROL_HOME=use1; done
task 0 UNFENCE_OK fm unfence
eq "BACK" "$(app_on_old fm) $(sql old postgres "SELECT has_database_privilege('public', 'filemanager', 'CONNECT')")" "yes t"
docker exec -d "$N-new" psql -X -U postgres -d filemanager -c "SELECT pg_sleep(20)"; sleep 1
task 13 "nothing dropped" fm reset
sql new postgres "SELECT pg_terminate_backend(pid, 5000) FROM pg_stat_activity WHERE datname = 'filemanager'" >/dev/null
task 0 RESET_OK fm reset

echo "--- stats: its own limits, PUBLIC kept out, also through a fence and back"
task 0 COPY_OK stats copy
eq "stats limits" "$(sql new postgres "SELECT rolconnlimit || ' ' || array_to_string(rolconfig, ',') || ' ' || has_database_privilege('public', 'stats', 'CONNECT') || ' ' || has_database_privilege('public', 'stats', 'TEMPORARY') FROM pg_roles WHERE rolname = 'stats_app'")" "25 statement_timeout=30s false false"
task 0 SETTINGS_OK stats settings
verify_green stats
task 0 READY_OK stats ready "READY_FRESHNESS=$TOKEN"
task 0 "public_connect=f" stats fence "READY_FRESHNESS=$TOKEN"
task 0 UNFENCE_OK stats unfence
eq "stats after BACK" "$(app_on_old stats) $(sql old postgres "SELECT has_database_privilege('public', 'stats', 'CONNECT')")" "yes f"

echo "--- reach"
o="$(old_host fm):5432" w="$(new_host fm):5432"
task 0 REACH_OK fm reach "REACH_TARGETS=$o $w 127.0.0.1:1" "EXPECT_OPEN=$w $o"
task 8 "differs from EXPECT_OPEN" fm reach "REACH_TARGETS=$o $w" "EXPECT_OPEN=$o"

echo "--- Valkey"
docker run -d --name "$N-vkold" $CPUS --network "$N" --network-alias master.gkoi-prod2-valkey-engine.o.usw2.cache.amazonaws.com "$VK" >/dev/null || stop "OLD Valkey"
docker run -d --name "$N-vknew" $CPUS --network "$N" --network-alias master.gkoi-prod2-valkey-engine.n.use1.cache.amazonaws.com \
  --network-alias master.gkoi-prod2-valkey-cms.n.use1.cache.amazonaws.com "$VK" >/dev/null || stop "NEW Valkey"
vk() { local s="$1"; shift; docker exec "$N-vk$s" valkey-cli "$@"; }
for s in old new; do for ((i = 0; i < 30; i++)); do if [ "$(vk "$s" PING 2>/dev/null)" = PONG ]; then break; fi; sleep 0.5; done; done
OLD_URL=redis://master.gkoi-prod2-valkey-engine.o.usw2.cache.amazonaws.com:6379/3
NEW_URL=redis://master.gkoi-prod2-valkey-engine.n.use1.cache.amazonaws.com:6379
keys() { # <expected rc> <expected text> <product> <MODE> [NAME=value …]
  local want="$1" text="$2" p="$3" mode="$4" rc e; shift 4
  local env=(-e "MODE=$mode" -e "PRODUCT=$p" -e CONTROL_HOME=usw2 -e "NEW_URL=$NEW_URL")
  for e in "$@"; do env+=(-e "$e"); done
  OUT="$(timeout 120 docker run --rm --name "$N-task" $CPUS --network "$N" "${env[@]}" --entrypoint /bin/sh "$ENGINE" -c "$(cat "$W/keys")" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "valkey $p $mode ${*} -> rc $rc · $text"
  else bad "valkey $p $mode ${*} -> rc $rc (want $want), want text '$text'"; tail -15 <<<"$OUT" | sed 's/^/     /'; fi
}
K=engine:golive:start-mode
keys 7 "is empty" engine check "OLD_URL=$OLD_URL"
vk old -n 3 SET relay:registry:draining x >/dev/null
keys 0 "CHECK_OK equal=true" engine check "OLD_URL=$OLD_URL"
vk old -n 3 SET "$K" strict >/dev/null
keys 0 "CHECK_OK equal=false" engine check "OLD_URL=$OLD_URL"
keys 0 "COPY_KEYS_OK" engine copy-keys "OLD_URL=$OLD_URL"
eq "carried, that key only, same db" "$(vk new -n 3 GET "$K") $(vk new -n 3 DBSIZE)" "strict 1"
vk old -n 3 DEL "$K" >/dev/null
keys 0 "COPY_KEYS_OK" engine copy-keys "OLD_URL=$OLD_URL"; eq "absent on OLD, absent on NEW" "$(vk new -n 3 EXISTS "$K")" 0
keys 2 "refusing" engine copy-keys "OLD_URL=$OLD_URL" "NEW_URL=$OLD_URL"
keys 2 "refusing" cms flush-new
keys 2 "refusing" engine flush-new "NEW_URL=$OLD_URL"
keys 15 "us-east-1" engine flush-new CONTROL_HOME=use1
keys 15 "us-east-1" engine copy-keys CONTROL_HOME=use1 "OLD_URL=$OLD_URL"
vk new -n 3 SET a 1 >/dev/null; vk new SET b 1 >/dev/null
keys 0 "keys in all dbs=2" engine flush-new; eq "NEW after the flush" "$(vk new INFO keyspace | grep -c '^db')" 0
vk new SET b 1 >/dev/null
keys 0 "FLUSH_OK" cms flush-new "NEW_URL=redis://master.gkoi-prod2-valkey-cms.n.use1.cache.amazonaws.com:6379"
eq "OLD untouched" "$(vk old -n 3 DBSIZE)" 1

echo "$((n - fails)) of $n local-proof steps as expected"
[ "$fails" = 0 ]
