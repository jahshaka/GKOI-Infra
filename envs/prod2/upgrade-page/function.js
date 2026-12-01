// gkoi-upgrade: the "down for maintenance" switch of www.gkoi.com and labs.gkoi.com (GKOIBuilder_AI
// docs/specs/SPEC-UPGRADE-SPLASH-V1.md). A CloudFront Function, viewer-request, runtime cloudfront-js-2.0, reading the
// KeyValueStore gkoi-upgrade (keys: mode, started_at, message — written by tools/gkoi-upgrade-page).
//
//   mode = "on"  → /api/* and /streaming/* (and a request that asks for JSON, not HTML) get the site's own
//                  maintenance JSON 503 (lib/maintenance.ts's shape + startedAt); everything else gets the page
//                  (page.html, built in here) as a 503. Nothing reaches the origin.
//   anything else (off, a missing key, an unknown value, a store read that fails) → the request passes untouched.
//
// main.tf renders this file: the two placeholders below → the store's id and page.html as a JSON string literal
// (Terraform's replace() swaps EVERY occurrence: the placeholders appear nowhere else in this file).
// tests/function.test.mjs runs this same text (the import line swapped for a fake store). Size limit: 10 KB.
import cf from 'cloudfront';

const kvs = cf.kvs('__KVS_ID__');
const PAGE = "__PAGE_HTML__";
const RETRY_AFTER = 60;
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z$/;

async function read(key) {
  try {
    return await kvs.get(key);
  } catch (e) {
    return null; // a missing key (or a failed read) is "not set"
  }
}

function esc(s) {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

// lib/maintenance.ts: the path decoded once, runs of slashes collapsed, before the prefix check.
function normalise(uri) {
  let p = uri;
  try {
    p = decodeURIComponent(uri);
  } catch (e) {
    // a malformed escape: keep the raw path
  }
  return p.replace(/\/{2,}/g, '/');
}

function under(path, prefix) {
  return path === prefix || path.startsWith(prefix + '/');
}

function wantsJson(request) {
  const path = normalise(request.uri || '/');
  if (under(path, '/api') || under(path, '/streaming')) return true;
  const a = request.headers && request.headers.accept ? request.headers.accept.value.toLowerCase() : '';
  return a.indexOf('application/json') !== -1 && a.indexOf('text/html') === -1;
}

function headers(type) {
  return {
    'content-type': { value: type },
    'retry-after': { value: String(RETRY_AFTER) },
    'cache-control': { value: 'no-store' },
    'x-maintenance': { value: '1' },
  };
}

async function handler(event) {
  const request = event.request;
  if ((await read('mode')) !== 'on') return request;

  const raw = await read('started_at');
  const startedAt = typeof raw === 'string' && ISO.test(raw) ? raw : null;

  if (wantsJson(request)) {
    return {
      statusCode: 503,
      statusDescription: 'Service Unavailable',
      headers: headers('application/json; charset=utf-8'),
      body: { encoding: 'text', data: JSON.stringify({ status: 'maintenance', retryAfter: RETRY_AFTER, startedAt: startedAt }) },
    };
  }

  let html = PAGE;
  if (startedAt) html = html.replace('<main data-started="">', '<main data-started="' + startedAt + '">');
  const message = await read('message');
  if (typeof message === 'string' && message.trim() !== '') {
    html = html.replace('<p id="msg" hidden></p>', '<p id="msg">' + esc(message.trim().slice(0, 200)) + '</p>');
  }
  return {
    statusCode: 503,
    statusDescription: 'Service Unavailable',
    headers: headers('text/html; charset=utf-8'),
    body: { encoding: 'text', data: html },
  };
}
