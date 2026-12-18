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
S="$W/site"
git init -q -b main "$S"
gc() { git -C "$S" -c user.name=t -c user.email=t@t commit -q -m "$1"; git -C "$S" rev-parse HEAD; }
mkdir -p "$S/apps/server/src/views" "$S/apps/server/src/lib" "$S/apps/server/src/db/migrations" "$S/packages/theme-aisolver" "$S/infra/roles" "$S/packages/labs/src/migrations"
echo a > "$S/apps/server/src/views/home.ts"; echo a > "$S/apps/server/src/lib/x.ts"; echo '{}' > "$S/infra/roles/service-paths.json"
git -C "$S" add -A; C0="$(gc base)"
echo b > "$S/packages/theme-aisolver/site.css"; echo b > "$S/apps/server/src/views/home.ts"; echo b > "$S/docs.md"
git -C "$S" add -A; C_PAGE="$(gc page)"
echo c > "$S/apps/server/src/lib/x.ts"; git -C "$S" add -A; C_LIB="$(gc lib)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side
echo m > "$S/apps/server/src/db/migrations/999_x.sql"; git -C "$S" add -A; C_MIG="$(gc mig)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side2
echo m > "$S/packages/labs/src/migrations/0001.ts"; git -C "$S" add -A; C_MIG2="$(gc mig2)"
git -C "$S" checkout -q "$C0"; git -C "$S" checkout -q -b side3
echo '{"api":[]}' > "$S/infra/roles/service-paths.json"; git -C "$S" add -A; C_ROLES="$(gc roles)"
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
if jq -e --arg c "$C_PAGE" '.tag == "gkoi-2" and ([.roles[] | .commit == $c and .images["cms-server"].digest == "sha256:\("0" * 62)20"] | all) and (.roles | keys == ["api", "frontend", "worker"])' "$W/all.json" >/dev/null; then
  ok "a full release moves every role to the new build"
else bad "a full release moves every role" "$(cat "$W/all.json")"; fi
site_roles_pins "$W/rel0.json" "$W/new.json" frontend > "$W/fe.json"
if jq -e --arg c0 "$C0" --arg c "$C_PAGE" '.tag == "gkoi-2" and .roles.frontend.commit == $c and .roles.api.commit == $c0 and .roles.worker.commit == $c0 and .roles.api.images["cms-server"].digest == "sha256:\("0" * 62)10" and .roles.frontend.images["cms-nginx"].digest == "sha256:\("0" * 62)21"' "$W/fe.json" >/dev/null; then
  ok "--only frontend from a file without roles: the front end moves, api + worker keep the old top level"
else bad "--only frontend from a file without roles" "$(cat "$W/fe.json")"; fi
img gkoi-3 "$C_PAGE" 30 > "$W/new3.json"
site_roles_pins "$W/fe.json" "$W/new3.json" api > "$W/api.json"
if jq -e --arg c0 "$C0" '.roles.api.tag == "gkoi-3" and .roles.frontend.tag == "gkoi-2" and .roles.worker.tag == "gkoi-1" and .roles.worker.commit == $c0' "$W/api.json" >/dev/null; then
  ok "--only api keeps the front end's and the worker's existing pins"
else bad "--only api keeps the other pins" "$(cat "$W/api.json")"; fi
if jq -e '[.roles[].images | keys == ["cms-nginx", "cms-server"]] | all' "$W/api.json" >/dev/null; then ok "a pin carries exactly the server + sidecar images (deployed as a pair)"; else bad "pin images"; fi

# ---------- site_roles_only_check ----------
out="$(site_roles_only_check "$S" frontend "$C_PAGE" "$W/rel0.json" 2>&1)"; expect_rc "page-only diff (theme, views, docs) → frontend allowed" 0 $?
out="$(site_roles_only_check "$S" frontend "$C_LIB" "$W/rel0.json" 2>&1)"; expect_rc "lib/ change → frontend refused" 1 $? "apps/server/src/lib/x.ts — not a page file" "$out"
out="$(site_roles_only_check "$S" api "$C_LIB" "$W/rel0.json" 2>&1)"; expect_rc "lib/ change → api-only allowed (no allow-list for api)" 0 $?
out="$(site_roles_only_check "$S" frontend "$C_MIG" "$W/rel0.json" 2>&1)"; expect_rc "a server migration → frontend refused" 1 $? "a MIGRATION" "$out"
out="$(site_roles_only_check "$S" worker "$C_MIG2" "$W/rel0.json" 2>&1)"; expect_rc "a module migration → worker refused too" 1 $? "packages/labs/src/migrations/0001.ts — a MIGRATION" "$out"
out="$(site_roles_only_check "$S" api "$C_ROLES" "$W/rel0.json" 2>&1)"; expect_rc "infra/roles change → api refused" 1 $? "the route / api path contract" "$out"
# the other roles must run an ANCESTOR of the new commit
img gkoi-x "$C_MIG" 40 > "$W/relmig.json"
out="$(site_roles_only_check "$S" frontend "$C_PAGE" "$W/relmig.json" 2>&1)"; expect_rc "the other roles' commit is not an ancestor → refused" 1 $? "not an ancestor" "$out"
# the diff is against EACH other role's pin: api at C_PAGE, worker still at C0 → lib/ change vs worker is refused for api-only? (api moving: vs frontend + worker)
site_roles_pins "$W/rel0.json" "$W/new.json" frontend > "$W/fe2.json"   # frontend @ C_PAGE, api + worker @ C0
out="$(site_roles_only_check "$S" frontend "$C_LIB" "$W/fe2.json" 2>&1)"; expect_rc "page-only after a page-only: still vs api/worker's C0 → lib/ refused" 1 $? "vs api @" "$out"
out="$(site_roles_only_check "$S" frontend "$C_PAGE" /nonexistent.json 2>&1)"; expect_rc "no release file → refused" 1 $? "first release" "$out"
out="$(site_roles_only_check "$S" web "$C_PAGE" "$W/rel0.json" 2>&1)"; expect_rc "unknown role → refused" 1 $? "unknown role" "$out"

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
out="$(GR mikaido gkoi-2099.01.01-1 --only api --dry-run)"; expect_rc "--only on another repo → refused" 1 $? "--only is for aisolver-www" "$out"

# ---------- site-roles-paths-check ----------
mkdir -p "$W/pc/gkoi-infra/tools/lib" "$W/pc/gkoi-infra/envs/prod2/edge-alb/site-roles"
cp "$TOOLS/site-roles-paths-check" "$W/pc/gkoi-infra/tools/"; cp "$TOOLS/lib/gkoi-tools.sh" "$W/pc/gkoi-infra/tools/lib/"
V="$W/pc/gkoi-infra/envs/prod2/edge-alb/site-roles"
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
out="$(PC check HEAD)"; expect_rc "check against HEAD → differs" 1 $? "DIFFERS" "$out"
echo ' ' >> "$V/service-paths.json"
out="$(PC check "$P1")"; expect_rc "a hand edit of the vendored file → exit 3" 3 $? "changed by hand" "$out"
out="$(PC update)"; expect_rc "update without a ref → refused" 1 $? "needs a <ref>" "$out"

# The real vendored file matches its record and the site checkout's commit it names, when that checkout is here.
REAL="$TOOLS/../envs/prod2/edge-alb/site-roles"
if [ "$(jq -r .sha256 "$REAL/source.json")" = "$(sha256sum "$REAL/service-paths.json" | cut -d' ' -f1)" ]; then ok "the committed vendored list matches source.json"; else bad "the committed vendored list does not match source.json"; fi

echo "$((n - fails)) passed, $fails failed"
[ "$fails" = 0 ]
