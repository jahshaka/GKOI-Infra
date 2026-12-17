#!/bin/sh
# The split's engine Valkey key carry (SPEC-PROD-NO-CROSSOVER-V1 revision 5, R5.1 / R5.2 C2): gkoi-prod2-valkey-keys-engine,
# image = the engine's OWN app image (engine-api), run from that image's WORKDIR so `node` resolves the app's own
# ioredis. The NEW engine Valkey starts EMPTY; the engine needs exactly two of its keys carried over (scout Q6):
#   engine:golive:start-mode   the admin's go-live start-mode override (no TTL)
#   relay:registry:draining    the SET of DRAINING media box ids (no TTL; mikaido poolRegistry.ts)
# The db number of each side is read from its URL's path (/N; none = 0, the default the engine itself gets from such a
# URL): OLD_URL is the engine's OWN URL (gkoi/prod2/engine/REDIS_URL, which carries "/0"), so the OLD db is never
# assumed (audit N9); NEW_URL is the engine store's url (no db number: db 0, what the engine gets once that URL is
# written into its REDIS_URL). By MODE (a RunTask override; the task definition sets none, so a bare run does nothing):
#   check      DBSIZE of each side's db; for each of the two keys: exists / type / TTL on each side and whether the two
#              are EQUAL (type-aware: string, set, hash, list, zset). Read-only. Exit 7 when NEITHER key exists on the
#              OLD side (a wrong db number or an empty store would compare "equal": a person confirms); else exit 0
#              after a clean read (it reports; copy-keys judges).
#   copy-keys  on NEW only (refused when its host:port equals OLD's — after C2 writes the new URL into REDIS_URL, the
#              OLD side IS the new store and nothing can be overwritten): exit 7 when neither key exists on OLD (nothing
#              written); else for each key, in ONE MULTI/EXEC: DEL the NEW key, then write OLD's value with its type, then
#              its TTL (PEXPIRE) only when OLD has one; a key absent on OLD is absent on NEW afterwards. Then the check
#              above; exit 0 only when both keys are EQUAL with equal TTL state. Nothing else is touched: no FLUSHDB /
#              FLUSHALL, no key outside these two.
# Environment: MODE, PRODUCT (engine; a label for the log); secrets OLD_URL (gkoi/prod2/engine/REDIS_URL), NEW_URL
#   (gkoi/prod2/engine/valkey url).
# Never prints a URL, a token or a key's VALUE: key names, types, sizes, TTL states, host names, db numbers and yes/no
# only. The URLs reach node through its environment, never its argv.
# Exit: 0 ok · 2 bad input · 3 unreachable / auth refused / a command failed · 4 a key has a type this task does not
#   carry · 5 after copy-keys a key differs · 6 ioredis does not resolve from this image's working directory ·
#   7 neither key exists on the OLD side.
set -eu

die() { c="$1"; shift; printf 'valkey-keys: ERROR: %s\n' "$*" >&2; exit "$c"; }

case "${MODE:-}" in
  check | copy-keys) ;;
  "") die 2 "MODE is not set (check | copy-keys): nothing done" ;;
  *) die 2 "unknown MODE '${MODE}'" ;;
esac
command -v node >/dev/null 2>&1 || die 2 "no node in this image"
export MODE

# The JavaScript below uses double quotes only (it sits in a single-quoted shell string).
exec node -e '
const say = (m) => console.log("valkey-keys: " + m);
const die = (c, m) => { console.error("valkey-keys: ERROR: " + m); process.exit(c); };
let Redis;
try { Redis = require("ioredis"); } catch (e) { die(6, "ioredis does not resolve from " + process.cwd() + " (" + e.code + ")"); }
const KEYS = ["engine:golive:start-mode", "relay:registry:draining"];
const mode = process.env.MODE, product = process.env.PRODUCT || "?";
const parse = (name) => {
  const v = process.env[name];
  if (!v) die(2, name + " is empty (its secret)");
  let u;
  try { u = new URL(v); } catch (e) { die(2, name + " is not a URL"); }
  if (u.protocol !== "redis:" && u.protocol !== "rediss:") die(2, name + " is not a redis:// or rediss:// URL");
  // The db number is the URL path (/N), exactly as the engine reads it; no path = db 0 (the same default it gets).
  const path = (u.pathname || "").replace(/^\//, "");
  if (path !== "" && !/^[0-9]{1,2}$/.test(path)) die(2, name + " has a path that is not a db number");
  return { url: v, host: u.hostname.toLowerCase(), port: u.port || "6379", db: path === "" ? 0 : Number(path) };
};
const oldT = parse("OLD_URL"), newT = parse("NEW_URL");
if (mode === "copy-keys" && oldT.host === newT.host && oldT.port === newT.port) die(2, "NEW_URL points at the OLD node (" + oldT.host + "): copy-keys writes to a NEW node only");
const connect = async (t) => {
  const c = new Redis(t.url, { lazyConnect: true, connectTimeout: 10000, maxRetriesPerRequest: 1, retryStrategy: () => null, enableOfflineQueue: false });
  c.on("error", () => {});
  try { await c.connect(); await c.select(t.db); } catch (e) { die(3, "cannot reach / sign in to " + t.host + ":" + t.port + " (" + (e.code || e.name) + ")"); }
  return c;
};
// A key as { type, ttl, value }: value is a canonical string for the comparison (never printed); size is a count.
const read = async (c, key) => {
  const type = await c.type(key);
  const pttl = await c.pttl(key);
  let value = null, size = 0;
  if (type === "none") return { type, pttl, value, size };
  if (type === "string") { value = await c.get(key); size = value.length; }
  else if (type === "set") { const m = (await c.smembers(key)).sort(); value = JSON.stringify(m); size = m.length; }
  else if (type === "hash") { const h = await c.hgetall(key); const e = Object.keys(h).sort().map((k) => [k, h[k]]); value = JSON.stringify(e); size = e.length; }
  else if (type === "list") { const l = await c.lrange(key, 0, -1); value = JSON.stringify(l); size = l.length; }
  else if (type === "zset") { const z = await c.zrange(key, 0, -1, "WITHSCORES"); value = JSON.stringify(z); size = z.length / 2; }
  else die(4, key + " has type " + type + ", which this task does not carry; nothing written");
  return { type, pttl, value, size };
};
const ttlState = (p) => (p === -1 ? "none" : p === -2 ? "-" : "set");
const show = async (o, n) => {
  say("OLD " + oldT.host + ":" + oldT.port + " db" + oldT.db + " DBSIZE=" + (await o.dbsize()) + " · NEW " + newT.host + ":" + newT.port + " db" + newT.db + " DBSIZE=" + (await n.dbsize()));
  let allEqual = true, oldAny = false;
  for (const key of KEYS) {
    const a = await read(o, key), b = await read(n, key);
    if (a.type !== "none") oldAny = true;
    const equal = a.type === b.type && a.value === b.value && ttlState(a.pttl) === ttlState(b.pttl);
    if (!equal) allEqual = false;
    say("KEY " + key + " · OLD exists=" + (a.type !== "none") + " type=" + a.type + " size=" + a.size + " ttl=" + ttlState(a.pttl) +
        " · NEW exists=" + (b.type !== "none") + " type=" + b.type + " size=" + b.size + " ttl=" + ttlState(b.pttl) + " · equal=" + equal);
  }
  return { allEqual, oldAny };
};
const NONE_ON_OLD = "neither key exists in db " + oldT.db + " on the OLD side (" + oldT.host + "): a wrong db number or an empty store would compare equal — confirm the db with the engine REDIS_URL before going on";
const write = async (n, key, a) => {
  const m = n.multi();
  m.del(key);
  if (a.type === "string") m.set(key, a.value);
  else if (a.type === "set") { const v = JSON.parse(a.value); if (v.length) m.sadd(key, ...v); }
  else if (a.type === "hash") { const v = JSON.parse(a.value); if (v.length) m.hset(key, ...v.flat()); }
  else if (a.type === "list") { const v = JSON.parse(a.value); if (v.length) m.rpush(key, ...v); }
  else if (a.type === "zset") { const v = JSON.parse(a.value); const args = []; for (let i = 0; i < v.length; i += 2) args.push(v[i + 1], v[i]); if (args.length) m.zadd(key, ...args); }
  if (a.type !== "none" && a.pttl > 0) m.pexpire(key, a.pttl);
  const res = await m.exec();
  for (const [err] of res || []) if (err) throw err;
};
(async () => {
  const o = await connect(oldT), n = await connect(newT);
  try {
    say("product=" + product + " mode=" + mode + " keys=" + KEYS.join(","));
    if (mode === "check") {
      const r = await show(o, n);
      if (!r.oldAny) die(7, NONE_ON_OLD);
      say("CHECK_OK both keys equal=" + r.allEqual);
    } else {
      const vals = [];
      for (const key of KEYS) vals.push([key, await read(o, key)]);
      if (!vals.some(([, a]) => a.type !== "none")) die(7, NONE_ON_OLD + "; nothing written");
      for (const [key, a] of vals) { await write(n, key, a); say("carried " + key + " (" + (a.type === "none" ? "absent on OLD: absent on NEW" : a.type + ", " + a.size + " item(s), ttl " + ttlState(a.pttl)) + ")"); }
      const r = await show(o, n);
      if (!r.allEqual) die(5, "after copy-keys a key differs between OLD and NEW (KEY lines above)");
      say("COPY_KEYS_OK both keys equal on NEW");
    }
  } catch (e) {
    die(3, "a command failed (" + (e.code || e.name) + ": " + String(e.message || "").slice(0, 200) + ")");
  } finally {
    o.disconnect(); n.disconnect();
  }
  process.exit(0);
})();
'
