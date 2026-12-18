# shellcheck shell=bash
# tools/lib/site-roles.sh: the website's per-SERVICE release pins (GKOIBuilder SPEC-SITE-ROLES-V1 §6 (5)) — sourced by
# gkoi-release (never run). The site runs as three ECS services from ONE image (compute cms-roles.tf): the front end
# (service cms), the api (cms-api) and the worker (cms-worker). envs/prod2/releases/aisolver-www.json carries, beside
# the last build's top-level fields, which release type wrote it and one pin per role:
#
#   "only": "all" | "frontend",
#   "roles": { "frontend": { "tag", "commit", "images": { "cms-server": {digest, image}, "cms-nginx": {…} } },
#              "api": {…}, "worker": {…} }
#
# compute enforces THE PIN RULE on that file (compute main.tf): "all" = every pin is the top level; "frontend" = the front
# end's pin is the top level and the api's = the worker's. A file without `roles` = every role on the top level.
#
# There are exactly two release types (the spec: PAGE-ONLY moves the front end; anything else moves all three):
#   gkoi-release aisolver-www <tag>                   all three pins → the new build (worker + api roll first)
#   gkoi-release aisolver-www <tag> --only frontend   ONLY the front end's pin; refused (site_roles_only_check) unless
#                                                     the diff from the code the api and the worker run is PAGE-ONLY:
#     - no migration (`…/migrations/…`, `*.sql`) and nothing under infra/roles/ (the route / api path contract);
#     - every changed file is EITHER on the static list tools/lib/site-page-only-paths.txt (the theme package, the admin
#       SPA, docs, tests) OR a file under apps/server/src/views/ that NO api / worker code can reach — computed at the
#       NEW commit by tools/lib/site-views-reached.py (entries: lib/, wire/, the routes/ files naming an api path;
#       imports followed transitively). A view the api or the worker can run is a full release.
# The diff is taken from the api's pinned commit (= the worker's) to the new one; that commit must be an ancestor.

SITE_PAGE_ONLY_PATHS="$(dirname "${BASH_SOURCE[0]}")/site-page-only-paths.txt"
SITE_VIEWS_REACHED="$(dirname "${BASH_SOURCE[0]}")/site-views-reached.py"

# site_roles_only_check <site checkout> <role> <new commit> <release json> — prints every refusal; returns 1 if any.
site_roles_only_check() {
  local dir="$1" role="$2" new="$3" rel="$4" r base files f n=0 bad=0 allow tree reached
  [ "$role" = frontend ] || { echo "--only $role: the only partial release is page-only (--only frontend); anything else releases all three roles"; return 1; }
  [ -r "$rel" ] || { echo "no $rel: the first release of the site moves every role (no --only)"; return 1; }
  allow="$(grep -Ev '^[[:space:]]*(#|$)' "$SITE_PAGE_ONLY_PATHS")" || { echo "no patterns in $SITE_PAGE_ONLY_PATHS"; return 1; }
  # the views the api / worker can run, at the NEW commit
  tree="$(mktemp -d "${TMPDIR:-/tmp}/site-views.XXXXXX")"
  if ! git -C "$dir" archive "$new" apps/server/src infra/roles/service-paths.json | tar -x -C "$tree" \
    || ! reached="$(python3 -I "$SITE_VIEWS_REACHED" "$tree")"; then
    rm -rf "$tree"; echo "cannot compute the views the api / worker reach at $new"; return 1
  fi
  rm -rf "$tree"
  for r in api worker; do
    base="$(jq -r --arg r "$r" '.roles[$r].commit // .commit // empty' "$rel")"
    if [ -z "$base" ]; then echo "$r: no pinned commit in $rel"; bad=1; continue; fi
    if ! git -C "$dir" cat-file -e "$base^{commit}" 2>/dev/null; then echo "$r runs $base, which is not in $dir (fetch it)"; bad=1; continue; fi
    if ! git -C "$dir" merge-base --is-ancestor "$base" "$new"; then
      echo "$r runs $base, which is not an ancestor of $new: --only needs a release that descends from the other roles' code"
      bad=1; continue
    fi
    files="$(git -C "$dir" diff --name-only "$base" "$new")" || { echo "git diff $base $new failed"; bad=1; continue; }
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if [[ "$f" =~ (^|/)migrations/ || "$f" == *.sql ]]; then
        echo "$f — a MIGRATION (vs $r @ ${base:0:12}): a migration releases all three roles"; bad=1; n=$((n + 1))
      elif [[ "$f" == infra/roles/* ]]; then
        echo "$f — the route / api path contract changed (vs $r @ ${base:0:12}): every role + an edge-alb apply"; bad=1; n=$((n + 1))
      elif [[ "$f" == apps/server/src/views/* ]]; then
        if grep -qxF -- "$f" <<<"$reached"; then
          echo "$f — a view the api / worker code reaches (vs $r @ ${base:0:12}): a full release"; bad=1; n=$((n + 1))
        fi
      elif ! grep -Eq -- "$allow" <<<"$f"; then
        echo "$f — not a page file (vs $r @ ${base:0:12}): the api / worker may run it too"; bad=1; n=$((n + 1))
      fi
      if [ "$n" -ge 40 ]; then echo "… (more)"; return 1; fi
    done <<<"$files"
  done
  return "$bad"
}

# site_roles_pins <current release json | /dev/null> <new images.json> <all|frontend> — prints the new release file:
# the new build's fields at the top level (as before), `only` = the release type, `roles` with the moving pin(s) on the
# new build and the others where they were (a file without `roles`: where its top level was).
site_roles_pins() {
  local cur="$1"
  case "$3" in all|frontend) ;; *) echo "site_roles_pins: all or frontend, not '$3'" >&2; return 1 ;; esac
  [ -s "$cur" ] || cur=<(printf '{}')
  jq -S --slurpfile new "$2" --arg only "$3" '
    def pin($x): {tag: $x.tag, commit: $x.commit,
                  images: ($x.images | with_entries(select(.key == "cms-server" or .key == "cms-nginx")))};
    . as $old | $new[0] as $n
    | $n + {only: $only, roles: (["frontend", "api", "worker"]
        | map({key: ., value: (if $only == "all" or $only == . then pin($n) else ($old.roles[.] // pin($old)) end)})
        | from_entries)}
  ' "$cur"
}
