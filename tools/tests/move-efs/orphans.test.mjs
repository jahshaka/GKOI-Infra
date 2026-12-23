// The row rules of envs/prod2/va-move/scripts/fm-orphans.mjs on a small fixture. Run by run.sh in a Node container with the
// scripts at /scripts. orphans-proof.sh compares them with the file server's own sweep.
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { test } from "node:test";
import * as orphans from "/scripts/fm-orphans.mjs";

const { abandonedVersions, count, lines, publicOrphans, webOrphans } = orphans;

const now = new Date("2026-12-23T12:00:00Z");
const ago = (minutes) => new Date(now.getTime() - minutes * 60000);
const HOUR = 60;
const old = ago(24 * HOUR);
const asset = (externalId, over = {}) => ({ slug: "gkoi-live", externalId, clientStatus: "active", publicCapable: true, public: true, state: "available", disabled: false, publicCopyVersion: 2, ...over });
const version = (externalId, n, state, updatedAt = old) => ({ id: `${externalId}-${n}`, slug: "gkoi-live", externalId, version: n, state, updatedAt });
const keys = (objects) => objects.map((o) => o.key);

test("public: the marked version's copy stays, another version's goes after ten minutes", () => {
  const objects = [
    { key: "public/gkoi-live/a/v2/x.png", at: old },
    { key: "public/gkoi-live/a/v1/x.png", at: old },
    { key: "public/gkoi-live/a/v3/x.png", at: ago(9) },
    { key: "public/gkoi-live/a/v20/x.png", at: old },
  ];
  assert.deepEqual(keys(publicOrphans(objects, [asset("a")], now)), ["public/gkoi-live/a/v1/x.png", "public/gkoi-live/a/v20/x.png"]);
});

test("public: every reason an asset should not be public takes all its copies, young ones too", () => {
  const objects = [{ key: "public/gkoi-live/a/v2/x.png", at: ago(1) }];
  for (const over of [{ clientStatus: "disabled" }, { publicCapable: false }, { public: false }, { state: "withdrawn" }, { disabled: true }]) {
    assert.equal(publicOrphans(objects, [asset("a", over)], now).length, 1, JSON.stringify(over));
  }
  assert.equal(publicOrphans(objects, [], now).length, 1, "no row");
  assert.equal(publicOrphans(objects, [asset("a", { slug: "war-room" })], now).length, 1, "another client's row");
  assert.equal(publicOrphans(objects, [asset("a", { publicCopyVersion: null })], now).length, 0, "no marker yet, young");
});

test("public: a key the sweep cannot read is skipped", () => {
  assert.equal(publicOrphans([{ key: "public/README", at: old }, { key: "public/UPPER/a/v1/x", at: old }], [], now).length, 0);
});

test("web: a verified version stays; a missing or failed one goes after ten minutes", () => {
  const versions = [version("a", 1, "verified"), version("a", 2, "failed")];
  const objects = [
    { key: "web/gkoi-live/a/v1/f.pak", at: old },
    { key: "web/gkoi-live/a/v2/f.pak", at: old },
    { key: "web/gkoi-live/a/v2/g.pak", at: ago(9) },
    { key: "web/gkoi-live/a/v3/f.pak", at: old },
    { key: "web/stray", at: old },
    { key: "web/stray-young", at: ago(9) },
  ];
  assert.deepEqual(keys(webOrphans(objects, versions, now)), ["web/gkoi-live/a/v2/f.pak", "web/gkoi-live/a/v3/f.pak", "web/stray"]);
});

test("web: an unfinished version keeps its copies for 48 hours", () => {
  const objects = [{ key: "web/gkoi-live/a/v1/f.pak", at: old }];
  assert.equal(webOrphans(objects, [version("a", 1, "verifying", ago(48 * HOUR))], now).length, 0);
  assert.equal(webOrphans(objects, [version("a", 1, "verifying", ago(48 * HOUR + 1))], now).length, 1);
});

test("abandoned: unfinished, 48 hours without a change or an uploaded part", () => {
  const versions = [
    version("a", 1, "uploading", ago(49 * HOUR)),
    version("b", 1, "verifying", ago(49 * HOUR)),
    version("c", 1, "uploading", ago(47 * HOUR)),
    version("d", 1, "verified", ago(900 * HOUR)),
    version("e", 1, "failed", ago(900 * HOUR)),
  ];
  const lastPart = new Map([["b-1", ago(1 * HOUR)]]);
  assert.deepEqual(abandonedVersions(versions, lastPart, now).map((v) => v.id), ["a-1"]);
});

const DAY = 24 * HOUR;
test("prune: 7 days superseded or corrupt, 30 days verified and never released; never the current version or an erase", () => {
  const why = (state, over) => orphans.pruneReason({ ...version("a", 1, state, ago(900 * DAY)), failure: null, verifiedAt: null, supersededAt: null, current: false, assetState: "available", archivedFrom: null, ...over }, now);
  assert.equal(why("verified", { supersededAt: ago(7 * DAY + 1) }), "superseded");
  assert.equal(why("verified", { supersededAt: ago(7 * DAY), verifiedAt: ago(900 * DAY) }), null);
  assert.equal(why("verified", { verifiedAt: ago(30 * DAY + 1) }), "unreleased");
  assert.equal(why("verified", { verifiedAt: ago(30 * DAY) }), null);
  assert.equal(why("verified", {}), null);
  assert.equal(why("failed", { failure: "corrupt", updatedAt: ago(7 * DAY + 1) }), "corrupt");
  assert.equal(why("failed", { failure: "corrupt", updatedAt: ago(7 * DAY) }), null);
  assert.equal(why("failed", { failure: "abandoned" }), null);
  const due = { supersededAt: ago(8 * DAY) };
  assert.equal(why("verified", { ...due, current: true }), null);
  for (const archivedFrom of ["erasing", "erase_failed"]) assert.equal(why("verified", { ...due, assetState: "archived", archivedFrom }), null);
  assert.equal(why("verified", { ...due, assetState: "archived", archivedFrom: "available" }), "superseded");
});

test("uncleared: settled for more than an hour", () => {
  const v = (state, minutes, stagingClearedAt = null) => ({ ...version("a", 1, state, ago(minutes)), stagingClearedAt });
  const n = (...versions) => orphans.unclearedVersions(versions, now).length;
  assert.deepEqual([n(v("verified", 61)), n(v("failed", 61)), n(v("verified", 60)), n(v("verified", 61, old)), n(v("uploading", 61))], [1, 1, 0, 0, 0]);
});

const db = (assets, versions, uploads = [], archived = []) => async (sql) => (sql.includes("fs_archived_versions") ? archived : sql.includes("fs_asset_files") ? uploads : sql.includes("fs_asset_versions") ? versions : assets);

test("count: every page is listed; an empty database makes every copy an orphan", async () => {
  const pages = { "public/": [["public/gkoi-live/a/v2/x"], ["public/gkoi-live/b/v1/x"]], "web/": [["web/gkoi-live/a/v1/f"]] };
  const list = async ({ Prefix, ContinuationToken }) => {
    const i = Number(ContinuationToken ?? 0);
    return { Contents: pages[Prefix][i].map((Key) => ({ Key, LastModified: old })), IsTruncated: i + 1 < pages[Prefix].length, NextContinuationToken: String(i + 1) };
  };
  const r = await count({ query: db([], []), list }, now);
  assert.deepEqual([r.public.objects, r.public.orphans.length, r.web.objects, r.web.orphans.length], [2, 2, 1, 1]);
  assert.equal(lines("new", r).at(-1), "fm-orphans: COUNTED new public=2 web=1 abandoned=0");
});

test("count: a part uploaded lately keeps a version and its web copies; an upload that is gone does not; a refusal stops", async () => {
  const versions = [version("a", 1, "uploading", ago(60 * HOUR))];
  const list = async ({ Prefix }) => ({ Contents: Prefix === "web/" ? [{ Key: "web/gkoi-live/a/v1/f", LastModified: old }] : [] });
  const query = db([], versions, [{ versionId: "a-1", key: "k", uploadId: "u" }]);
  const live = await count({ query, list, parts: async () => ({ Parts: [{ LastModified: ago(5) }] }) }, now);
  assert.deepEqual([live.abandoned.length, live.web.orphans.length], [0, 0]);
  const fail = (name) => async () => { throw Object.assign(new Error(name), { name }); };
  const gone = await count({ query, list, parts: fail("NoSuchUpload") }, now);
  assert.deepEqual([gone.abandoned, gone.web.orphans.length], [["gkoi-live/a/v1"], 1]);
  await assert.rejects(count({ query, list, parts: fail("AccessDenied") }, now), /AccessDenied/);
});

test("lines: unfinished versions with their ages, what the prune takes, the uncleared staging", async () => {
  const versions = [
    version("a", 1, "uploading", ago(60 * HOUR)),
    version("a", 2, "verifying", ago(47 * HOUR)),
    version("a", 3, "uploading", ago(1 * HOUR)),
    { ...version("b", 1, "verified"), supersededAt: ago(8 * DAY), stagingClearedAt: null },
  ];
  const out = lines("old", await count({ query: db([], versions, [], [{ id: "x" }, { id: "y" }]), list: async () => ({}) }, now)).join("\n");
  assert.match(out, /UNFINISHED uploading=2 verifying=1 \| oldest=60\.0h \| abandoned within 48h=2$/m);
  assert.match(out, /PRUNE versions=1 \| superseded=1 unreleased=0 corrupt=0 \| digest=[0-9a-f]{64}$/m);
  assert.match(out, /^fm-orphans:   prune gkoi-live\/b\/v1$/m);
  assert.match(out, /UNCLEARED staging settled=1 archived=2$/m);
});

test("digest: sha256 of the sorted names, whatever order the lists come in; another name, another digest", async () => {
  const names = ["public/gkoi-live/b/v1/x", "public/gkoi-live/a/v1/x", "public/gkoi-live/a/v10/x"];
  const run = async (keys) => {
    const list = async ({ Prefix }) => ({ Contents: keys.map((k) => k.replace("public/", Prefix)).map((Key) => ({ Key, LastModified: old })) });
    const versions = keys.map((k) => version(k.split("/")[2], Number(k.split("/")[3].slice(1)), "uploading", ago(60 * HOUR)));
    const out = lines("old", await count({ query: db([], versions), list }, now)).join("\n");
    return Object.fromEntries(["PUBLIC", "WEB", "ABANDONED"].map((w) => [w, new RegExp(`${w} .*digest=([0-9a-f]+)$`, "m").exec(out)[1]]));
  };
  const one = await run(names);
  assert.equal(one.PUBLIC, createHash("sha256").update([names[2], names[1], names[0]].sort().join("\n")).digest("hex"));
  const two = await run([...names].reverse());
  assert.deepEqual(two, one);
  const other = await run([names[0], names[1], "public/gkoi-live/c/v10/x"]);
  for (const w of ["PUBLIC", "WEB", "ABANDONED"]) assert.notEqual(other[w], one[w]);
});
