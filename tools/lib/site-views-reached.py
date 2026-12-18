#!/usr/bin/env python3
"""site-views-reached.py <site tree> — print every apps/server/src/views/ file that NON-front-end code can run.

GKOIBuilder SPEC-SITE-ROLES-V1 §6 (5), audit of c5cab21 S2. A page-only release (gkoi-release --only frontend) moves only
the front end's image; a view that the api or the worker also runs would then differ between the roles. This lists the
views those roles can reach, so the release check refuses a page-only release that changes one.

Entries (code the api role or the worker may run): every file under apps/server/src/lib/ and apps/server/src/wire/, and
every apps/server/src/routes/ file that names an api path of the tree's own infra/roles/service-paths.json (its `api`
patterns, the literal part before any wildcard). From the entries every RELATIVE import is followed (static `from '…'`,
side-effect `import '…'`, dynamic `import('…')`; `x.js` → `x.ts`, a directory → its index), transitively — but never
INTO a routes/ file that is not an entry (wire/ mounts the front end's routers too; a process of another role does not
run them) nor into apps/server/src/index.ts. Package imports (@cms/…) are not followed: packages never import the
server's views. Reads files only; prints one path per line (relative to the tree), sorted; exit 2 on a bad tree.
"""
import json
import os
import re
import sys

IMPORT_RE = re.compile(r"""(?:\bfrom\s*|\bimport\s*\(\s*|\bimport\s+)['"](\.{1,2}/[^'"]+)['"]""")
EXTS = (".ts", ".tsx", ".mts", ".js", ".mjs")


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    tree = sys.argv[1]
    src = os.path.join(tree, "apps", "server", "src")
    paths_file = os.path.join(tree, "infra", "roles", "service-paths.json")
    if not os.path.isdir(src) or not os.path.isfile(paths_file):
        print(f"no {src} or {paths_file}", file=sys.stderr)
        return 2
    with open(paths_file, encoding="utf-8") as f:
        api = json.load(f).get("api", [])
    literals = sorted({re.split(r"[*?]", p, maxsplit=1)[0].rstrip("/") for p in api if p.strip("/*?")}, key=len)

    files = set()
    for root, _dirs, names in os.walk(src):
        for n in names:
            if n.endswith(EXTS) and not n.endswith(".d.ts"):
                files.add(os.path.normpath(os.path.join(root, n)))

    def under(p: str, *parts: str) -> bool:
        return p.startswith(os.path.join(src, *parts) + os.sep)

    def text(p: str) -> str:
        with open(p, encoding="utf-8", errors="replace") as f:
            return f.read()

    routes_entries = set()
    for p in files:
        if under(p, "routes"):
            t = text(p)
            if any(("'" + lit) in t or ('"' + lit) in t or ("`" + lit) in t for lit in literals):
                routes_entries.add(p)
    entries = {p for p in files if under(p, "lib") or under(p, "wire")} | routes_entries
    index_ts = {os.path.join(src, "index.ts"), os.path.join(src, "index.js")}

    def resolve(frm: str, spec: str):
        base = os.path.normpath(os.path.join(os.path.dirname(frm), spec))
        cands = [base]
        stem, ext = os.path.splitext(base)
        if ext in (".js", ".mjs"):
            cands += [stem + ".ts", stem + ".tsx", stem + ".mts"]
        cands += [base + e for e in EXTS] + [os.path.join(base, "index" + e) for e in EXTS]
        for c in cands:
            if c in files:
                return c
        return None

    seen = set(entries)
    todo = list(entries)
    while todo:
        p = todo.pop()
        for spec in IMPORT_RE.findall(text(p)):
            q = resolve(p, spec)
            if q is None or q in seen or q in index_ts:
                continue
            if under(q, "routes") and q not in routes_entries:
                continue
            seen.add(q)
            todo.append(q)

    for p in sorted(x for x in seen if under(x, "views")):
        print(os.path.relpath(p, tree))
    return 0


if __name__ == "__main__":
    sys.exit(main())
