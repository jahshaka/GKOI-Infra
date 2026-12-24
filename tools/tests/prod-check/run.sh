#!/usr/bin/env bash
# Offline tests of tools/gkoi-move-check: the real curl against a local HTTPS server (server.py), fake aws and dig. Every check
# is seen FAILING once; the origin-lock value is never in an argument or in the output, and its file is 0600 and gone after.
# Run: tools/tests/move-check/run.sh   (exit 0 = all as expected)
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; REPO="$(cd "$D/../../.." && pwd)"
W="$(mktemp -d)"; SERVER=""
trap '[ -z "$SERVER" ] || kill "$SERVER"; rm -rf "$W"' EXIT
mkdir -p "$W/tmp" "$W/repo/tools/lib" "$W/repo/envs/prod2"
export GKOI_AWS="$D/fake-aws" FAKE_DIR="$W" GKOI_POLL_SECONDS=0 PATH="$D/bin:$PATH" TMPDIR="$W/tmp"
cp "$REPO/tools/gkoi-move-check" "$W/repo/tools/"; cp "$REPO/tools/lib/gkoi-tools.sh" "$W/repo/tools/lib/"
cp -r "$REPO/envs/prod2/releases" "$W/repo/envs/prod2/"
T="$W/repo/tools/gkoi-move-check"
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $*"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $*"; }
eq() { if [ "$2" = "$3" ]; then ok "$1 = $2"; else bad "$1 = '$2', want '$3'"; fi; } # <label> <got> <want>

openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=gkoi.com -addext 'subjectAltName=DNS:gkoi.com,DNS:*.gkoi.com' \
  -keyout "$W/key.pem" -out "$W/cert.pem" 2>/dev/null || { echo "no certificate"; exit 1; }
SECRET=not-a-real-secret-0123456789abcdefghij
sha() { jq -r .commit "$REPO/envs/prod2/releases/$1.json"; }
world() { # [<jq filter>]
  : >"$W/calls.log"; : >"$W/requests.log"; : >"$W/modes.log"
  jq -n --arg s "$SECRET" --arg a "$(sha aisolver-www)" --arg b "$(sha mikaido)" --arg c "$(sha filemanager)" \
    '{lock: false, page: false, secret: $s, sha: {site: $a, engine: $b, files: $c}, over: {}, fail: [], lb: {},
      statd: {"gkoi-p2-statd-8997": 1, "gkoi-p2-statd-live-8998": 1}, dns: {lb: ["192.0.2.1", "192.0.2.2"]}}' | jq "${1:-.}" >"$W/world.json"
}
world
python3 -I "$D/server.py" "$W" & SERVER=$!
for _ in $(seq 50); do [ -f "$W/port" ] && break; sleep 0.1; done
[ -f "$W/port" ] || { echo "the test server did not start"; exit 1; }

OUT=""
step() { # <expected rc> <expected text> <args…>
  local rc want="$1" text="$2"; shift 2
  OUT="$("$T" "$@" 2>&1)"; rc=$?
  if [ "$rc" = "$want" ] && grep -qF -- "$text" <<<"$OUT"; then ok "$* -> rc $rc, '$text'"
  else bad "$* -> rc $rc (want $want), want text '$text'"; printf '     %s\n' "$OUT"; fi
}
only() { # exactly one check failed
  eq "FAIL lines" "$(grep -c '^FAIL  ' <<<"$OUT")" 1
}
one() { step 1 "FAIL  $1" "${@:2}"; only; }
broken() { jq -nc --arg k "$1" --argjson v "$2" '{($k): $v}' | sed 's/.*/.over = &/'; } # <host/path> <answer>

echo "--- usage"
step 2 "gkoi-move-check idle"; step 2 "gkoi-move-check idle" now
step 1 "idle takes no argument" idle --page-up
step 1 "unknown argument --force" post --force
step 1 "--dl-url" post --dl-url https://evil.example/x
step 1 "--vod-url" post --vod-url "http://vod.gkoi.com/x"

echo "--- idle and pre: straight at the new load balancer"
world; step 0 "idle: 16 of 16 ok" idle
eq "every request goes to the new load balancer" "$(grep '^curl' "$W/calls.log" | grep -vcE -- '--connect-to [a-z.-]+:443:gkoi-prod2-alb-222.us-east-1.elb.amazonaws.com:443 ')" 0
if grep -q secretsmanager "$W/calls.log"; then bad "lock off, but the secret was read"; else ok "lock off: the secret is not read"; fi
if grep -q -- ' -k \|--insecure' "$W/calls.log"; then bad "certificates are not checked"; else ok "certificates are checked"; fi
world; step 0 "pre: 19 of 19 ok" pre

echo "--- the origin lock"
world '.lock = true'; step 0 "origin lock: ON" pre
if grep -qF "pre: 22 of 22 ok" <<<"$OUT"; then ok "locked: 22 of 22"; else bad "$OUT"; fi
eq "requests with the header" "$(grep -c 'header=yes' "$W/requests.log")" 7
eq "only to the three locked hosts" "$(grep 'header=yes' "$W/requests.log" | grep -vcE ' origin-(www|cdn|labs).gkoi.com/')" 0
if grep -qF "$SECRET" <<<"$OUT" || grep -qF "$SECRET" "$W/calls.log"; then bad "the value shows"; else ok "the value is in no argument and in no output"; fi
eq "mode of its file" "$(cut -d' ' -f1 "$W/modes.log" | sort -u)" 600
eq "files left behind" "$(find "$W/tmp" -mindepth 1 | wc -l)" 0
for m in idle post; do world '.lock = true'; step 0 "origin-labs, locked, without the header: 403" $m; done
for u in origin-cdn.gkoi.com/gkoi-move-check:"origin-cdn, locked" origin-labs.gkoi.com/robots.txt:"origin-labs, locked"; do # the lock has a hole
  world ".lock = true | $(broken "${u%%:*}" '[404,"text/plain","Not found"]')"; step 1 "FAIL  ${u#*:}, without the header: want 403" pre
done
world '.lock = true | .fail = ["secretsmanager get-secret-value"]'; step 1 "FAIL  origin lock: the secret" pre
world '.lock = true | .secret = "short"'; step 1 "FAIL  origin lock: the secret" pre
if grep -q "short" <<<"$OUT"; then bad "a wrong secret shows"; else ok "a wrong secret is not printed"; fi

echo "--- every check can fail (pre)"
P='[200,"text/html","<html></html>"]' E='[503,"text/plain","x"]'
for u in origin-www.gkoi.com/files:"site, a store page" origin-www.gkoi.com/login:"site, the sign-in page" origin-www.gkoi.com/health:"site, health" \
  origin-www.gkoi.com/api/v1/app/sync/keys:"site api" gkoi.com/:"gkoi.com" origin-cdn.gkoi.com/gkoi-move-check:"origin-cdn" origin-labs.gkoi.com/robots.txt:"origin-labs" \
  engine.gkoi.com/api/v1/healthz:"engine /api" files.gkoi.com/api/v1/healthz:"files /api/v1/healthz" files.gkoi.com/api/v1/readyz:"files /api/v1/readyz" stats-admin.gkoi.com/:"stats app"; do
  world "$(broken "${u%%:*}" "$E")"; one "${u#*:}" pre
done
world "$(broken origin-www.gkoi.com/ "$E")"; one "site, home page" pre
world "$(broken origin-www.gkoi.com/ '[200,"application/json","{}"]')"; one "site, home page" pre
for u in engine.gkoi.com/internal/relay/live-count files.gkoi.com/api/v2/admin/clients origin-live.gkoi.com/ stats-origin.gkoi.com/healthz stats-admin.gkoi.com/v1/ingest; do
  world "$(broken "$u" "$P")"; one "refused: " pre # a rule that lets it through
done
world "$(broken files.gkoi.com/api/v2/admin/clients '[404,"text/plain","another 404"]')"; one "refused: files admin path" pre
for a in '[401,"application/json","{\"error\":\"unauthorized\"}"]' '[404,"application/json","{\"error\":\"not_found\"}"]'; do # the api answered: /internal/ is open
  world "$(broken engine.gkoi.com/internal/relay/live-count "$a")"; one "refused: engine /internal/relay/live-count: want nginx's own 404" pre
done
for s in site engine files; do world ".sha.$s = \"$(printf '0%.0s' {1..40})\""; step 1 "runs build 000000000000, the pin is" pre; only; done
world "$(broken origin-www.gkoi.com/health "$(jq -nc --arg s "$(sha aisolver-www)" '[200, "application/json", ({status: "ok", checks: {db: "down"}, role: "frontend", build: {sha: $s}} | tojson)]')")"; one "site, health" pre
world '.statd["gkoi-p2-statd-live-8998"] = 0'; one "statd (gkoi-p2-statd-live-8998): no healthy" pre
world '.fail = ["elbv2 describe-target-health"]'; step 1 "its health cannot be read" pre

echo "--- it cannot begin"
world '.fail = ["elbv2 describe-load-balancers"]'; step 1 "cannot read the load balancer" pre
world '.lb = {Scheme: "internal"}'; step 1 "is not one active" pre
world '.lb = {DNSName: "x.us-west-2.elb.amazonaws.com"}'; step 1 "is not one active" idle
world; echo '{"commit":"abc"}' >"$W/repo/envs/prod2/releases/mikaido.json"; step 1 "no commit in envs/prod2/releases/mikaido.json" pre
cp "$REPO/envs/prod2/releases/mikaido.json" "$W/repo/envs/prod2/releases/"

echo "--- post: by the real names"
world; step 0 "post: 42 of 42 ok" post
if grep '^curl' "$W/calls.log" | grep -q -- --connect-to; then bad "a name was redirected"; else ok "nothing is redirected"; fi
eq "only GET and HEAD" "$(awk '{print $1}' "$W/requests.log" | sort -u | paste -sd' ')" "GET HEAD"
eq "HEAD at dl and vod" "$(grep -c '^HEAD \(dl\|vod\).gkoi.com/ ' "$W/requests.log")" 2
step 0 "dl.gkoi.com, the given link (https://dl.gkoi.com/a/file.zip): 200" post --dl-url 'https://dl.gkoi.com/a/file.zip?Signature=abcdef' --vod-url https://vod.gkoi.com/s1/playlist.m3u8
if grep -q abcdef <<<"$OUT"; then bad "a signature shows"; else ok "a link's signature is not printed"; fi
step 1 "FAIL  vod.gkoi.com, the given link" post --vod-url https://vod.gkoi.com/none.m3u8; only
world '.page = true'; step 1 "the upgrade page is still up" post
step 0 "503, the upgrade page, as --page-up says" post --page-up
world; step 1 "want the upgrade page" post --page-up
for u in www.gkoi.com/:"www home" www.gkoi.com/files:"www store" www.gkoi.com/login:"www sign-in" labs.gkoi.com/robots.txt:"labs" dl.gkoi.com/:"dl.gkoi.com" vod.gkoi.com/:"vod.gkoi.com" stats.gkoi.com/healthz:"statd"; do
  world "$(broken "${u%%:*}" "$E")"; one "${u#*:}" post
done
world '.dns["files.gkoi.com@8.8.8.8"] = ["198.51.100.7"]'; one "DNS files.gkoi.com at 8.8.8.8: '198.51.100.7' is not the new load balancer" post
world '.dns["engine.gkoi.com@1.1.1.1"] = ["192.0.2.1", "198.51.100.7"]'; one "DNS engine.gkoi.com at 1.1.1.1" post # one old address among them
eq "looks at one name and resolver" "$(grep -c '@1.1.1.1 engine.gkoi.com' "$W/calls.log")" 2
eq "looks at a name that was right" "$(grep -c '@1.1.1.1 files.gkoi.com' "$W/calls.log")" 1
world '.dns["gkoi.com"] = []'; step 1 "FAIL  DNS gkoi.com at 1.1.1.1" post
world '.dns.lb = []'; step 1 "FAIL  DNS stats-admin.gkoi.com at 8.8.8.8" post

echo "$((n - fails)) of $n ok"
[ "$fails" = 0 ]
