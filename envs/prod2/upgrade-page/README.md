# `envs/prod2/upgrade-page` — the "down for maintenance" page of www.gkoi.com + labs.gkoi.com

GKOIBuilder_AI `docs/specs/SPEC-UPGRADE-SPLASH-V1.md` and the operator's answers (2026-11-30): no bypass link; both
hosts; a counter that counts UP only; ONE self-contained English HTML page (CSS + text, no images, no external
request) — a centred dialog "GKOI" / "Down for maintenance — check back soon" + the counter; and a 5xx safety net.
(The spec's §7, Labs / game A/B, is a separate piece of work.)

During a stop the site is parked, so the page must come from CloudFront itself:

```
 visitor ──▶ CloudFront www / labs ──(viewer-request: Function gkoi-upgrade, reads KeyValueStore gkoi-upgrade)
               mode=on : /api/*, /streaming/*, JSON-only Accept → 503 {"status":"maintenance","retryAfter":60,"startedAt":…}
                         anything else                        → 503 the page (page.html, built into the function)
               mode=off: (or a missing / unknown value, or a failed store read) → the origin, as today
               origin answers 502 / 504 (/ 503 — see "The 503 question") → custom error response → /_upgrade/index.html
                                                                            from the private bucket (OAC)
```

## What the stack creates (nothing a visitor sees until the morning step)

| Piece | What |
|---|---|
| KeyValueStore `gkoi-upgrade` | the switch: `mode` (`on` \| `off`, seeded `off`; Terraform never puts the value back — `ignore_changes`), `started_at` (ISO UTC), `message` (optional, ≤ 200 chars). Written by `tools/gkoi-upgrade-page` only. |
| Function `gkoi-upgrade` | viewer-request, `cloudfront-js-2.0`, published (LIVE). Code = `function.js` with the store's id and `page.html` put in (`main.tf` locals; a precondition keeps it ≤ 10 KB). Answers exactly like the site's own maintenance switch (`aisolver-www apps/server/src/lib/maintenance.ts`): `Retry-After: 60`, `Cache-Control: no-store`, `X-Maintenance: 1`; the JSON for `/api`, `/streaming` (path decoded once, slashes collapsed) or an `Accept` naming `application/json` and not `text/html`; + `startedAt`. A function's own 503 is never replaced by a custom error page (CloudFront: "If your CloudFront Function is configured to return an HTTP error of 400 or above, your viewer will not see a custom error page that you have specified for the same status code"). |
| Bucket `gkoi-prod2-upgrade-page` | private (all four public-access blocks, owner-enforced, SSE-S3, TLS-only), ONE object `_upgrade/index.html` = `page.html` as it is in the repo (no start time → the clock stays hidden; `max-age=300`). Readable by `cloudfront.amazonaws.com` only for the two distributions' ARNs, through the OAC `gkoi-upgrade-page`. |

### Why a bucket (the safety net)

A custom error response does not build a page: CloudFront FETCHES `ResponsePagePath` through the cache behaviour that
matches it, from that behaviour's ORIGIN. A CloudFront Function cannot be that origin, and viewer functions do not run
on that fetch (they run on viewer requests; viewer-response functions are not even invoked when the origin answered
≥ 400). The site's own origin is the thing that is down. So the error page needs an origin that stays up without the
site: the cheapest one CloudFront allows is an S3 object read through an origin access control (AWS's own
recommendation for custom error pages). One 2 KB object, a few cents a year. The `mode=on` path needs no bucket.

## Apply order

1. `tools/gkoi-infra-run upgrade-page plan` → read it: **10 to create, 0 to update, 0 to replace, 0 to delete** (the
   KeyValueStore + its `mode` key, the Function, the OAC, the bucket + its public-access block / ownership / encryption
   / policy, the object), nothing else.
2. `tools/gkoi-infra-run upgrade-page apply`. Nothing changes for any visitor (no distribution uses the function yet).
3. Operator: attach `iam/gkoi-orchestrator-upgrade-page.json` to `gkoi-orchestrator` (iam/README.md);
   `tools/gkoi-upgrade-page status` → `mode: off`.
4. The morning step below (A, then — after the operator's choice — B).
5. Rehearsal (spec §5), site UP, a minute, outside a release: `tools/gkoi-upgrade-page on --message "Test"` →
   `curl -sI https://www.gkoi.com/` (503, `x-maintenance: 1`), `curl -s https://www.gkoi.com/api/v1/app/sync/keys`
   (the JSON), the page in a browser (clock running), `https://labs.gkoi.com/` (the page) → `tools/gkoi-upgrade-page off`
   → the real site within seconds.

## The morning step (the hand-managed distributions — www `E32GUUVFJFZWS7`, labs `E28154TBILFIGK`)

They are NOT in Terraform (edge-alb README, "The site-origin lock"); these are AWS CLI edits that send every other field
back exactly as read, with `If-Match` = the ETag just read (a concurrent change — e.g. `tools/gkoi-origin-header` —
makes the update fail instead of being overwritten). Read on 2026-12-01: neither distribution has any function or
Lambda@Edge association and neither has custom error responses; behaviours: www = default + `/assets/*`, `/content/*`,
`/favicon*`, `/apple-touch-icon*`; labs = default + `*.html`. Run from an empty directory (`gkoi-aws` mounts only the
current directory); keep the `*.before.json` files until the step is verified.

```bash
cd "$(mktemp -d)"
FN_ARN=$(gkoi-aws cloudfront describe-function --name gkoi-upgrade --stage LIVE \
  --query FunctionSummary.FunctionMetadata.FunctionARN --output text)
echo "$FN_ARN"     # arn:aws:cloudfront::127214190346:function/gkoi-upgrade
```

### A — attach the function (viewer-request) to the default and EVERY behaviour

Harmless while the switch is `off` (the function passes every request through; ~1 µs of edge compute per request,
CloudFront Functions pricing: $0.10 per million).

```bash
for D in E32GUUVFJFZWS7 E28154TBILFIGK; do
  gkoi-aws cloudfront get-distribution-config --id "$D" --output json > "$D.before.json"
  # refuse if anything already sits on viewer-request (one function per event type)
  jq -e '[.DistributionConfig | .DefaultCacheBehavior, (.CacheBehaviors.Items // [])[]
          | (.FunctionAssociations.Items // [])[] | select(.EventType == "viewer-request")] | length == 0' "$D.before.json"
  jq --arg fn "$FN_ARN" '.DistributionConfig
     | (.DefaultCacheBehavior, (.CacheBehaviors.Items // [])[]).FunctionAssociations
       |= {Quantity: ((.Items // []) | length + 1), Items: ((.Items // []) + [{EventType: "viewer-request", FunctionARN: $fn}])}' \
     "$D.before.json" > "$D.A.json"
  gkoi-aws cloudfront update-distribution --id "$D" --if-match "$(jq -r .ETag "$D.before.json")" \
    --distribution-config "file://$D.A.json" --query Distribution.Status --output text
done
gkoi-aws cloudfront wait distribution-deployed --id E32GUUVFJFZWS7
gkoi-aws cloudfront wait distribution-deployed --id E28154TBILFIGK
curl -sI https://www.gkoi.com/ | head -1      # HTTP/2 200 (switch off)
curl -sI https://labs.gkoi.com/ | head -1
```

**Roll-back of A** (removes only OUR association; everything else as it now is):

```bash
for D in E32GUUVFJFZWS7 E28154TBILFIGK; do
  gkoi-aws cloudfront get-distribution-config --id "$D" --output json > "$D.now.json"
  jq --arg fn "$FN_ARN" '.DistributionConfig
     | (.DefaultCacheBehavior, (.CacheBehaviors.Items // [])[]).FunctionAssociations
       |= ([(.Items // [])[] | select(.FunctionARN != $fn)] | if length == 0 then {Quantity: 0} else {Quantity: length, Items: .} end)' \
     "$D.now.json" > "$D.undoA.json"
  gkoi-aws cloudfront update-distribution --id "$D" --if-match "$(jq -r .ETag "$D.now.json")" \
    --distribution-config "file://$D.undoA.json" --query Distribution.Status --output text
done
```

(Faster than a roll-back when the page is up by mistake: `tools/gkoi-upgrade-page off` — seconds, no deploy.)

### B — the safety net: the bucket origin, a `/_upgrade/*` behaviour, custom error responses

**HOLD for the operator's choice of codes — "The 503 question" below.** `CODES` is that choice.

```bash
CODES='[502, 504]'            # or '[502, 503, 504]' — see "The 503 question"
S3_DOMAIN=gkoi-prod2-upgrade-page.s3.us-west-2.amazonaws.com
OAC_ID=$(gkoi-aws cloudfront list-origin-access-controls \
  --query "OriginAccessControlList.Items[?Name=='gkoi-upgrade-page'].Id | [0]" --output text)
for D in E32GUUVFJFZWS7 E28154TBILFIGK; do
  gkoi-aws cloudfront get-distribution-config --id "$D" --output json > "$D.beforeB.json"
  jq --arg dom "$S3_DOMAIN" --arg oac "$OAC_ID" --argjson codes "$CODES" '.DistributionConfig
     | .Origins.Items += [{Id: "upgrade-page", DomainName: $dom, OriginPath: "", CustomHeaders: {Quantity: 0},
         S3OriginConfig: {OriginAccessIdentity: ""}, OriginAccessControlId: $oac,
         ConnectionAttempts: 3, ConnectionTimeout: 10, OriginShield: {Enabled: false}}]
     | .Origins.Quantity = (.Origins.Items | length)
     | .CacheBehaviors.Items = ([{PathPattern: "/_upgrade/*", TargetOriginId: "upgrade-page",
         ViewerProtocolPolicy: "redirect-to-https", Compress: true, SmoothStreaming: false, FieldLevelEncryptionId: "",
         AllowedMethods: {Quantity: 2, Items: ["GET", "HEAD"], CachedMethods: {Quantity: 2, Items: ["GET", "HEAD"]}},
         CachePolicyId: "658327ea-f89d-4fab-a63d-7e88639e58f6",
         TrustedSigners: {Enabled: false, Quantity: 0}, TrustedKeyGroups: {Enabled: false, Quantity: 0},
         LambdaFunctionAssociations: {Quantity: 0}, FunctionAssociations: {Quantity: 0}}] + (.CacheBehaviors.Items // []))
     | .CacheBehaviors.Quantity = (.CacheBehaviors.Items | length)
     | .CustomErrorResponses = {Quantity: ($codes | length), Items: [$codes[] |
         {ErrorCode: ., ResponsePagePath: "/_upgrade/index.html", ResponseCode: "503", ErrorCachingMinTTL: 10}]}' \
     "$D.beforeB.json" > "$D.B.json"
  gkoi-aws cloudfront update-distribution --id "$D" --if-match "$(jq -r .ETag "$D.beforeB.json")" \
    --distribution-config "file://$D.B.json" --query Distribution.Status --output text
done
gkoi-aws cloudfront wait distribution-deployed --id E32GUUVFJFZWS7
gkoi-aws cloudfront wait distribution-deployed --id E28154TBILFIGK
curl -s -o /dev/null -w '%{http_code}\n' https://www.gkoi.com/_upgrade/index.html    # 200 (the bucket answers)
curl -s -o /dev/null -w '%{http_code}\n' https://labs.gkoi.com/_upgrade/index.html   # 200
```

`/_upgrade/*` is first in the behaviour list (so it wins over every pattern, incl. labs' `*.html`); it carries NO
function (the error-page fetch must reach the bucket whatever the switch says), `CachingOptimized`, GET/HEAD only.
The error page is served with status **503** (never 200: crawlers and the apps must see the outage), cached 10 s.
Proof on dev before prod (spec §5): park dev's site → the page.

**Roll-back of B** (removes only what B added):

```bash
for D in E32GUUVFJFZWS7 E28154TBILFIGK; do
  gkoi-aws cloudfront get-distribution-config --id "$D" --output json > "$D.now.json"
  jq '.DistributionConfig
     | .CacheBehaviors.Items = [(.CacheBehaviors.Items // [])[] | select(.PathPattern != "/_upgrade/*")]
     | .CacheBehaviors.Quantity = (.CacheBehaviors.Items | length)
     | if .CacheBehaviors.Quantity == 0 then .CacheBehaviors = {Quantity: 0} else . end
     | .Origins.Items = [.Origins.Items[] | select(.Id != "upgrade-page")]
     | .Origins.Quantity = (.Origins.Items | length)
     | .CustomErrorResponses.Items = [(.CustomErrorResponses.Items // [])[] | select(.ResponsePagePath != "/_upgrade/index.html")]
     | .CustomErrorResponses.Quantity = (.CustomErrorResponses.Items | length)
     | if .CustomErrorResponses.Quantity == 0 then .CustomErrorResponses = {Quantity: 0} else . end' \
     "$D.now.json" > "$D.undoB.json"
  gkoi-aws cloudfront update-distribution --id "$D" --if-match "$(jq -r .ETag "$D.now.json")" \
    --distribution-config "file://$D.undoB.json" --query Distribution.Status --output text
done
```

The jq edits above were dry-run on 2026-12-01 against both distributions' real configs (read-only): A then undo-A
gives back the config byte for byte (sorted), B then undo-B gives back A; B puts `/_upgrade/*` first. Before every
`update-distribution`, `diff <(jq -S .DistributionConfig "$D.before.json") <(jq -S . "$D.A.json")` (and
the B / undo pairs) shows exactly the intended change and nothing else — read it.

### The 503 question (needs the operator before B)

Custom error responses are per DISTRIBUTION, not per path, and they replace the body of EVERY origin answer with that
code. The site itself answers 503 on purpose in many places, and those answers would all become this page:

- its own maintenance switch (`ops.maintenance`, partial maintenance with the site UP): `/api/*` → `503
  {"status":"maintenance","retryAfter":60}` — the JSON GKOI Live 1.1.8 reads. With 503 in the safety net the app gets
  this HTML page instead (status still 503, but no JSON body, no `Retry-After`, no `X-Maintenance`); the nginx
  `@maintenance_json` answer while the server is down likewise;
- "unknown" answers (the services-are-not-databases rule 8: a failed read is unknown → 503), e.g.
  `routes/own-recordings.ts`, `routes/site.ts`, `lib/site-events.ts` ("busy — retry shortly"), webhooks, the app-update
  tool route: a fetch() expecting JSON gets an HTML page, and a page whose one service is down says the whole of GKOI
  is down.

502 and 504 are what the load balancer answers when the site is unreachable or times out — the site's code does not
send them for its own reasons — so they are safe to cover. A PARKED site (no healthy targets) answers **503** from the
load balancer, which is why the operator wants 503 too. Options:

1. **`[502, 504]`** (the default in the command above): no clash; a planned stop is covered by the switch (`on` is the
   runbook's FIRST step, before parking); an unplanned dead site that times out or refuses is covered; a forgotten
   switch on a PARKED site shows CloudFront's plain 503 — the one gap.
2. **`[502, 503, 504]`** as answered (6 = YES): no gap for a parked site; every 503 above becomes this page, including
   the in-site maintenance JSON the app relies on.

## The switch: `tools/gkoi-upgrade-page`

`on [--message TEXT]` · `off` · `status` (`--dry-run` on writes). `on` keeps an existing `started_at` while already on
(the clock never restarts mid-stop); `off` removes `started_at` and `message`. One `update-keys` call per write with
the ETag just read. Offline test: `tools/tests/upgrade-page/run.sh`. The release runbook: `on` FIRST (before parking),
`off` LAST (after the checks); the in-site `ops.maintenance` switch stays for partial maintenance with the site up.

## What breaks with it on (by design) / with a piece down

- Switch ON: everything on www and labs answers the page / the JSON — including `/admin`, `/login`, sign-in, the
  site's webhooks (Alchemy retries; the reconciler catches up), the app-update check, and the Route 53 health check on
  `www.gkoi.com` (it goes through CloudFront: expect it red during a stop). engine / files / cdn / stats / stream hosts
  are separate distributions and are NOT affected.
- The KeyValueStore unreachable or a key missing: the function treats it as OFF (the site is served) — a broken switch
  never takes the site down.
- The bucket unreachable: only the safety net's page is missing (CloudFront then shows its own error), nothing else.

## Tests

- `tests/function.test.mjs` — the function's logic, rendered exactly as `main.tf` renders it (store id + page put in,
  Terraform's HTML-safe JSON) against a fake store: off / on / api JSON / startedAt rendering + validation / unknown
  mode = off / failed store = off / Accept rule / message escaping / the page's clock (counts up, hidden with no
  start) / ≤ 10 KB. Run: `docker run --rm --cpuset-cpus=2-31 -v "$PWD":/w:ro -w /w/envs/prod2/upgrade-page
  node:22-alpine node --test tests/function.test.mjs` (from the repo root).
- `tests/plan.tftest.hcl` — the wiring (mock provider): runtime / published / store association / rendered code /
  seed key / private bucket / object / OAC / the two reader ARNs. Runs in `tools/tf-run.sh` before every plan.
- Not tested offline: the function on CloudFront's own runtime. After the apply: `gkoi-aws cloudfront test-function
  --name gkoi-upgrade --if-match <ETag> --stage LIVE --event-object fileb://event.json` with a `/` and an `/api/x`
  event (the store's values are read for real; `mode` is `off` then, so also expect a pass-through).
