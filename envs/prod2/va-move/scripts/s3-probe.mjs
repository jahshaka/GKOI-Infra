// s3-probe: from the new VPC, list each live bucket and read the start of one object (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B11, P3).
// The task: envs/prod2/va-move/probes.tf. BUCKETS (space separated) and S3_REGION come from it. Read-only.
// Prints counts and sizes, never a key: the name of a recording is private. Exit 0 = every bucket listed and read.
import { GetObjectCommand, ListObjectsV2Command, S3Client } from "@aws-sdk/client-s3";

const region = process.env.S3_REGION ?? "";
const buckets = (process.env.BUCKETS ?? "").split(" ").filter(Boolean);
if (region === "" || buckets.length === 0) {
  console.log("s3-probe: ERROR: S3_REGION and BUCKETS are needed");
  process.exit(2);
}
const s3 = new S3Client({ region, maxAttempts: 2 });
let failed = 0;
for (const Bucket of buckets) {
  const t0 = Date.now();
  try {
    const page = await s3.send(new ListObjectsV2Command({ Bucket, MaxKeys: 100 }));
    const object = (page.Contents ?? []).find((o) => (o.Size ?? 0) > 0);
    if (object === undefined) throw { name: "NothingToRead" };
    const got = await s3.send(new GetObjectCommand({ Bucket, Key: object.Key, Range: "bytes=0-1023" }));
    const bytes = (await got.Body.transformToByteArray()).length;
    if (bytes !== Math.min(1024, object.Size)) throw { name: `ShortRead(${bytes} of ${object.Size})` };
    console.log(`s3-probe: ${Bucket} (${region}): OK: listed ${page.Contents.length}, read ${bytes} bytes, ${Date.now() - t0} ms`);
  } catch (err) {
    failed += 1;
    // Never the message: a refusal names the object.
    console.log(`s3-probe: ${Bucket} (${region}): FAILED: ${err?.name ?? "Error"}, HTTP ${err?.$metadata?.httpStatusCode ?? "-"}`);
  }
}
console.log(failed === 0 ? "s3-probe: S3_PROBE_OK" : `s3-probe: ERROR: ${failed} of ${buckets.length} buckets failed`);
process.exit(failed === 0 ? 0 : 1);
