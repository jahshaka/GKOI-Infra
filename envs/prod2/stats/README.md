# `envs/prod2/stats` — stats.gkoi.com: the part that is not in a region

The statistics system (GKOIBuilder_AI `docs/specs/SPEC-STATS-ON-AWS-V1.md`) runs in us-east-1: statd, the stats app, their
load balancer rules (500–509), target groups, roles and logs are **`envs/prod2/va-stats`**; the database and statd's disk
`va-data`; the secrets `va-secrets`. This stack holds what those do not:

| Piece | What |
|---|---|
| ECR (`main.tf`) | `gkoi/statd`, `gkoi/stats-app` in us-west-2, where the images are built and pushed: immutable tags, scan on push, keep 20, push rights for the orchestrator role. us-east-1 has the registry's replicas; `va-stats` names the tags that run |
| CloudFront (`stack/edge.tf`) | `stats.gkoi.com` and its certificate (us-east-1, with its validation record): one origin, `stats-origin.gkoi.com`, https-only + `X-Origin-Verify`; behaviours `/v1/collect`, `/v1/events/*`, `/v1/sources/gkoi-live/events`, `/healthz`; nothing cached |
| DNS | `stats` A + AAAA → CloudFront; `stats-origin`, `stats-admin` A → `va-edge-alb`'s load balancer |
| The origin lock | `random_password.origin_verify`: CloudFront sends it, `va-stats` reads it (output `origin_lock`, sensitive) for its rules |
| `gkoi/prod2/stats/MATCHD_KEY_<region>` in us-west-2 | the game boxes' push keys, until the boxes read the us-east-1 copies (SPEC-PROD-OREGON-REMOVAL-V1 B1–B3) |

The old us-west-2 half was removed by SPEC-PROD-OREGON-REMOVAL-V1 A5. Two things of it were let go of, not deleted: the
validation CNAMEs of `stats-origin` + `stats-admin` (**they also renew the live us-east-1 certificate: never delete them**)
and the three log groups `/gkoi/prod2/ecs/{statd,stats-app,stats-db-bootstrap}` (kept until their date, B5).

`/v1/ingest` is never public: CloudFront has no behaviour for it, and `va-stats`' rule 500 answers 404 on both hosts.

## Rotating the origin header

`terraform apply -replace=module.stack[0].random_password.origin_verify` here (by hand with the runner's role) changes
CloudFront's header; then `gkoi-infra-run va-stats apply` changes the rules. Until both are done and CloudFront has deployed
(minutes) the intakes answer 404: matchd retries, GKOI Live keeps its spool, the page's sends for that time are lost.

## What breaks with each piece off (rule 6)

| Off | What breaks | What does not |
|---|---|---|
| CloudFront, its certificate or the `stats` records | every intake | the game; the admin pages (straight to the load balancer) |
| the `stats-origin` / `stats-admin` record | the intakes / the admin pages | the game: matchd and GKOI Live keep their events and resend |
| the ECR repositories | a push of a new image | what runs (us-east-1 pulls its own replica) |

After a change: `curl -si https://stats.gkoi.com/healthz` → 200 `{"ok":true}`; `curl -si https://stats-origin.gkoi.com/healthz` →
404 (no secret); `https://stats-admin.gkoi.com/` → the sign-in page; and the `va-stats` plan says `No changes`.
