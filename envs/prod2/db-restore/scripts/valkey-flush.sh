#!/bin/sh
# The split's Valkey flush task (SPEC-PROD-NO-CROSSOVER-V1 B5b): gkoi-prod2-valkey-flush-<product>, image = the
# product's OWN app image (cms-server, engine-api or fm-api), run from that image's WORKDIR so `node` resolves the
# app's own ioredis. A product's NEW Valkey is a snapshot restore of the old shared node, so it holds every product's
# db number (engine 0, fm 1, cms 2). By MODE (a RunTask override; the task definition sets none, so a bare run does
# nothing):
#   check-old  on OLD_URL: the key count of EVERY db that INFO keyspace lists (db 0, 1, 2 always shown, 0 when absent;
#              any other db that holds keys is shown and flagged UNEXPECTED); when OWN_DB is 0 (the engine) also
#              whether engine:golive:start-mode exists in db 0 (a 0/1 count, never its value). Read-only.
#   check-new  the same on NEW_URL.
#   flush      on NEW_URL only (refused when its host:port equals OLD_URL's). Reads INFO keyspace first and REFUSES,
#              before touching anything, when a db other than 0, 1, 2 holds keys (exit 4: nobody owns it; a person
#              decides). Then FLUSHDB on the two db numbers that are not OWN_DB, then the check-new output. Exit 0 only
#              when INFO keyspace afterwards shows keys in OWN_DB alone (or nowhere); any other db with keys = exit 5.
# Environment: MODE, OWN_DB (0, 1 or 2), PRODUCT (a label for the log); secrets OLD_URL, NEW_URL (rediss://:<token>@
#   host:port, no db number; gkoi/prod2/valkey url and gkoi/prod2/<product>/valkey url).
# Never prints a URL, a token, a key's value or a key name other than engine:golive:start-mode: numbers and host names
# only. The URLs reach node through its environment, never its argv.
# Exit: 0 ok · 2 bad input · 3 unreachable / auth refused · 4 flush refused: a db outside 0-2 holds keys ·
#   5 a db other than OWN_DB holds keys after the flush ·
#   6 ioredis does not resolve from this image's working directory.
set -eu

die() { c="$1"; shift; printf 'valkey-flush: ERROR: %s\n' "$*" >&2; exit "$c"; }

case "${MODE:-}" in
  check-old | check-new | flush) ;;
  "") die 2 "MODE is not set (check-old | check-new | flush): nothing done" ;;
  *) die 2 "unknown MODE '${MODE}'" ;;
esac
case "${OWN_DB:-}" in 0 | 1 | 2) ;; *) die 2 "OWN_DB must be 0, 1 or 2 (got '${OWN_DB:-}')" ;; esac
command -v node >/dev/null 2>&1 || die 2 "no node in this image"
export MODE OWN_DB

# The JavaScript below uses double quotes only (it sits in a single-quoted shell string).
exec node -e '
const say = (m) => console.log("valkey-flush: " + m);
const die = (c, m) => { console.error("valkey-flush: ERROR: " + m); process.exit(c); };
let Redis;
try { Redis = require("ioredis"); } catch (e) { die(6, "ioredis does not resolve from " + process.cwd() + " (" + e.code + ")"); }
const mode = process.env.MODE, own = Number(process.env.OWN_DB), product = process.env.PRODUCT || "?";
const parse = (name) => {
  const v = process.env[name];
  if (!v) die(2, name + " is empty (its secret)");
  let u;
  try { u = new URL(v); } catch (e) { die(2, name + " is not a URL"); }
  if (u.protocol !== "redis:" && u.protocol !== "rediss:") die(2, name + " is not a redis:// or rediss:// URL");
  if (u.pathname && u.pathname !== "/" && u.pathname !== "") die(2, name + " carries a db number; the task selects db numbers itself");
  return { url: v, host: u.hostname.toLowerCase(), port: u.port || "6379" };
};
const target = mode === "check-old" ? parse("OLD_URL") : parse("NEW_URL");
if (mode === "flush") {
  const old = parse("OLD_URL");
  if (old.host === target.host && old.port === target.port) die(2, "NEW_URL points at the OLD node (" + old.host + "): flush runs on a NEW node only");
}
// INFO keyspace lists every db that holds keys ("db<n>:keys=<k>,expires=..."); an absent db holds none.
const keyspace = async (c) => {
  const out = new Map();
  for (const line of String(await c.info("keyspace")).split(/\r?\n/)) {
    const m = /^db(\d+):keys=(\d+)/.exec(line);
    if (m) out.set(Number(m[1]), Number(m[2]));
  }
  for (const db of [0, 1, 2]) if (!out.has(db)) out.set(db, 0);
  return out;
};
const sizes = async (c) => {
  const ks = await keyspace(c);
  let startMode = null;
  if (own === 0) { await c.select(0); startMode = await c.exists("engine:golive:start-mode"); }
  return { ks, startMode };
};
const unexpected = (s) => [...s.ks].filter(([db, n]) => db > 2 && n > 0).map(([db]) => db);
const show = (side, s) => {
  const dbs = [...s.ks.keys()].sort((a, b) => a - b);
  say(side + " " + target.host + ":" + target.port + " keyspace " + dbs.map((d) => "db" + d + "=" + s.ks.get(d)).join(" ") +
      (own === 0 ? " engine:golive:start-mode exists=" + s.startMode : ""));
  for (const d of unexpected(s)) say("UNEXPECTED db" + d + " holds " + s.ks.get(d) + " keys (no product owns it)");
};
(async () => {
  const c = new Redis(target.url, { lazyConnect: true, connectTimeout: 10000, maxRetriesPerRequest: 1,
                                     retryStrategy: () => null, enableOfflineQueue: false });
  c.on("error", () => {});
  try { await c.connect(); } catch (e) { die(3, "cannot reach / sign in to " + target.host + ":" + target.port + " (" + (e.code || e.name) + ")"); }
  try {
    say("product=" + product + " own db=" + own + " mode=" + mode);
    if (mode !== "flush") {
      show(mode === "check-old" ? "OLD" : "NEW", await sizes(c));
      say("CHECK_OK");
    } else {
      const before = await sizes(c);
      show("NEW before", before);
      const odd = unexpected(before);
      if (odd.length) die(4, "refusing to flush: db " + odd.join(", ") + " hold keys outside 0-2; nothing was flushed");
      for (const db of [0, 1, 2]) {
        if (db === own) continue;
        await c.select(db);
        await c.flushdb();
        say("flushed db" + db);
      }
      const s = await sizes(c);
      show("NEW", s);
      const left = [...s.ks].filter(([db, n]) => db !== own && n > 0).map(([db]) => db);
      if (left.length) die(5, "db " + left.join(", ") + " still hold keys after the flush; only db" + own + " may");
      say("FLUSH_OK own db" + own + " kept (" + s.ks.get(own) + " keys); no other db holds keys");
    }
  } catch (e) {
    die(3, "a command failed on " + target.host + " (" + (e.code || e.name) + ": " + String(e.message || "").slice(0, 200) + ")");
  } finally {
    c.disconnect();
  }
  process.exit(0);
})();
'
