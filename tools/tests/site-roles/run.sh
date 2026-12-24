#!/usr/bin/env bash
# shellcheck disable=SC2001,SC2016  # sed indents multi-line output; single quotes are literal on purpose
# Offline test of the site's per-service release pins and the --only refusal (tools/lib/site-roles.sh, gkoi-release
# --only) and of tools/site-roles-paths-check, in throwaway git repos and a throwaway copy of the tool layout. No AWS
# call, no network. Run: tools/tests/site-roles/run.sh
set -u
D="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"; TOOLS="$D/../.."
W="$(mktemp -d)"
trap 'rm -rf "$W"' EXIT
fails=0; n=0
ok() { n=$((n + 1)); echo "ok   $n: $1"; }
bad() { n=$((n + 1)); fails=$((fails + 1)); echo "FAIL $n: $1"; [ $# -lt 2 ] || sed 's/^/     /' <<<"$2"; }
expect_rc() { # <name> <want rc> <got rc> [<want text> <got text>]
  if [ "$2" = "$3" ] && { [ $# -lt 5 ] || grep -qF -- "$4" <<<"$5"; }; then ok "$1 → rc $3"; else bad "$1 → rc $3 (want $2)${4:+, want text '$4'}" "${5:-}"; fi
}

# shellcheck source=tools/lib/site-roles.sh
. "$TOOLS/lib/site-roles.sh"

# ---------- a throwaway site repo ----------
# views/reached.ts is imported by lib/x.ts (api / worker code can run it); views/home.ts by no lib / wire / api router.
S="$W/site"
git init -q -b main "$S"
gc() { git -C "$S" -c user.name=t -c user.email=t@t commit -q -m "$1"; git -C "$S" rev-parse HEAD; }
mkdir -p "$S/apps/server/src/views" "$S/apps/server/src/lib" "$S/apps/server/src/routes" "$S/apps/server/src/db/migrations" "$S/packages/theme-aisolver" "$S/infra/roles" "$S/packages/labs/src/migrations"
echo "export const a = 1;" > "$S/apps/server/src/views/home.ts"
echo "export const r = 1;" > "$S/apps/server/src/views/reached.ts"
echo "export const d = 1;" > "$S/apps/server/src/views/deep.ts"
echo "import { d } from './deep.js'; export const v = d;" > "$S/apps/server/src/views/via.ts"
echo "import { r } from '../views/reached.js'; export const x = r;" > "$S/apps/server/src/lib/x.ts"
echo "import { a } from '../views/home.js'; export const page = a;" > "$S/apps/server/src/routes/site.ts"
echo "import { v } from '../views/via.js'; app.get('/api/v1/app/me', () => v);" > "$S/apps/server/src/routes/app-api.ts"
printf '{"api":["/api/v1/app","/api/v1/app/*","/events"],"frontendExceptions":[]}\n' > "$S/infra/roles/service-paths.json"
git -C "$S" add -A; C0="$(gc base)"
echo "/* b */" > "$S/packages/theme-aisolver/site.css"; echo "export const a = 2;" > "$S/apps/server/src/views/home.ts"; echo b > "$S/docs.md"
git -C "$S" add -A; C_PAGE="$(gc page)"
echo "export const x = 2;" >> "$S/apps/server/src/lib/x.ts"; git -C "$S" add -A; C_LIB="$(gc lib)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b vr
echo "export const r = 2;" > "$S/apps/server/src/views/reached.ts"; git -C "$S" add -A; C_VREACH="$(gc vreach)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b vd
echo "export const d = 2;" > "$S/apps/server/src/views/deep.ts"; git -C "$S" add -A; C_VDEEP="$(gc vdeep)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side
echo m > "$S/apps/server/src/db/migrations/999_x.sql"; git -C "$S" add -A; C_MIG="$(gc mig)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side2
echo m > "$S/packages/labs/src/migrations/0001.ts"; git -C "$S" add -A; C_MIG2="$(gc mig2)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side3
printf '{"api":["/api/v1/app"],"frontendExceptions":[]}\n' > "$S/infra/roles/service-paths.json"; git -C "$S" add -A; C_ROLES="$(gc roles)"
git -C "$S" checkout -q main

d() { printf 'sha256:%064d' "$1"; }
img() { # <tag> <commit> <n> → images.json
  jq -n --arg t "$1" --arg c "$2" --arg s "$(d "$3")" --arg n "$(d "$(( $3 + 1 ))")" \
    '{repo: "aisolver-www", tag: $t, commit: $c, built_at: "x", images: {"cms-server": {digest: $s, image: ("r/cms-server@" + $s)}, "cms-nginx": {digest: $n, image: ("r/cms-nginx@" + $n)}}}'
}
img gkoi-1 "$C0" 10 > "$W/rel0.json"        # today's file shape: no roles

# ---------- site_roles_pins ----------
img gkoi-2 "$C_PAGE" 20 > "$W/new.json"
site_roles_pins "$W/rel0.json" "$W/new.json" all > "$W/all.json"
if jq -e --arg c "$C_PAGE" '.tag == "gkoi-2" and .only == "all" and ([.roles[] | .commit == $c and .tag == "gkoi-2" and .images["cms-server"].digest == "sha256:\("0" * 62)20"] | all) and (.roles | keys == ["api", "frontend", "worker"])' "$W/all.json" >/dev/null; then
  ok "a full release: only = all, every role on the new build (= the top level)"
else bad "a full release moves every role" "$(cat "$W/all.json")"; fi
site_roles_pins "$W/rel0.json" "$W/new.json" frontend > "$W/fe.json"
if jq -e --arg c0 "$C0" --arg c "$C_PAGE" '.tag == "gkoi-2" and .only == "frontend" and .roles.frontend.commit == $c and .roles.api.commit == $c0 and .roles.worker.commit == $c0 and .roles.api == .roles.worker and .roles.api.images["cms-server"].digest == "sha256:\("0" * 62)10" and .roles.frontend.images["cms-nginx"].digest == "sha256:\("0" * 62)21"' "$W/fe.json" >/dev/null; then
  ok "--only frontend: only = frontend, the front end on the top level, api = worker on the old code"
else bad "--only frontend from a file without roles" "$(cat "$W/fe.json")"; fi
img gkoi-3 "$C_PAGE" 30 > "$W/new3.json"
site_roles_pins "$W/fe.json" "$W/new3.json" all > "$W/all3.json"
if jq -e '.only == "all" and ([.roles[] | .tag == "gkoi-3"] | all)' "$W/all3.json" >/dev/null; then ok "a full release after a page-only one puts every role back on the top level"; else bad "full after page-only" "$(cat "$W/all3.json")"; fi
if site_roles_pins "$W/fe.json" "$W/new3.json" api >/dev/null 2>&1; then bad "site_roles_pins accepted 'api'"; else ok "site_roles_pins refuses any role but frontend (S1)"; fi
if jq -e '[.roles[].images | keys == ["cms-nginx", "cms-server"]] | all' "$W/fe.json" >/dev/null; then ok "a pin carries exactly the server + sidecar images (deployed as a pair)"; else bad "pin images"; fi

# ---------- tools/lib/site-views-reached.py ----------
T0="$W/tree0"; mkdir -p "$T0"; git -C "$S" archive "$C0" apps/server/src infra/roles/service-paths.json | tar -x -C "$T0"
got="$(python3 -I "$TOOLS/lib/site-views-reached.py" "$T0")"
want="$(printf '%s\n' apps/server/src/views/deep.ts apps/server/src/views/reached.ts apps/server/src/views/via.ts)"
if [ "$got" = "$want" ]; then ok "views reached: lib's import, an api router's import and ITS import (transitive); not the page router's"; else bad "views reached" "$got"; fi

# ---------- site_roles_only_check ----------
out="$(site_roles_only_check "$S" frontend "$C_PAGE" "$W/rel0.json" 2>&1)"; expect_rc "page-only diff (theme, an unreached view, docs) → allowed" 0 $? 
out="$(site_roles_only_check "$S" frontend "$C_LIB" "$W/rel0.json" 2>&1)"; expect_rc "lib/ change → refused" 1 $? "apps/server/src/lib/x.ts — not a page file" "$out"
out="$(site_roles_only_check "$S" frontend "$C_VREACH" "$W/rel0.json" 2>&1)"; expect_rc "a view lib/ imports → refused (S2)" 1 $? "views/reached.ts — a view the api / worker code reaches" "$out"
out="$(site_roles_only_check "$S" frontend "$C_VDEEP" "$W/rel0.json" 2>&1)"; expect_rc "a view an api router reaches transitively → refused (S2)" 1 $? "views/deep.ts — a view the api / worker code reaches" "$out"
out="$(site_roles_only_check "$S" frontend "$C_MIG" "$W/rel0.json" 2>&1)"; expect_rc "a server migration → refused" 1 $? "a MIGRATION" "$out"
out="$(site_roles_only_check "$S" frontend "$C_MIG2" "$W/rel0.json" 2>&1)"; expect_rc "a module migration → refused" 1 $? "packages/labs/src/migrations/0001.ts — a MIGRATION" "$out"
out="$(site_roles_only_check "$S" frontend "$C_ROLES" "$W/rel0.json" 2>&1)"; expect_rc "infra/roles change → refused" 1 $? "the route / api path contract" "$out"
out="$(site_roles_only_check "$S" api "$C_PAGE" "$W/rel0.json" 2>&1)"; expect_rc "--only api → refused (S1: page-only is the only partial release)" 1 $? "the only partial release is page-only" "$out"
out="$(site_roles_only_check "$S" worker "$C_PAGE" "$W/rel0.json" 2>&1)"; expect_rc "--only worker → refused (S1)" 1 $? "the only partial release is page-only" "$out"
img gkoi-x "$C_MIG" 40 > "$W/relmig.json"
out="$(site_roles_only_check "$S" frontend "$C_PAGE" "$W/relmig.json" 2>&1)"; expect_rc "the api's commit is not an ancestor → refused" 1 $? "not an ancestor" "$out"
out="$(site_roles_only_check "$S" frontend "$C_LIB" "$W/fe.json" 2>&1)"; expect_rc "page-only after a page-only: still against the api's C0 → lib/ refused" 1 $? "vs api @" "$out"
out="$(site_roles_only_check "$S" frontend "$C_PAGE" /nonexistent.json 2>&1)"; expect_rc "no release file → refused" 1 $? "first release" "$out"

# ---------- gkoi-release --only: refused before anything is built ----------
mkdir -p "$W/ws/gkoi-infra/tools/lib" "$W/ws/gkoi-infra/envs/prod2/releases" "$W/ws/gkoi-infra/buildspecs"
cp "$TOOLS/gkoi-release" "$W/ws/gkoi-infra/tools/"; cp "$TOOLS/lib/"* "$W/ws/gkoi-infra/tools/lib/"
printf 'env:\n  variables: {}\n' > "$W/ws/gkoi-infra/buildspecs/aisolver-www.yml"; cp "$W/ws/gkoi-infra/buildspecs/aisolver-www.yml" "$W/ws/gkoi-infra/buildspecs/mikaido.yml"
cp "$W/rel0.json" "$W/ws/gkoi-infra/envs/prod2/releases/aisolver-www.json"
git clone -q "$S" "$W/ws/aisolver-www"; git -C "$W/ws/aisolver-www" fetch -q origin 'refs/heads/*:refs/heads/*' 2>/dev/null || true
git -C "$W/ws/aisolver-www" -c user.name=t -c user.email=t@t tag -a gkoi-2099.01.01-1 -m t "$C_LIB"
git -C "$W/ws/aisolver-www" -c user.name=t -c user.email=t@t tag -a gkoi-2099.01.01-2 -m t "$C_PAGE"
mkdir -p "$W/ws/mikaido"; git init -q -b main "$W/ws/mikaido"
GR() { env GKOI_WORKSPACE="$W/ws" GKOI_AWS=/nonexistent PATH="$PATH" bash "$W/ws/gkoi-infra/tools/gkoi-release" "$@" 2>&1; }
out="$(GR aisolver-www gkoi-2099.01.01-1 --only frontend --dry-run)"; expect_rc "gkoi-release --only frontend with a lib/ change → refused" 1 $? "--only frontend refused" "$out"
out="$(GR aisolver-www gkoi-2099.01.01-2 --only frontend --dry-run)"; expect_rc "gkoi-release --only frontend, page files only → passes the check (dry run)" 0 $? "only the frontend pin moves" "$out"
out="$(GR aisolver-www gkoi-2099.01.01-2 --only api --dry-run)"; expect_rc "gkoi-release --only api → refused (S1)" 1 $? "the only partial release is page-only" "$out"
out="$(GR mikaido gkoi-2099.01.01-1 --only frontend --dry-run)"; expect_rc "--only on another repo → refused" 1 $? "--only is for aisolver-www" "$out"

# ---------- site-roles-paths-check ----------
mkdir -p "$W/pc/gkoi-infra/tools/lib" "$W/pc/gkoi-infra/envs/prod2/va-edge-alb/site-roles"
# no control-home.json on purpose: the vendored copy is va-edge-alb's, whatever that file says
cp "$TOOLS/site-roles-paths-check" "$W/pc/gkoi-infra/tools/"; cp "$TOOLS/lib/gkoi-tools.sh" "$W/pc/gkoi-infra/tools/lib/"
V="$W/pc/gkoi-infra/envs/prod2/va-edge-alb/site-roles"
P="$W/pc/site"; git init -q -b main "$P"; mkdir -p "$P/infra/roles"
printf '{"api":["/a/*"],"frontendExceptions":[]}\n' > "$P/infra/roles/service-paths.json"
git -C "$P" add -A; git -C "$P" -c user.name=t -c user.email=t@t commit -q -m one; P1="$(git -C "$P" rev-parse HEAD)"
printf '{"api":["/a/*","/b"],"frontendExceptions":[]}\n' > "$P/infra/roles/service-paths.json"
git -C "$P" add -A; git -C "$P" -c user.name=t -c user.email=t@t commit -q -m two
printf '{"_comment":"c","sha256":"x"}\n' > "$V/source.json"; echo '{}' > "$V/service-paths.json"
PC() { env GKOI_WORKSPACE="$W/pc" bash "$W/pc/gkoi-infra/tools/site-roles-paths-check" "$@" --site "$P" 2>&1; }
out="$(PC update "$P1")"; expect_rc "update vendors the file at a commit" 0 $? "vendored infra/roles/service-paths.json at $P1" "$out"
if jq -e --arg c "$P1" '.commit == $c and .repo == "aisolver-www" and ._comment == "c"' "$V/source.json" >/dev/null && [ "$(jq -r .sha256 "$V/source.json")" = "$(sha256sum "$V/service-paths.json" | cut -d' ' -f1)" ]; then ok "source.json records the commit + sha256 (comment kept)"; else bad "source.json" "$(cat "$V/source.json")"; fi
out="$(PC check "$P1")"; expect_rc "check against the vendored commit → equal" 0 $? "OK: equal" "$out"
out="$(PC check)"; expect_rc "check against the working tree (one api path more) → differs" 1 $? "> api /b" "$out"
out="$(PC check HEAD)"; expect_rc "check against HEAD → differs, and says which stack to apply" 1 $? "apply va-edge-alb before" "$out"
echo ' ' >> "$V/service-paths.json"
out="$(PC check "$P1")"; expect_rc "a hand edit of the vendored file → exit 3" 3 $? "changed by hand" "$out"
out="$(PC update)"; expect_rc "update without a ref → refused" 1 $? "needs a <ref>" "$out"

# ---------- the two regions (tools/lib/gkoi-tools.sh) and the three checks that follow the control plane ----------
H="$W/home/gkoi-infra"; mkdir -p "$H/tools/lib" "$H/envs/prod2" "$W/home/scripts/session-tools"
cp "$TOOLS/lib/gkoi-tools.sh" "$H/tools/lib/"
cp "$TOOLS/site-roles-door-check" "$TOOLS/site-roles-rollout-check" "$TOOLS/site-roles-worker-check" "$H/tools/"
cat > "$W/home/scripts/session-tools/prod-psql.sh" <<'SH'
#!/usr/bin/env bash
printf '%s prod-psql\n' "${PROD_PSQL_REGION:-unset}" >> "$FAKE_REGIONS"
printf 'all|true|1\nworker|false|1\n'
SH
chmod +x "$W/home/scripts/session-tools/prod-psql.sh"
home_file() { if [ "$1" = - ]; then rm -f "$H/envs/prod2/control-home.json"; else printf '%s\n' "$1" > "$H/envs/prod2/control-home.json"; fi; }
IN() { # <override | -> <command…>: in the fixture layout
  local o="$1"; shift
  if [ "$o" = - ]; then env -u GKOI_HOME_REGION -u GKOI_WORKSPACE GKOI_AWS="$D/fake-aws" FAKE_REGIONS="$W/regions" "$@" 2>&1
  else env -u GKOI_WORKSPACE GKOI_HOME_REGION="$o" GKOI_AWS="$D/fake-aws" FAKE_REGIONS="$W/regions" "$@" 2>&1; fi
}
regions() { # <name> <control-home.json content | -> <override | -> <want home region>
  local out rc got want c
  home_file "$2"
  out="$(IN "$3" bash -euc '. "$1"; echo "$GKOI_BUILD_REGION $GKOI_REGION $AWS_DEFAULT_REGION $GKOI_HOME_REGION"' _ "$H/tools/lib/gkoi-tools.sh")"
  if [ "$out" = "us-west-2 us-west-2 us-west-2 $4" ]; then ok "$1: build us-west-2 (the default of every tool), home $4"; else bad "$1: want build us-west-2, home $4" "$out"; fi
  # shellcheck disable=SC2086  # the tool's arguments and the wanted services are words
  for c in "site-roles-door-check put-secret --dry-run|secretsmanager" "site-roles-rollout-check cms-worker|ecs" \
           "site-roles-worker-check before-d --db|ecs logs prod-psql"; do
    : > "$W/regions"
    out="$(IN "$3" "$H/tools/"${c%%|*})"; rc=$?
    got="$(sort -u "$W/regions" | tr '\n' ',')"; want="$(printf "$4 %s\n" ${c#*|} | tr '\n' ',')"
    if [ "$rc" = 0 ] && [ "$got" = "$want" ]; then ok "$1: ${c%%|*} → every call in $4"; else bad "$1: ${c%%|*} → rc $rc, calls '$got' (want '$want')" "$out"; fi
  done
}
regions "no control-home.json" - - us-west-2
regions "home usw2" '{"home":"usw2","idle_boot":[],"hold":[]}' - us-west-2
regions "a file that does not parse" '{"home":' - us-west-2
regions "home use1" '{"home":"use1","idle_boot":[],"hold":[]}' - us-east-1
regions "GKOI_HOME_REGION over the file" '{"home":"use1","idle_boot":[],"hold":[]}' us-west-2 us-west-2
home_file '{"home":"euc1"}'; : > "$W/regions"
out="$(IN - "$H/tools/site-roles-rollout-check" cms-worker)"; expect_rc "an unknown home → a control-plane check refuses" 1 $? "must be usw2 or use1" "$out"
if [ -s "$W/regions" ]; then bad "an unknown home: no AWS call" "$(cat "$W/regions")"; else ok "an unknown home: no AWS call"; fi
out="$(IN - bash -euc '. "$1"; echo "$AWS_DEFAULT_REGION"' _ "$H/tools/lib/gkoi-tools.sh")"; expect_rc "an unknown home does not stop a build tool" 0 $? us-west-2 "$out"

# The real vendored file matches its record and the site checkout's commit it names, when that checkout is here.
REAL="$TOOLS/../envs/prod2/va-edge-alb/site-roles"
if [ -s "$REAL/service-paths.json" ] && [ "$(jq -r .sha256 "$REAL/source.json")" = "$(sha256sum "$REAL/service-paths.json" | cut -d' ' -f1)" ]; then ok "the committed vendored list matches source.json"; else bad "the committed vendored list does not match source.json"; fi

echo "$((n - fails)) passed, $fails failed"
[ "$fails" = 0 ]
