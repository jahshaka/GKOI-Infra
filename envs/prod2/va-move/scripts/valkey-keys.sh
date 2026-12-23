#!/bin/sh
# The move's Valkey task (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B10): gkoi-prod2-move-valkey-<cms|engine|fm>, image = the engine's
# app image (engine-api), run from that image's WORKDIR so `node` resolves its ioredis. The NEW stores start EMPTY;
# exactly one key is carried over, the engine's:
#   engine:golive:start-mode   the admin's go-live start-mode override (no TTL)
# NOT relay:registry:draining: at the switch all five media boxes are draining, and carried over they would stay closed.
# The db number is the OLD URL's path (/N; none = 0). It counts for BOTH sides: the new engine REDIS_URL is built as the
# NEW store's url + that same number (va-secrets). By MODE (a RunTask override; none in the task definition, so a bare
# run does nothing):
#   check      engine only, read-only: DBSIZE of each side; the key's type / size / TTL on each side and whether they are
#              EQUAL. Exit 7 when the key is absent AND the whole OLD db is empty (a wrong db number or store would
#              compare "equal"); a key never set in a store that holds others is a valid answer (absent on both).
#   copy-keys  engine only, writes NEW only, in ONE MULTI/EXEC: DEL the NEW key, OLD's value with its type, its TTL only
#              when OLD has one; a key absent on OLD is absent on NEW afterwards. Then the check above; exit 0 only when
#              EQUAL with equal TTL state. Nothing else is touched.
#   flush-new  cms, engine, fm: FLUSHALL on the NEW store (after the idle boot), then no db may hold a key. OLD_URL is not read.
# copy-keys and flush-new run only while CONTROL_HOME (the home of the last va-move apply) is usw2 (exit 15).
# THE HOST GUARDS run before any connection and have no switch (exit 2): NEW must be
#   [master.]gkoi-prod2-valkey-<PRODUCT>.….use1.cache.amazonaws.com and OLD the same with .usw2. (ElastiCache writes the
#   short region name in its host names). The local proof gives its containers such names.
# Environment: MODE, PRODUCT, CONTROL_HOME; secrets NEW_URL (gkoi/prod2/<product>/valkey url) and, engine only, OLD_URL
#   (gkoi/prod2/move/engine-old-redis-url).
# Never prints a URL, a token or a key's VALUE: key names, types, sizes, TTL states, host names, db numbers and yes/no
# only. The URLs reach node through its environment, never its argv.
# Exit: 0 ok · 2 bad input or a wrong host · 3 unreachable / auth refused / a command failed · 4 the key has a type this
#   task does not carry · 5 after copy-keys the key differs, or after flush-new the store is not empty · 6 ioredis does
#   not resolve from this image's working directory · 7 the OLD db is empty · 15 the home is use1.
set -eu

die() { c="$1"; shift; printf 'valkey-keys: ERROR: %s\n' "$*" >&2; exit "$c"; }

case "${PRODUCT:-}" in cms | engine | fm) ;; *) die 2 "PRODUCT must be cms, engine or fm (got '${PRODUCT:-}')" ;; esac
case "${CONTROL_HOME:-}" in usw2 | use1) ;; *) die 2 "CONTROL_HOME must be usw2 or use1 (got '${CONTROL_HOME:-}')" ;; esac
case "${MODE:-}" in
  check | copy-keys) [ "$PRODUCT" = engine ] || die 2 "$MODE is for the engine only (the other stores start empty)" ;;
  flush-new) ;;
  "") die 2 "MODE is not set (check | copy-keys | flush-new): nothing done" ;;
  *) die 2 "unknown MODE '${MODE}'" ;;
esac
if [ "$MODE" != check ] && [ "$CONTROL_HOME" != usw2 ]; then
  die 15 "$MODE: the control plane's home is us-east-1 (CONTROL_HOME, as va-move was applied): the NEW store is the LIVE one"
fi
command -v node >/dev/null 2>&1 || die 2 "no node in this image"
export MODE

# The JavaScript below uses double quotes only (it sits in a single-quoted shell string).
exec node -e '
const say = (m) => console.log("valkey-keys: " + m);
const die = (c, m) => { console.error("valkey-keys: ERROR: " + m); process.exit(c); };
let Redis;
try { Redis = require("ioredis"); } catch (e) { die(6, "ioredis does not resolve from " + process.cwd() + " (" + e.code + ")"); }
const KEYS = ["engine:golive:start-mode"];
const mode = process.env.MODE, product = process.env.PRODUCT;
const parse = (name, region) => {
  const v = process.env[name];
  if (!v) die(2, name + " is empty (its secret)");
  let u;
  try { u = new URL(v); } catch (e) { die(2, name + " is not a URL"); }
  if (u.protocol !== "redis:" && u.protocol !== "rediss:") die(2, name + " is not a redis:// or rediss:// URL");
  // The db number is the URL path (/N), exactly as the engine reads it; no path = db 0 (the same default it gets).
  const path = (u.pathname || "").replace(/^\//, "");
  if (path !== "" && !/^[0-9]{1,2}$/.test(path)) die(2, name + " has a path that is not a db number");
  const host = u.hostname.toLowerCase();
  if (!host.replace(/^master\./, "").startsWith("gkoi-prod2-valkey-" + product + ".") || !host.endsWith("." + region + ".cache.amazonaws.com"))
    die(2, name + " names " + host + ", which is not the primary of the " + product + " store in " + region + ": refusing");
  return { url: v, host, port: u.port || "6379", db: path === "" ? 0 : Number(path) };
};
const newT = parse("NEW_URL", "use1"), oldT = mode === "flush-new" ? null : parse("OLD_URL", "usw2");
if (oldT) newT.db = oldT.db; // the new engine REDIS_URL carries the old number
const connect = async (t) => {
  const c = new Redis(t.url, { lazyConnect: true, connectTimeout: 10000, maxRetriesPerRequest: 1, retryStrategy: () => null, enableOfflineQueue: false });
  c.on("error", () => {});
  try { await c.connect(); await c.select(t.db); } catch (e) { die(3, "cannot reach / sign in to " + t.host + ":" + t.port + " (" + (e.code || e.name) + ")"); }
  return c;
};
// A key as { type, pttl, value, size }: the value is for the comparison only (never printed). The key is a string.
const read = async (c, key) => {
  const type = await c.type(key);
  const pttl = await c.pttl(key);
  let value = null, size = 0;
  if (type === "none") return { type, pttl, value, size };
  if (type === "string") { value = await c.get(key); size = value.length; }
  else die(4, key + " has type " + type + ", which this task does not carry; nothing written");
  return { type, pttl, value, size };
};
const ttlState = (p) => (p === -1 ? "none" : p === -2 ? "-" : "set");
const show = async (o, n) => {
  const oldSize = await o.dbsize();
  say("OLD " + oldT.host + ":" + oldT.port + " db" + oldT.db + " DBSIZE=" + oldSize + " · NEW " + newT.host + ":" + newT.port + " db" + newT.db + " DBSIZE=" + (await n.dbsize()));
  if (oldSize === 0) die(7, "db " + oldT.db + " on the OLD side (" + oldT.host + ") is empty: a wrong db number or store would compare equal. Confirm the address in the temporary secret; nothing written");
  let allEqual = true;
  for (const key of KEYS) {
    const a = await read(o, key), b = await read(n, key);
    const equal = a.type === b.type && a.value === b.value && ttlState(a.pttl) === ttlState(b.pttl);
    if (!equal) allEqual = false;
    say("KEY " + key + " · OLD exists=" + (a.type !== "none") + " type=" + a.type + " size=" + a.size + " ttl=" + ttlState(a.pttl) +
        " · NEW exists=" + (b.type !== "none") + " type=" + b.type + " size=" + b.size + " ttl=" + ttlState(b.pttl) + " · equal=" + equal);
  }
  return allEqual;
};
const write = async (n, key, a) => {
  const m = n.multi();
  m.del(key);
  if (a.type === "string") m.set(key, a.value);
  if (a.type !== "none" && a.pttl > 0) m.pexpire(key, a.pttl);
  const res = await m.exec();
  for (const [err] of res || []) if (err) throw err;
};
(async () => {
  const o = oldT && await connect(oldT), n = await connect(newT);
  try {
    say("product=" + product + " mode=" + mode + (oldT ? " keys=" + KEYS.join(",") : ""));
    if (mode === "flush-new") {
      const total = async () => [...(await n.info("keyspace")).matchAll(/^db[0-9]+:keys=([0-9]+)/gm)].reduce((s, m) => s + Number(m[1]), 0);
      say("NEW " + newT.host + ":" + newT.port + " keys in all dbs=" + (await total()));
      await n.flushall();
      const left = await total();
      if (left !== 0) die(5, "after the flush the store holds " + left + " key(s): something still writes to it");
      say("FLUSH_OK the " + product + " store on " + newT.host + " is empty");
    } else if (mode === "check") {
      say("CHECK_OK equal=" + (await show(o, n)));
    } else {
      await show(o, n);
      for (const key of KEYS) { const a = await read(o, key); await write(n, key, a); say("carried " + key + " (" + (a.type === "none" ? "absent on OLD: absent on NEW" : "ttl " + ttlState(a.pttl)) + ")"); }
      if (!(await show(o, n))) die(5, "after copy-keys the key differs between OLD and NEW (KEY lines above)");
      say("COPY_KEYS_OK equal on NEW");
    }
  } catch (e) {
    die(3, "a command failed (" + (e.code || e.name) + ": " + String(e.message || "").slice(0, 200) + ")");
  } finally {
    if (o) o.disconnect();
    n.disconnect();
  }
  process.exit(0);
})();
'
