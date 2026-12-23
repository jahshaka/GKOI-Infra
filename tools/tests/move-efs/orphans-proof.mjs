// Runs inside the file server's worker image (orphans-proof.sh): a database with the image's own migrations, a small
// bucket served by this process, then fm-orphans as ECS runs it, and after it the REAL sweep (sweepFsStaging) on the same
// fixture with a store that records what it is asked to remove, and the REAL prune (pruneFsVersions). Both must name the
// same files and versions. Then s3-probe against the same kind of bucket: a refusal prints no message.
import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { createDb, createPool } from "@fm/db";
import { pruneFsVersions, sweepFsStaging } from "/app/apps/worker/dist/fsPrune.js";

const { DB_HOST, DB_NAME, DB_PASSWORD } = process.env;
const pool = createPool({ host: DB_HOST, port: 5432, database: DB_NAME, user: "postgres", password: DB_PASSWORD, ssl: false, max: 2 });
const dir = "/app/packages/db/migrations";
for (const f of readdirSync(dir).filter((n) => n.endsWith(".sql")).sort()) await pool.query(readFileSync(`${dir}/${f}`, "utf8"));

const HOUR = 3600 * 1000;
const ago = (ms) => new Date(Date.now() - ms);
const sha = "a".repeat(64);
const client = {};
for (const [slug, status] of [["gkoi-live", "active"], ["stopped", "disabled"]]) {
  client[slug] = randomUUID();
  await pool.query("INSERT INTO fs_clients (id, slug, name, status) VALUES ($1, $2, $2, $3)", [client[slug], slug, status]);
}
for (const [key, capable] of [["proof-media", true], ["proof-package", false]]) {
  await pool.query("INSERT INTO fs_file_types (key, chunk_bytes, max_file_bytes, max_files, public_capable) VALUES ($1, 1048576, 1000, 10, $2)", [key, capable]);
}
const asset = async (ext, { slug = "gkoi-live", type = "proof-media", state = "available", pub = true, disabled = false, copy = 1 } = {}) => {
  const aid = randomUUID();
  await pool.query("INSERT INTO fs_assets (id, client_id, external_id, file_type, state, public, disabled, public_copy_version) VALUES ($1,$2,$3,$4,$5,$6,$7,$8)", [aid, client[slug], ext, type, state, pub, disabled, copy]);
  return aid;
};
const version = async (aid, n, state, at, upload) => {
  const vid = randomUUID();
  await pool.query("INSERT INTO fs_asset_versions (id, asset_id, version, sha256, bytes, manifest, content_key_enc, state, updated_at, staging_cleared_at) VALUES ($1,$2,$3,$4,1,'{}','x',$5,$6,now())", [vid, aid, n, sha, state, at]);
  await pool.query("INSERT INTO fs_asset_files (version_id, path, bytes, sha256_plain, chunk_bytes, storage_key, staging_key, upload_id) VALUES ($1,'f',1,$2,1048576,$3,$4,$5)", [vid, sha, `c/${vid}`, `fs-staging/${vid}`, upload ?? null]);
};
const good = await asset("good", { copy: 2 });
await version(good, 1, "verified", ago(900 * HOUR));
await version(good, 2, "verified", ago(900 * HOUR));
await version(good, 3, "failed", ago(900 * HOUR));
await version(good, 4, "verifying", ago(47 * HOUR));
await version(good, 5, "uploading", ago(60 * HOUR), "live-upload"); // a part came in lately
await version(good, 6, "verifying", ago(60 * HOUR), "gone-upload");
await version(good, 7, "uploading", ago(60 * HOUR));
await asset("private", { pub: false });
await asset("withdrawn", { state: "withdrawn" });
await asset("off", { disabled: true });
await asset("package", { type: "proof-package" });
await asset("unmarked", { copy: null });
await asset("good", { slug: "stopped" });

// For the prune and the uncleared staging: one of each reason, the current one, and an erase.
const DAY = 24 * HOUR;
const dates = async (aid, n, state, set) => {
  await version(aid, n, state, ago(900 * DAY));
  const names = Object.keys(set);
  await pool.query(`UPDATE fs_asset_versions SET ${names.map((c, i) => `${c} = $${i + 3}`).join(", ")} WHERE asset_id = $1 AND version = $2`, [aid, n, ...Object.values(set)]);
};
const aged = await asset("aged", { pub: false });
await dates(aged, 1, "verified", { superseded_at: ago(8 * DAY) });
await dates(aged, 2, "verified", { superseded_at: ago(6 * DAY), verified_at: ago(90 * DAY) });
await dates(aged, 3, "verified", { verified_at: ago(31 * DAY) });
await dates(aged, 4, "verified", { verified_at: ago(29 * DAY), staging_cleared_at: null });
await dates(aged, 5, "failed", { failure: "corrupt", updated_at: ago(8 * DAY) });
await dates(aged, 6, "failed", { failure: "corrupt", updated_at: ago(6 * DAY) });
await dates(aged, 7, "verified", { verified_at: ago(90 * DAY) });
await dates(aged, 8, "failed", { failure: "hash_mismatch", staging_cleared_at: null });
await dates(aged, 9, "verified", { updated_at: ago(HOUR / 2), staging_cleared_at: null });
await pool.query("UPDATE fs_assets SET current_version_id = (SELECT id FROM fs_asset_versions WHERE asset_id = $1 AND version = 7) WHERE id = $1", [aged]);
const erasing = await asset("erasing", { pub: false, state: "archived" });
await dates(erasing, 1, "verified", { superseded_at: ago(8 * DAY) });
await pool.query("UPDATE fs_assets SET archived_from = 'erase_failed' WHERE id = $1", [erasing]);
for (const [n, cleared] of [[20, null], [21, null], [22, ago(DAY)]]) {
  await pool.query("INSERT INTO fs_archived_versions (id, asset_id, version, sha256, bytes, manifest, content_key_enc, state, files, archive_reason, staging_cleared_at) VALUES ($1,$2,$3,$4,1,'{}','x','verified','[]','superseded',$5)", [randomUUID(), aged, n, sha, cleared]);
}

const OLD = ago(24 * HOUR), YOUNG = ago(60 * 1000);
const objects = [
  ...["gkoi-live/good/v2/a", "gkoi-live/good/v1/a", "gkoi-live/private/v1/a", "gkoi-live/withdrawn/v1/a", "gkoi-live/off/v1/a", "gkoi-live/package/v1/a",
    "gkoi-live/unmarked/v1/a", "gkoi-live/nobody/v1/a", "stopped/good/v1/a", "NOT-A-SLUG/x/v1/a", "stray"].map((k) => [`public/${k}`, OLD]),
  ...["gkoi-live/good/v3/a", "gkoi-live/private/v1/b", "gkoi-live/unmarked/v1/b"].map((k) => [`public/${k}`, YOUNG]),
  ...[1, 2, 3, 4, 5, 6, 7, 8].map((n) => [`web/gkoi-live/good/v${n}/a`, OLD]),
  ["web/gkoi-live/good/v3/b", YOUNG], ["web/gkoi-live/nobody/v1/a", OLD], ["web/stray", OLD], ["web/stray-young", YOUNG],
].map(([Key, LastModified]) => ({ Key, LastModified }));

// The bucket over HTTP, two keys a page: ListObjectsV2 and ListParts only; anything else is a failure of the proof.
const refused = [];
const server = createServer((req, res) => {
  const u = new URL(req.url, "http://s3");
  const reply = (code, body) => { res.writeHead(code, { "content-type": "application/xml" }); res.end(`<?xml version="1.0" encoding="UTF-8"?>${body}`); };
  const bucket = u.pathname.split("/")[1];
  const denied = () => reply(403, "<Error><Code>AccessDenied</Code><Message>not authorized to perform s3:GetObject on arn:aws:s3:::b/private-recording</Message></Error>");
  if (req.method === "GET" && bucket !== "files") { // s3-probe's buckets
    if (bucket === "denied-list") return denied();
    if (u.searchParams.get("list-type") === "2") {
      return reply(200, `<ListBucketResult>${bucket === "empty" ? "" : "<Contents><Key>private-recording</Key><Size>5000</Size></Contents>"}</ListBucketResult>`);
    }
    if (bucket === "denied") return denied();
    const bytes = Buffer.alloc(bucket === "short" ? 10 : 1024);
    res.writeHead(206, { "content-length": bytes.length });
    return res.end(bytes);
  }
  if (req.method === "GET" && u.searchParams.get("list-type") === "2") {
    const all = objects.filter((o) => o.Key.startsWith(u.searchParams.get("prefix")));
    const from = Number(u.searchParams.get("continuation-token") ?? 0);
    const more = from + 2 < all.length;
    return reply(200, `<ListBucketResult><IsTruncated>${more}</IsTruncated>${more ? `<NextContinuationToken>${from + 2}</NextContinuationToken>` : ""}${all.slice(from, from + 2).map((o) => `<Contents><Key>${o.Key}</Key><LastModified>${o.LastModified.toISOString()}</LastModified><Size>1</Size></Contents>`).join("")}</ListBucketResult>`);
  }
  if (req.method === "GET" && u.searchParams.has("uploadId")) {
    if (u.searchParams.get("uploadId") === "live-upload") return reply(200, `<ListPartsResult><IsTruncated>false</IsTruncated><Part><PartNumber>1</PartNumber><LastModified>${ago(HOUR).toISOString()}</LastModified><Size>1</Size></Part></ListPartsResult>`);
    return reply(404, "<Error><Code>NoSuchUpload</Code><Message>gone</Message></Error>");
  }
  refused.push(`${req.method} ${req.url}`);
  return reply(403, "<Error><Code>AccessDenied</Code></Error>");
});
await new Promise((r) => server.listen(9000, "127.0.0.1", r));

const task = (env, script = "fm-orphans.mjs") => new Promise((resolve) => {
  const p = spawn("node", ["--input-type=module", "-e", readFileSync(`/scripts/${script}`, "utf8")], {
    cwd: "/app",
    env: { PATH: process.env.PATH, AWS_ENDPOINT_URL_S3: "http://127.0.0.1:9000", AWS_ACCESS_KEY_ID: "x", AWS_SECRET_ACCESS_KEY: "x", S3_BUCKET: "files", S3_REGION: "us-west-2",
      DB_NAME, DB_ROLE: "postgres", APP_PASSWORD: DB_PASSWORD, HOST_OLD: `${DB_HOST}:5432`, HOST_NEW: `${DB_HOST}:5432`, PGSSLMODE: "disable", ...env },
  });
  let out = "";
  p.stdout.on("data", (d) => { out += d; });
  p.stderr.on("data", (d) => { out += d; });
  p.on("close", (code) => resolve({ code, out }));
});
const state = async () => JSON.stringify((await pool.query("SELECT id, state, updated_at, public_copy_version::text AS x FROM fs_assets UNION ALL SELECT id, state, updated_at, failure FROM fs_asset_versions ORDER BY 1")).rows);

for (const env of [{}, { DB_SIDE: "both" }]) {
  const r = await task(env);
  assert.equal(r.code, 1, r.out);
  assert.match(r.out, /name the database/);
}
const wrong = await task({ DB_SIDE: "new" });
assert.equal(wrong.code, 1);
assert.match(wrong.out, /not the file server's database in us-east-1/);
console.log("ok   refuses without a named database, and a host of the other side");

const before = await state();
const r = await task({ DB_SIDE: "old" });
console.log(r.out.trimEnd());
assert.equal(r.code, 0);
assert.deepEqual(refused, []);
assert.equal(await state(), before);
console.log("ok   fm-orphans changed no row and asked the bucket for nothing but lists");
const named = (what) => [...r.out.matchAll(new RegExp(`^fm-orphans:   ${what} (.+)$`, "gm"))].map((m) => m[1]).sort();

const gone = [];
const failed = [];
const s3 = {
  send: async (cmd) => {
    const i = cmd.input;
    switch (cmd.constructor.name) {
      case "ListObjectsV2Command": return { Contents: objects.filter((o) => o.Key.startsWith(i.Prefix)), IsTruncated: false };
      case "ListPartsCommand":
        if (i.UploadId === "live-upload") return { Parts: [{ LastModified: ago(HOUR) }], IsTruncated: false };
        throw Object.assign(new Error("gone"), { name: "NoSuchUpload" });
      case "DeleteObjectCommand": gone.push(i.Key); return {};
      default: return {};
    }
  },
};
const log = (_level, msg, x) => { if (msg === "fs version abandoned") failed.push(`${x.client}/${x.externalId}/v${x.version}`); };
const swept = await sweepFsStaging({ db: createDb(pool), s3, bucket: "files", vault: { open: () => "" }, log });
assert.deepEqual(named("public"), gone.filter((k) => k.startsWith("public/")).sort());
assert.deepEqual(named("web"), gone.filter((k) => k.startsWith("web/")).sort());
assert.deepEqual(named("abandoned"), failed.sort());
const total = `fm-orphans: COUNTED old public=${swept.publicRemoved} web=${swept.webRemoved} abandoned=${swept.abandoned}`;
assert.ok(r.out.includes(total), total);
assert.ok(swept.publicRemoved > 0 && swept.webRemoved > 0 && swept.abandoned > 0);
console.log(`ok   the file server's own sweep did exactly that: public ${swept.publicRemoved}, web ${swept.webRemoved}, abandoned ${swept.abandoned}`);
assert.match(r.out, new RegExp(`UNCLEARED staging settled=${swept.cleared} archived=${swept.archivedStagingCleared}$`, "m"));
assert.deepEqual([swept.cleared, swept.archivedStagingCleared], [2, 2]);
const pruned = [];
const pruneLog = (_level, msg, x) => { if (msg.startsWith("fs version archived")) pruned.push([`${x.client}/${x.externalId}/v${x.version}`, x.reason]); };
await pruneFsVersions({ db: createDb(pool), s3, bucket: "files", vault: { open: () => "" }, log: pruneLog });
assert.deepEqual(named("prune"), pruned.map(([v]) => v).sort());
const by = (why) => pruned.filter(([, w]) => w === why).length;
assert.deepEqual([by("superseded"), by("unreleased"), by("corrupt")], [1, 1, 1]);
assert.match(r.out, /PRUNE versions=3 \| superseded=1 unreleased=1 corrupt=1 /);
assert.match(r.out, /UNFINISHED uploading=2 verifying=2 \| oldest=60\.0h \| abandoned within 48h=2$/m);
console.log(`ok   and its own prune took exactly the ${pruned.length} versions named; uncleared staging ${swept.cleared} + ${swept.archivedStagingCleared}`);

const probe = (BUCKETS) => task({ BUCKETS }, "s3-probe.mjs");
const fine = await probe("one two");
assert.equal(fine.code, 0, fine.out);
assert.match(fine.out, /S3_PROBE_OK/);
assert.ok(!fine.out.includes("private-recording"), fine.out);
for (const [bucket, want] of [["denied", "AccessDenied, HTTP 403"], ["short", "ShortRead(10 of 5000), HTTP -"], ["empty", "NothingToRead, HTTP -"]]) {
  const bad = await probe(`one ${bucket}`);
  assert.equal(bad.code, 1, bad.out);
  assert.ok(bad.out.includes(`s3-probe: ${bucket} (us-west-2): FAILED: ${want}\n`), bad.out);
  assert.ok(!/private-recording|arn:/.test(bad.out), bad.out);
}
const refusedList = await task({ DB_SIDE: "old", S3_BUCKET: "denied-list" });
assert.equal(refusedList.code, 1);
assert.match(refusedList.out, /^fm-orphans: ERROR: AccessDenied, HTTP 403$/m);
assert.ok(!refusedList.out.includes("arn:"), refusedList.out);
console.log("ok   s3-probe and fm-orphans print a refusal's name and status, never its message or a key");
server.close();
await pool.end();
console.log("PROOF_OK");
