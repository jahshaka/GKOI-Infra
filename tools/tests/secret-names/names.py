"""names.py <repo>: compare envs/prod2/va-secrets/names.json with the stacks that look the secrets up (va-compute, va-stats,
va-edge-alb, media, game), both ways. Prints each difference and a last line with the counts; exit 0 = equal.

A name missing from names.json but still looked up = va-secrets would schedule a LIVE secret for deletion."""
import glob
import json
import re
import sys


def block(text, start):
    """The text from `start` to the bracket that closes the first one after it, without # comments."""
    text = re.sub(r"#.*", "", text[text.index(start):])
    i = min(k for k in (text.find("["), text.find("{")) if k >= 0)
    depth = 0
    for j in range(i, len(text)):
        depth += text[j] in "[{"
        depth -= text[j] in "]}"
        if depth == 0:
            return text[i:j + 1]
    raise SystemExit(f"no end of block {start}")


def default_of(text, var):
    return re.search(r'default\s*=\s*"([^"]+)"', block(text, f'variable "{var}"')).group(1)


def names_check(repo):
    P = f"{repo}/envs/prod2"
    read = lambda f: open(f"{P}/{f}").read()
    compute, stack = read("va-compute/variables.tf"), read("va-stats/main.tf")
    stats, edge, media, game = read("va-stats/variables.tf"), read("va-edge-alb/variables.tf"), read("media/variables.tf"), read("game/variables.tf")
    want = {}
    secrets = block(compute, 'variable "secrets"')
    for app in re.findall(r"^\s{4}(\w+) = \[", secrets, re.M):
        want[app] = {f"gkoi/prod2/{app}/{s}" for s in re.findall(r'"([A-Z0-9_]+)"', block(secrets, f"    {app} = ["))}
    fixed = re.findall(r'"([A-Z_]+)"', block(stack[stack.index("secret_names = concat("):], "["))
    regions = re.findall(r'"([a-z0-9]+)"', re.search(r"default\s*=\s*(\[.*\])", block(stats, 'variable "statd_regions"')).group(1))
    want["stats"] = {f"gkoi/prod2/stats/{s}" for s in fixed} | {f"gkoi/prod2/stats/MATCHD_KEY_{r}" for r in regions}
    want["edge-media"] = {default_of(edge, v) for v in ("live_origin_secret_id", "site_origin_secret_name", "site_roles_door_secret_name")}
    want["edge-media"] |= set(re.findall(r'origin_verify_secret\s*=\s*"([^"]+)"', media))
    want["game"] = {default_of(game, v) for v in ("match_server_key_secret", "results_key_secret")}

    J = json.load(open(f"{P}/va-secrets/names.json"))
    bad = 0
    for g in sorted(set(want) | set(J["groups"])):
        have = J["groups"].get(g, [])
        if set(have) != want.get(g) or len(have) != len(set(have)):
            bad += 1
            print(f"{g}: names.json and the code differ: {sorted(set(have) ^ want.get(g, set())) or 'a name twice'}")

    # The secrets of another product a stack looks up by their full name (media reads five of the engine's).
    every = {n for g in J["groups"].values() for n in g}
    full = re.compile(r'"(gkoi/prod2/(?:cms|engine|fm|stats|edge|game)/[A-Za-z0-9_-]*[A-Za-z0-9])"')
    for s in ("va-compute", "va-stats", "va-edge-alb", "media", "game"):
        for f in sorted(glob.glob(f"{P}/{s}/*.tf")):
            lost = sorted(set(full.findall(re.sub(r"(?m)^\s*#.*", "", open(f).read()))) - every)
            if lost:
                bad += 1
                print(f"{f[len(P) + 1:]} looks up what names.json does not hold: {lost}")

    # names.json is the one list of the us-east-1 secrets only while va-secrets alone makes them there.
    makers = {f[len(P) + 1:].split("/")[0] for f in glob.glob(f"{P}/va-*/**/*.tf", recursive=True)
              if "/.terraform/" not in f and re.search(r'^resource "aws_secretsmanager_secret"', open(f).read(), re.M)}
    if makers != {"va-secrets"}:
        bad += 1
        print(f"va-* stacks that create secrets: {sorted(makers)}")
    print(f"names: {len(every)} in names.json, {bad} difference(s) with the code")
    return bad == 0


if __name__ == "__main__":
    sys.exit(0 if names_check(sys.argv[1]) else 1)
