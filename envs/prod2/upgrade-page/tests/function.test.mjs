// Unit tests of the gkoi-upgrade CloudFront Function (function.js + page.html), rendered the way main.tf renders it
// and run against a fake KeyValueStore. No AWS call. From the repo root:
//   docker run --rm --cpuset-cpus=2-31 -v "$PWD":/w:ro -w /w/envs/prod2/upgrade-page node:22-alpine \
//     node --test tests/function.test.mjs
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';

const dir = new URL('..', import.meta.url);
const PAGE = readFileSync(new URL('page.html', dir), 'utf8');
const SOURCE = readFileSync(new URL('function.js', dir), 'utf8');
const KVS_ID = '0a1b2c3d-0000-4000-8000-000000000001';

// main.tf (replace() swaps every occurrence): replace(replace(code, "__KVS_ID__", id), "\"__PAGE_HTML__\"", jsonencode(page))
// jsonencode also writes <, >, & as \u003c, \u003e, \u0026 (Go's HTML-safe JSON) — the same here, so the size is TF's.
const tfJson = (s) => JSON.stringify(s).replace(/</g, '\\u003c').replace(/>/g, '\\u003e').replace(/&/g, '\\u0026');
const RENDERED = SOURCE.replaceAll('__KVS_ID__', KVS_ID).replaceAll('"__PAGE_HTML__"', tfJson(PAGE));
const IMPORT = "import cf from 'cloudfront';";

// A handler bound to a fake store: `store` maps key → value; a missing key throws, as cf.kvs().get does.
function load(store, { failAll = false } = {}) {
  const seen = [];
  const cf = {
    kvs(id) {
      seen.push(id);
      return {
        async get(key) {
          if (failAll) throw new Error('KVS unavailable');
          if (!Object.hasOwn(store, key)) throw new Error(`Key ${key} not found`);
          return store[key];
        },
      };
    },
  };
  assert.ok(RENDERED.includes(IMPORT), 'function.js imports cloudfront');
  const handler = new Function('cf', `${RENDERED.replace(IMPORT, '')}\nreturn handler;`)(cf);
  return { handler, seen };
}

function req(uri, accept) {
  const headers = { host: { value: 'www.gkoi.com' } };
  if (accept) headers.accept = { value: accept };
  return { method: 'GET', uri, querystring: {}, headers, cookies: {} };
}

const ON = { mode: 'on', started_at: '2026-12-01T03:00:00Z' };

test('the rendered function fits CloudFront (10 KB) and names the store', () => {
  assert.ok(Buffer.byteLength(RENDERED) <= 10240, `rendered size ${Buffer.byteLength(RENDERED)}`);
  assert.ok(!RENDERED.includes('__PAGE_HTML__') && !RENDERED.includes('__KVS_ID__'));
  const { seen } = load({});
  assert.deepEqual(seen, [KVS_ID]);
});

test('mode=off passes the request through untouched', async () => {
  const { handler } = load({ mode: 'off', started_at: ON.started_at });
  const r = req('/live');
  assert.equal(await handler({ request: r }), r);
});

test('an unknown mode, a missing key or a failing store = off', async () => {
  for (const mode of ['ON', 'yes', '', ' on', 'true']) {
    const r = req('/');
    assert.equal(await load({ mode }).handler({ request: r }), r, `mode ${JSON.stringify(mode)}`);
  }
  const r1 = req('/');
  assert.equal(await load({}).handler({ request: r1 }), r1, 'no mode key');
  const r2 = req('/api/v1/x');
  assert.equal(await load(ON, { failAll: true }).handler({ request: r2 }), r2, 'store read fails');
});

test('mode=on: a page request gets the page as a 503, with the start time', async () => {
  const res = await load(ON).handler({ request: req('/en/live', 'text/html,application/xhtml+xml,*/*;q=0.8') });
  assert.equal(res.statusCode, 503);
  assert.equal(res.headers['content-type'].value, 'text/html; charset=utf-8');
  assert.equal(res.headers['retry-after'].value, '60');
  assert.equal(res.headers['cache-control'].value, 'no-store');
  assert.equal(res.headers['x-maintenance'].value, '1');
  assert.equal(res.body.encoding, 'text');
  const html = res.body.data;
  assert.match(html, /<h1>GKOI<\/h1>/);
  assert.match(html, /Down for maintenance &mdash; check back soon/);
  assert.ok(html.includes('<main data-started="2026-12-01T03:00:00Z">'));
  assert.ok(html.includes('<p id="msg" hidden></p>'), 'no message → the line stays hidden');
  assert.ok(!/(src|href)=|url\(|@import/i.test(html), 'no external request of any kind');
});

test('mode=on: /api/* gets the 503 JSON the apps already handle', async () => {
  const { handler } = load(ON);
  for (const uri of ['/api/v1/app/sync/keys', '/api', '/streaming/live/x', '/%61pi/v1/x', '//api//v1', '/API-not']) {
    const res = await handler({ request: req(uri) });
    assert.equal(res.statusCode, 503, uri);
    if (uri === '/API-not') {
      assert.equal(res.headers['content-type'].value, 'text/html; charset=utf-8', uri);
      continue;
    }
    assert.equal(res.headers['content-type'].value, 'application/json; charset=utf-8', uri);
    assert.equal(res.headers['retry-after'].value, '60', uri);
    assert.equal(res.body.data, '{"status":"maintenance","retryAfter":60,"startedAt":"2026-12-01T03:00:00Z"}', uri);
  }
  for (const uri of ['/apiary', '/streamingx', '/']) {
    const res = await handler({ request: req(uri) });
    assert.equal(res.headers['content-type'].value, 'text/html; charset=utf-8', uri);
  }
});

test('mode=on: a JSON-only Accept gets JSON, a browser Accept gets the page (lib/maintenance.ts rule)', async () => {
  const { handler } = load(ON);
  const j = await handler({ request: req('/u/someone', 'application/json') });
  assert.equal(j.headers['content-type'].value, 'application/json; charset=utf-8');
  const h = await handler({ request: req('/u/someone', 'text/html, application/json') });
  assert.equal(h.headers['content-type'].value, 'text/html; charset=utf-8');
});

test('startedAt: only an ISO UTC time is used; anything else = null and no clock', async () => {
  for (const bad of ['yesterday', '2026-12-01 03:00:00', '2026-12-01T03:00:00+01:00', '"><script>', undefined]) {
    const store = { mode: 'on' };
    if (bad !== undefined) store.started_at = bad;
    const { handler } = load(store);
    const api = await handler({ request: req('/api/x') });
    assert.equal(JSON.parse(api.body.data).startedAt, null, String(bad));
    const page = await handler({ request: req('/') });
    assert.ok(page.body.data.includes('<main data-started="">'), String(bad));
  }
  const ms = load({ mode: 'on', started_at: '2026-12-01T03:00:00.123Z' });
  assert.equal(JSON.parse((await ms.handler({ request: req('/api/x') })).body.data).startedAt, '2026-12-01T03:00:00.123Z');
});

test('the optional message is shown, escaped, at most 200 characters', async () => {
  const { handler } = load({ ...ON, message: '  New <b>avatars</b> & "faster" streaming  ' });
  const html = (await handler({ request: req('/') })).body.data;
  assert.ok(html.includes('<p id="msg">New &lt;b&gt;avatars&lt;/b&gt; &amp; &quot;faster&quot; streaming</p>'));
  const long = (await load({ ...ON, message: 'x'.repeat(500) }).handler({ request: req('/') })).body.data;
  assert.ok(long.includes(`<p id="msg">${'x'.repeat(200)}</p>`));
  const blank = (await load({ ...ON, message: '   ' }).handler({ request: req('/') })).body.data;
  assert.ok(blank.includes('<p id="msg" hidden></p>'));
});

// The page's own script: the clock counts UP from data-started; with none it stays hidden.
function runPageScript(html, nowMs) {
  const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
  const started = html.match(/<main data-started="([^"]*)">/)[1];
  const clock = { hidden: true, textContent: '' };
  let interval = null;
  const ctx = {
    document: {
      querySelector: () => ({ getAttribute: () => started }),
      getElementById: (id) => (id === 'clock' ? clock : null),
    },
    Date: { parse: Date.parse, now: () => nowMs },
    Math,
    isNaN,
    setInterval: (fn, ms) => {
      interval = ms;
    },
  };
  vm.runInNewContext(script, ctx);
  return { clock, interval };
}

test('the page clock counts up (h:mm:ss) and is hidden without a start', async () => {
  const html = (await load(ON).handler({ request: req('/') })).body.data;
  const t0 = Date.parse(ON.started_at);
  const a = runPageScript(html, t0 + (42 * 60 + 17) * 1000);
  assert.equal(a.clock.hidden, false);
  assert.equal(a.clock.textContent, 'Down for 0:42:17');
  assert.equal(a.interval, 1000);
  assert.equal(runPageScript(html, t0 + (26 * 3600 + 5) * 1000).clock.textContent, 'Down for 26:00:05');
  assert.equal(runPageScript(html, t0 - 5000).clock.textContent, 'Down for 0:00:00', 'a clock behind never counts down');
  const none = runPageScript(PAGE, t0);
  assert.equal(none.clock.hidden, true);
  assert.equal(none.interval, null);
});
