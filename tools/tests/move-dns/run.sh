#!/usr/bin/env bash
# Offline tests of tools/gkoi-move-dns against fake-aws and a copy of the whole zone (zone.py, 90 records): the batch names
# exactly the nine, every other record stays as it is, every refusal sends nothing, back restores the saved records.
# Run: tools/tests/move-dns/run.sh   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0 GKOI_POLL_MAX=4 GKOI_DNS_SAVE_DIR="$W/saved"
R="$W/repo"
mkdir -p "$R/tools/lib" "$R/envs/prod2"
cp "$REPO/tools/gkoi-move-dns" "$R/tools/"; cp "$REPO/tools/lib/gkoi-tools.sh" "$R/tools/lib/"
T="$R/tools/gkoi-move-dns"
python3 -I "$D/zone.py" >"$W/zone.start"
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>

NINE="engine.gkoi.com. files.gkoi.com. gkoi.com. origin-cdn.gkoi.com. origin-labs.gkoi.com. origin-live.gkoi.com. origin-www.gkoi.com. stats-admin.gkoi.com. stats-origin.gkoi.com."
FINAL='{"db.cms":"final","db.engine":"final","db.fm":"final","db.stats":"final","efs.cms":"final","boxes":5}'
world() { # <home> <markers> [<jq filter on the world>] [<jq filter on the zone>]
  : >"$W/calls.log"; rm -f "$W/batch.json"
  echo "{\"home\":\"$1\"}" >"$R/envs/prod2/control-home.json"
  jq -n --arg m "$2" '{marker: $m, fail: [], polls: ["PENDING", "INSYNC"], albs: {}, groups: {"gkoi-p2-cms-8080": 1, "gkoi-p2-cms-api-8080": 1,
    "gkoi-p2-engine-api-8080": 1, "gkoi-p2-fm-api-3200": 1, "gkoi-p2-statd-8997": 1, "gkoi-p2-statd-live-8998": 1, "gkoi-p2-stats-app-8860": 1}}' | jq -c "${3:-.}" >"$W/world.json"
  jq -c "${4:-.}" "$W/zone.start" >"$W/zone.json"
}
OUT=""
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2"; shift 2
  OUT="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$* -> rc $rc, '$text'"
  else bad "$* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$OUT"; fi
}
refused() { step 1 "$1" "${@:2}"; if grep -q change-resource "$W/calls.log"; then bad "a change was sent"; else ok "nothing sent"; fi; }
names() { jq -r '[.Changes[].ResourceRecordSet.Name] | sort | join(" ")' "$W/batch.json"; }
others() { jq -cS --arg nine "$NINE" '($nine | split(" ")) as $k | .ResourceRecordSets | map(select([.Name] - $k != [] or .Type != "A"))' "$1"; }
target() { jq -r --arg n "$1.gkoi.com." '.ResourceRecordSets[] | select(.Name == $n and .Type == "A") | .AliasTarget | "\(.DNSName) \(.HostedZoneId) \(.EvaluateTargetHealth)"' "$W/zone.json"; }
a9='.Name == "files.gkoi.com."' # the record the broken zones below break

echo "--- plan"
eq "records in the zone" "$(jq '.ResourceRecordSets | length' "$W/zone.start")" 90
world usw2 '{}'
step 0 "plan: 9 rows, 9 on the old load balancer" plan
eq "rows with an arrow" "$(grep -c '^   -> ' <<<"$OUT")" 9
eq "with dualstack." "$(grep -c -- '-> dualstack.gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com (Z35SXDOTRQ7X7K)' <<<"$OUT")" 7
eq "without" "$(grep -c -- '-> gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com (Z35SXDOTRQ7X7K)' <<<"$OUT")" 2
if grep -q change-resource "$W/calls.log"; then bad "plan sent a change"; else ok "plan sends nothing"; fi
step 2 "gkoi-move-dns plan"; step 2 "gkoi-move-dns plan" go; step 2 "gkoi-move-dns plan" back; step 1 "unknown argument" plan --yes; step 1 "unknown argument" apply --force

echo "--- the records are not as they must be (plan and apply)"
for cmd in plan apply; do
  world use1 "$FINAL" . "del(.ResourceRecordSets[] | select($a9))"; refused "files.gkoi.com. has 0 records" $cmd
  world use1 "$FINAL" . "(.ResourceRecordSets[] | select($a9) | .AliasTarget.DNSName) = \"elsewhere.us-west-2.elb.amazonaws.com.\""; refused "neither load balancer" $cmd
  world use1 "$FINAL" . "(.ResourceRecordSets[] | select($a9)) |= {Name, Type, TTL: 60, ResourceRecords: [{Value: \"203.0.113.9\"}]}"; refused "not a plain ALIAS A record" $cmd
  world use1 "$FINAL" . "(.ResourceRecordSets[] | select($a9)) |= . + {SetIdentifier: \"x\", Weight: 1}"; refused "not a plain ALIAS A record" $cmd
  world use1 "$FINAL" . ".ResourceRecordSets += [.ResourceRecordSets[] | select($a9) | .Type = \"AAAA\"]"; refused "files.gkoi.com. has 2 records (A, AAAA)" $cmd
  world use1 "$FINAL" . "(.ResourceRecordSets[] | select($a9) | .AliasTarget.HostedZoneId) = \"Z2FDTNDATAQYW2\""; refused "not its load balancer's" $cmd
  world use1 "$FINAL" . ".ResourceRecordSets += [.ResourceRecordSets[] | select($a9) | .Name = \"tenth.gkoi.com.\"]"; refused "tenth.gkoi.com. (A) points at the old load balancer too" $cmd
  world use1 "$FINAL" . '.ResourceRecordSets += [{Name: "c.gkoi.com.", Type: "CNAME", TTL: 60, ResourceRecords: [{Value: "gkoi-prod2-alb-111.us-west-2.elb.amazonaws.com"}]}]'; refused "c.gkoi.com. (CNAME) points at the old" $cmd
  world use1 "$FINAL" '.albs["us-east-1"] = {Scheme: "internal"}'; refused "not one active, internet-facing" $cmd
  world use1 "$FINAL" '.albs["us-east-1"] = {State: {Code: "provisioning"}}'; refused "not one active" $cmd
  world use1 "$FINAL" '.albs["us-west-2"] = {DNSName: "x.eu-central-1.elb.amazonaws.com"}'; refused "in us-west-2 is not one active" $cmd
  world use1 "$FINAL" '.fail = ["route53 list-resource-record-sets"]'; refused "cannot read zone" $cmd
  world use1 "$FINAL" '.fail = ["elbv2 describe-load-balancers"]'; refused "cannot read the load balancer" $cmd
done

echo "--- the zone comes in pages"
for size in 1 7 89; do
  world use1 "$FINAL" ".page = $size"; step "$([ $size = 1 ] && echo 1 || echo 0)" "$([ $size = 1 ] && echo "does not end after 40 pages" || echo "90 records, of which the nine")" plan
done
world use1 "$FINAL" '.page = 89' '.ResourceRecordSets += [{Name: "zz.gkoi.com.", Type: "CNAME", TTL: 60, ResourceRecords: [{Value: "gkoi-prod2-alb-111.us-west-2.elb.amazonaws.com"}]}]'
refused "zz.gkoi.com. (CNAME) points at the old" apply # on the last page
world use1 "$FINAL" '.noflag = true'; refused "does not say whether more follows" apply
world use1 "$FINAL" '.nonext = true | .page = 50'; refused "does not say whether more follows" apply

echo "--- apply: refusals"
for b in 0 4; do world use1 "$(jq -c ".boxes = $b" <<<"$FINAL")"; refused "boxes = $b, not 5" apply; done
world use1 "$(jq -c 'del(.boxes)' <<<"$FINAL")"; refused "boxes = 0, not 5" apply
world usw2 "$FINAL"; refused "home = usw2" apply
GKOI_HOME_REGION=us-east-1 refused "home = usw2" apply
world elsewhere "$FINAL"; refused 'no usable "home"' apply
world use1 "$FINAL"; rm "$R/envs/prod2/control-home.json"; refused 'no usable "home"' apply
for p in cms engine fm stats; do world use1 "$(jq -c --arg k "db.$p" '.[$k] = "ready"' <<<"$FINAL")"; refused "not final: db.$p = ready" apply; done
for m in None '[]' '{"boxes":"5"}'; do world use1 "$m"; refused "does not hold the move's markers" apply; done
world use1 "$FINAL" '.fail = ["ssm get-parameter"]'; refused "the markers cannot be read" apply
for g in cms-8080 cms-api-8080 engine-api-8080 fm-api-3200 statd-8997 statd-live-8998 stats-app-8860; do
  world use1 "$FINAL" ".groups[\"gkoi-p2-$g\"] = 0"; refused "gkoi-p2-$g has no healthy target" apply
  world use1 "$FINAL" "del(.groups[\"gkoi-p2-$g\"])"; refused "no target group gkoi-p2-${g%-*}-" apply
done
world use1 "$FINAL" '.groups["gkoi-p2-more-1"] = 0'; refused "gkoi-p2-more-1 has no healthy target" apply
world use1 "$FINAL" '.fail = ["elbv2 describe-target-groups"]'; refused "cannot read the target groups of the load balancer in us-east-1" apply
world use1 "$FINAL" '.fail = ["elbv2 describe-target-health"]'; refused "cannot read the health" apply
world use1 "$FINAL"; mkdir -p "$W/file"; touch "$W/file/x"; GKOI_DNS_SAVE_DIR="$W/file/x" refused "" apply # the way back cannot be saved

echo "--- apply"
world use1 "$FINAL"; step 0 "DRY RUN: nothing was changed" apply --dry-run
if grep -q change-resource "$W/calls.log" || [ -d "$W/saved" ]; then bad "the dry run changed something"; else ok "dry run: nothing sent, nothing saved"; fi
world use1 "$FINAL"; step 0 "OK: INSYNC, nine records read back as sent" apply
eq "the batch" "$(names)" "$NINE"
eq "one batch" "$(grep -c change-resource "$W/calls.log")" 1
eq "every other record" "$(others "$W/zone.json" | sha256sum)" "$(others "$W/zone.start" | sha256sum)"
eq "the others are" "$(others "$W/zone.json" | jq length)" 81
eq "files" "$(target files)" "dualstack.gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com. Z35SXDOTRQ7X7K false"
eq "engine keeps EvaluateTargetHealth" "$(target engine)" "dualstack.gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com. Z35SXDOTRQ7X7K true"
eq "stats-origin gets no dualstack" "$(target stats-origin)" "gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com. Z35SXDOTRQ7X7K false"
saved="$(find "$W/saved" -name '*.json')"
eq "one file, of the old side" "$(jq -r '[.records[] | select(.AliasTarget.DNSName | endswith("-111.us-west-2.elb.amazonaws.com"))] | length' "$saved")" 9
step 0 "on the new load balancer already" apply
eq "a second apply writes no file" "$(find "$W/saved" -name '*.json' | wc -l)" 1
cp "$W/zone.json" "$W/zone.switched"
world use1 "$FINAL" '.polls = ["PENDING"]'; GKOI_DNS_SAVE_DIR="$W/s2" step 1 "NOT seen INSYNC" apply
world use1 "$FINAL" '.deaf = true'; GKOI_DNS_SAVE_DIR="$W/s3" step 1 "do not read back as sent" apply
world use1 "$FINAL" '.fail = ["route53 change-resource-record-sets"]'; GKOI_DNS_SAVE_DIR="$W/s4" step 1 "NOT accepted" apply

echo "--- back"
switched() { world "$@"; cp "$W/zone.switched" "$W/zone.json"; }
switched use1 '{"boxes":0}'; step 0 "OK: INSYNC" back "$saved"
eq "the batch" "$(names)" "$NINE"
eq "the zone is as it was" "$(jq -cS . "$W/zone.json" | sha256sum)" "$(jq -cS . "$W/zone.start" | tr -d '\n' | sed 's/$/\n/' | sha256sum)"
switched usw2 '{}'; step 0 "DRY RUN" back "$saved" --dry-run
for b in 1 5; do switched use1 "{\"boxes\":$b}"; refused "past the point of no return" back "$saved"; done
switched use1 '{"boxes":null}'; refused "does not hold the move's markers" back "$saved"
switched use1 '{}' '.fail = ["ssm get-parameter"]'; refused "the markers cannot be read" back "$saved"
switched use1 '{}'; refused "cannot read" back "$W/none.json"
for p in cms engine fm stats; do switched use1 "{\"db.$p\":\"final\",\"boxes\":0}"; refused "db.$p = final: the old side has no database" back "$saved"; done
switched use1 '{"db.cms":true}'; refused "does not hold the move's markers" back "$saved"
switched use1 '{"db.cms":"unfenced"}' '.old_groups = .groups | .old_groups["gkoi-p2-cms-8080"] = 0'; refused "gkoi-p2-cms-8080 has no healthy target in us-west-2" back "$saved"
switched use1 '{}' '.old_groups = .groups | del(.old_groups["gkoi-p2-statd-8997"])'; refused "in us-west-2 has no target group gkoi-p2-statd-" back "$saved"
switched use1 '{}' '.old_groups = .groups | .groups = {}'; step 0 "OK: INSYNC" back "$saved" # the new side does not matter here
switched use1 '{}' '.fail = ["elbv2 describe-target-health"]'; refused "cannot read the health" back "$saved"
switched use1 '{}' '.fail = ["elbv2 describe-target-groups"]'; refused "cannot read the target groups" back "$saved"
switched use1 '{}'
echo '{}' >"$W/f.json"; refused "back REFUSED" back "$W/f.json"
jq 'del(.records[0])' "$saved" >"$W/f.json"; refused "does not hold the nine" back "$W/f.json"
jq '.records[0].Name = "www.gkoi.com."' "$saved" >"$W/f.json"; refused "does not hold the nine" back "$W/f.json"
jq '.records += [.records[0] | .Name = "www.gkoi.com." | .AliasTarget.DNSName = "x.cloudfront.net"]' "$saved" >"$W/f.json"; refused "does not hold the nine" back "$W/f.json"
jq '.records[0].AliasTarget |= (.DNSName = "gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com" | .HostedZoneId = "Z35SXDOTRQ7X7K")' "$saved" >"$W/f.json"; refused "is not on the old load balancer" back "$W/f.json"

echo "$((n - fails)) of $n ok"
[ "$fails" = 0 ]
