# shellcheck shell=bash
# tools/lib/site-roles.sh: the website's per-SERVICE release pins (GKOIBuilder SPEC-SITE-ROLES-V1 §6 (5)) — sourced by
# gkoi-release (never run). The site runs as three ECS services from ONE image (compute cms-roles.tf): the front end
# (service cms), the api (cms-api) and the worker (cms-worker). envs/prod2/releases/aisolver-www.json carries, beside
# the last build's top-level `images`, one pin per role:
#
#   "roles": { "frontend": { "tag", "commit", "images": { "cms-server": {digest, image}, "cms-nginx": {…} } },
#              "api": {…}, "worker": {…} }
#
# A full release moves all three pins to the new build. `gkoi-release aisolver-www <tag> --only <role>` moves ONE pin
# and keeps the other two where they were — refused (site_roles_only_check) when the code the moving role would run
# differs from what the other roles run in anything but what that release type may change:
#   every --only    no migration (`…/migrations/…`, `*.sql`: a migration releases all three roles, worker + api first —
#                   the site's R9) and no change under infra/roles/ (the generated route → role and api path lists:
#                   moving a path between roles, or adding an api path, needs every role AND an edge-alb apply);
#   --only frontend (a PAGE-ONLY release) additionally: EVERY changed file matches tools/lib/site-page-only-paths.txt
#                   (the theme, the page views and scripts, the admin SPA, docs, tests). Anything else is code the api
#                   or the worker may run too — a full release.
# The diff is taken from EACH other role's pinned commit to the new one, and that commit must be an ancestor of the new
# one (a page-only release is a descendant of what the api and the worker run).

SITE_ROLES="frontend api worker"
SITE_PAGE_ONLY_PATHS="$(dirname "${BASH_SOURCE[0]}")/site-page-only-paths.txt"

# site_roles_only_check <site checkout> <role> <new commit> <release json> — prints every refusal; returns 1 if any.
site_roles_only_check() {
  local dir="$1" role="$2" new="$3" rel="$4" r base files f n=0 bad=0 allow
  case " $SITE_ROLES " in *" $role "*) ;; *) echo "unknown role '$role' (frontend | api | worker)"; return 1 ;; esac
  [ -r "$rel" ] || { echo "no $rel: the first release of the site moves every role (no --only)"; return 1; }
  allow="$(grep -Ev '^[[:space:]]*(#|$)' "$SITE_PAGE_ONLY_PATHS")" || { echo "no patterns in $SITE_PAGE_ONLY_PATHS"; return 1; }
  for r in $SITE_ROLES; do
    [ "$r" = "$role" ] && continue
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
      elif [ "$role" = frontend ] && ! grep -Eq -- "$allow" <<<"$f"; then
        echo "$f — not a page file (vs $r @ ${base:0:12}): the api / worker may run it too"; bad=1; n=$((n + 1))
      fi
      if [ "$n" -ge 40 ]; then echo "… (more)"; return 1; fi
    done <<<"$files"
  done
  return "$bad"
}

# site_roles_pins <current release json | /dev/null> <new images.json> <all|frontend|api|worker> — prints the new release
# file: the new build's fields at the top level (as before), `roles` with the moving pin(s) on the new build and the
# others where they were (a file without `roles`: where its top level was).
site_roles_pins() {
  local cur="$1"
  [ -s "$cur" ] || cur=<(printf '{}')
  jq -S --slurpfile new "$2" --arg only "$3" '
    def pin($x): {tag: $x.tag, commit: $x.commit,
                  images: ($x.images | with_entries(select(.key == "cms-server" or .key == "cms-nginx")))};
    . as $old | $new[0] as $n
    | $n + {roles: (["frontend", "api", "worker"]
        | map({key: ., value: (if $only == "all" or $only == . then pin($n) else ($old.roles[.] // pin($old)) end)})
        | from_entries)}
  ' "$cur"
}
