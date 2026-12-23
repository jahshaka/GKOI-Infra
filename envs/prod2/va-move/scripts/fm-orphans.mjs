// fm-orphans: what the file server's hourly sweep WOULD remove from the live bucket, judged by the database named with
// DB_SIDE=old|new (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B11, P6 and S7). It only reads: list calls on the bucket, one READ ONLY
// transaction on the database. The task: envs/prod2/va-move/probes.tf.
//
// The rules are those of filemanager ba5983cb apps/worker/src/fsPrune.ts, in the sweep's order:
//   sweepFsStaging step 1  a version uploading / verifying, unchanged for 48 h, no part uploaded since: ABANDONED (its
//                          encrypted files would go for good)
//   sweepPublic            an asset that should not be public: every copy, whatever its age; a public one: every copy but
//                          the marked version's, older than 10 minutes
//   sweepWeb               a version that is gone, failed, or unfinished for 48 h: its copies older than 10 minutes
//   pruneFsVersions        a version superseded for 7 days, verified for 30 and never released, or found corrupt 7 days
//                          ago; never the current one: PRUNE (taken out of service; its encrypted files stay)
//   sweepFsStaging step 2  a verified / failed version, unchanged for an hour, whose staging was not cleared: SETTLED; an
//                          archived version whose staging was not cleared: ARCHIVED
// The worker takes 200 a run of each; this counts them all. UNFINISHED = every version uploading / verifying, with the
// longest time since a change, and how many of them step 1 would take within the next 48 h if nothing changes.
//
// Two runs agree when their counts and digests are equal: a digest is the sha256 of the sorted names. Exit 0 = counted.
import { createHash } from "node:crypto";

export const RULES = {
  publicPrefix: "public/",
  webPrefix: "web/",
  slugPattern: "[a-z][a-z0-9-]{1,31}",
  graceMs: 10 * 60 * 1000,
  abandonMs: 48 * 3600 * 1000,
  keepPreviousMs: 7 * 24 * 3600 * 1000,
  keepUnreleasedMs: 30 * 24 * 3600 * 1000,
  settledMs: 3600 * 1000,
};
const PUBLIC_KEY_RE = new RegExp(`^public/(${RULES.slugPattern})/([^/]+)/`);
const WEB_KEY_RE = /^web\/([^/]+)\/([^/]+)\/v([1-9][0-9]{0,8})\//;
const id = (...parts) => parts.join("\u0001");
const young = (object, now) => object.at !== undefined && now.getTime() - object.at.getTime() < RULES.graceMs;

/** versions: [{id, state, updatedAt}], lastPart: Map id → Date of the newest uploaded part. */
export function abandonedVersions(versions, lastPart, now) {
  const cutoff = now.getTime() - RULES.abandonMs;
  return staleVersions(versions, now).filter((v) => !((lastPart.get(v.id)?.getTime() ?? 0) > cutoff));
}
const unfinished = (v) => v.state === "uploading" || v.state === "verifying";
export function staleVersions(versions, now) {
  const cutoff = now.getTime() - RULES.abandonMs;
  return versions.filter((v) => unfinished(v) && v.updatedAt.getTime() < cutoff);
}

/** Why pruneFsVersions would take this version now, or null. {state, failure, updatedAt, supersededAt, verifiedAt, current, assetState, archivedFrom} */
export function pruneReason(v, now) {
  const before = (at, ms) => at.getTime() < now.getTime() - ms;
  if (v.current || (v.assetState === "archived" && (v.archivedFrom === "erasing" || v.archivedFrom === "erase_failed"))) return null;
  if (v.state === "failed" && v.failure === "corrupt" && before(v.updatedAt, RULES.keepPreviousMs)) return "corrupt";
  if (v.supersededAt != null) return before(v.supersededAt, RULES.keepPreviousMs) ? "superseded" : null;
  return v.state === "verified" && v.verifiedAt != null && before(v.verifiedAt, RULES.keepUnreleasedMs) ? "unreleased" : null;
}

/** Settled for an hour, staging not cleared. */
export function unclearedVersions(versions, now) {
  const cutoff = now.getTime() - RULES.settledMs;
  return versions.filter((v) => (v.state === "verified" || v.state === "failed") && v.stagingClearedAt === null && v.updatedAt.getTime() < cutoff);
}

/** objects: [{key, at}], assets: [{slug, externalId, clientStatus, publicCapable, public, state, disabled, publicCopyVersion}] */
export function publicOrphans(objects, assets, now) {
  const rows = new Map(assets.map((a) => [id(a.slug, a.externalId), a]));
  return objects.filter((o) => {
    const m = PUBLIC_KEY_RE.exec(o.key);
    if (m === null) return false; // the sweep skips a key it cannot read
    const a = rows.get(id(m[1], m[2]));
    const wanted = a !== undefined && a.clientStatus === "active" && a.publicCapable && a.public && a.state === "available" && !a.disabled;
    if (!wanted) return true;
    if (a.publicCopyVersion !== null && o.key.startsWith(`${RULES.publicPrefix}${m[1]}/${m[2]}/v${a.publicCopyVersion}/`)) return false;
    return !young(o, now);
  });
}

/** versions: [{slug, externalId, version, state, updatedAt}] */
export function webOrphans(objects, versions, now) {
  const cutoff = now.getTime() - RULES.abandonMs;
  const rows = new Map(versions.map((v) => [id(v.slug, v.externalId, v.version), v]));
  return objects.filter((o) => {
    const m = WEB_KEY_RE.exec(o.key);
    const v = m === null ? undefined : rows.get(id(m[1], m[2], Number(m[3])));
    const wanted = v !== undefined && v.state !== "failed" && (v.state === "verified" || v.updatedAt.getTime() >= cutoff);
    return !wanted && !young(o, now);
  });
}

export const digest = (names) => createHash("sha256").update([...names].sort().join("\n")).digest("hex");

const SQL = {
  assets: `SELECT c.slug, a.external_id AS "externalId", c.status AS "clientStatus", t.public_capable AS "publicCapable", a.public, a.state,
      a.disabled, a.public_copy_version AS "publicCopyVersion"
    FROM fs_assets a JOIN fs_clients c ON c.id = a.client_id JOIN fs_file_types t ON t.key = a.file_type`,
  versions: `SELECT v.id, c.slug, a.external_id AS "externalId", v.version, v.state, v.updated_at AS "updatedAt", v.failure,
      v.verified_at AS "verifiedAt", v.superseded_at AS "supersededAt", v.staging_cleared_at AS "stagingClearedAt",
      a.current_version_id IS NOT DISTINCT FROM v.id AS current, a.state AS "assetState", a.archived_from AS "archivedFrom"
    FROM fs_asset_versions v JOIN fs_assets a ON a.id = v.asset_id JOIN fs_clients c ON c.id = a.client_id`,
  archived: `SELECT id FROM fs_archived_versions WHERE staging_cleared_at IS NULL`,
  uploads: `SELECT version_id AS "versionId", staging_key AS "key", upload_id AS "uploadId"
    FROM fs_asset_files WHERE upload_id IS NOT NULL AND version_id = ANY($1::uuid[])`,
};

/** deps: query(sql, params) → rows; list(input) and parts(input) → one page of ListObjectsV2 / ListParts. */
export async function count({ query, list, parts }, now) {
  const objects = async (prefix) => {
    const found = [];
    let token;
    do {
      const page = await list({ Prefix: prefix, ...(token ? { ContinuationToken: token } : {}) });
      for (const o of page.Contents ?? []) if (o.Key?.startsWith(prefix)) found.push({ key: o.Key, at: o.LastModified });
      token = page.IsTruncated ? page.NextContinuationToken : undefined;
    } while (token);
    return found;
  };
  // The bucket first, as the sweep does: a file delivered meanwhile then has its row.
  const publicObjects = await objects(RULES.publicPrefix);
  const webObjects = await objects(RULES.webPrefix);
  const assets = await query(SQL.assets, []);
  const versions = await query(SQL.versions, []);
  const archived = await query(SQL.archived, []);

  const stale = staleVersions(versions, now);
  const lastPart = new Map();
  for (const f of stale.length === 0 ? [] : await query(SQL.uploads, [stale.map((v) => v.id)])) {
    let marker;
    try {
      do {
        const page = await parts({ Key: f.key, UploadId: f.uploadId, ...(marker ? { PartNumberMarker: marker } : {}) });
        for (const p of page.Parts ?? []) {
          if (p.LastModified && p.LastModified > (lastPart.get(f.versionId) ?? 0)) lastPart.set(f.versionId, p.LastModified);
        }
        marker = page.IsTruncated === true && page.NextPartNumberMarker !== undefined ? String(page.NextPartNumberMarker) : undefined;
      } while (marker);
    } catch (err) {
      if (err?.name !== "NoSuchUpload") throw err; // a refused read is not "no activity"
    }
  }
  const abandoned = abandonedVersions(versions, lastPart, now);
  // Step 1 moves the clock of a version that is still receiving parts, before the web sweep looks at it.
  const cutoff = now.getTime() - RULES.abandonMs;
  const clocked = versions.map((v) => (lastPart.get(v.id)?.getTime() > cutoff ? { ...v, updatedAt: lastPart.get(v.id) } : v));
  const name = (v) => `${v.slug}/${v.externalId}/v${v.version}`;
  const open = clocked.filter(unfinished);
  const prune = { superseded: [], unreleased: [], corrupt: [] };
  for (const v of versions) {
    const why = pruneReason(v, now);
    if (why !== null) prune[why].push(name(v));
  }
  return {
    rows: { assets: assets.length, versions: versions.length },
    public: { objects: publicObjects.length, orphans: publicOrphans(publicObjects, assets, now).map((o) => o.key) },
    web: { objects: webObjects.length, orphans: webOrphans(webObjects, clocked, now).map((o) => o.key) },
    abandoned: abandoned.map(name),
    prune,
    uncleared: { settled: unclearedVersions(versions, now).map(name), archived: archived.length },
    unfinished: {
      uploading: open.filter((v) => v.state === "uploading").length,
      verifying: open.filter((v) => v.state === "verifying").length,
      oldestMs: open.reduce((most, v) => Math.max(most, now.getTime() - v.updatedAt.getTime()), 0),
      soon: open.length - abandoned.length,
    },
  };
}

export function lines(side, r) {
  const show = (what, names) => [...names.slice(0, 20).map((n) => `fm-orphans:   ${what} ${n}`), ...(names.length > 20 ? [`fm-orphans:   ${what} … and ${names.length - 20} more`] : [])];
  const pruned = Object.values(r.prune).flat();
  return [
    `fm-orphans: DATABASE ${side} | assets=${r.rows.assets} | versions=${r.rows.versions}`,
    `fm-orphans: PUBLIC objects=${r.public.objects} | would go=${r.public.orphans.length} | digest=${digest(r.public.orphans)}`,
    ...show("public", r.public.orphans),
    `fm-orphans: WEB objects=${r.web.objects} | would go=${r.web.orphans.length} | digest=${digest(r.web.orphans)}`,
    ...show("web", r.web.orphans),
    `fm-orphans: ABANDONED versions=${r.abandoned.length} | digest=${digest(r.abandoned)}`,
    ...show("abandoned", r.abandoned),
    `fm-orphans: UNFINISHED uploading=${r.unfinished.uploading} verifying=${r.unfinished.verifying} | oldest=${(r.unfinished.oldestMs / 3600000).toFixed(1)}h | abandoned within 48h=${r.unfinished.soon}`,
    `fm-orphans: PRUNE versions=${pruned.length} | superseded=${r.prune.superseded.length} unreleased=${r.prune.unreleased.length} corrupt=${r.prune.corrupt.length} | digest=${digest(pruned)}`,
    ...show("prune", pruned),
    `fm-orphans: UNCLEARED staging settled=${r.uncleared.settled.length} archived=${r.uncleared.archived}`,
    `fm-orphans: COUNTED ${side} public=${r.public.orphans.length} web=${r.web.orphans.length} abandoned=${r.abandoned.length}`,
  ];
}

async function main(env) {
  const side = env.DB_SIDE;
  const region = { old: "us-west-2", new: "us-east-1" }[side];
  if (region === undefined) throw new Error("name the database: DB_SIDE=old or DB_SIDE=new");
  const [host, port] = (side === "old" ? env.HOST_OLD : env.HOST_NEW).split(":");
  if (!host.startsWith("gkoi-prod2-pg-fm.") || !host.endsWith(`.${region}.rds.amazonaws.com`)) throw new Error(`the ${side} host is not the file server's database in ${region}`);
  // From the image: the pinned release's own clients and constants.
  const { ListObjectsV2Command, ListPartsCommand, S3Client } = await import("@aws-sdk/client-s3");
  const { createPool, dbConfigFromEnv } = await import("@fm/db");
  const shared = await import("@fm/shared");
  for (const [mine, theirs] of [["publicPrefix", "FS_PUBLIC_PREFIX"], ["webPrefix", "FS_WEB_PREFIX"], ["slugPattern", "FS_CLIENT_SLUG_PATTERN"], ["keepPreviousMs", "FS_KEEP_PREVIOUS_MS"]]) {
    if (RULES[mine] !== shared[theirs]) throw new Error(`the image's ${theirs} is not the one these rules were written for`);
  }
  const s3 = new S3Client({ region: env.S3_REGION, maxAttempts: 2 });
  const pool = createPool({
    ...dbConfigFromEnv({ POSTGRES_HOST: host, POSTGRES_PORT: Number(port), POSTGRES_DB: env.DB_NAME, POSTGRES_USER: env.DB_ROLE, POSTGRES_PASSWORD: env.APP_PASSWORD, PGSSLMODE: env.PGSSLMODE }),
    max: 1,
    connectionTimeoutMillis: 15000,
  });
  const db = await pool.connect();
  try {
    await db.query("BEGIN TRANSACTION READ ONLY");
    const r = await count(
      {
        query: async (sql, params) => (await db.query(sql, params)).rows,
        list: (input) => s3.send(new ListObjectsV2Command({ Bucket: env.S3_BUCKET, ...input })),
        parts: (input) => s3.send(new ListPartsCommand({ Bucket: env.S3_BUCKET, ...input })),
      },
      new Date(),
    );
    await db.query("ROLLBACK");
    for (const l of lines(side, r)) console.log(l);
  } finally {
    db.release();
    await pool.end();
  }
}

// The task runs this text with `node -e` (no script path); a test imports the file.
if (process.argv[1] === undefined) {
  main(process.env).then(
    () => process.exit(0),
    (err) => {
      // An answer of S3: its name and status; the message can name an object.
      const http = err?.$metadata?.httpStatusCode;
      console.log(`fm-orphans: ERROR: ${err?.name ?? "Error"}${http === undefined ? `: ${err?.message ?? err}` : `, HTTP ${http}`}`);
      process.exit(1);
    },
  );
}
