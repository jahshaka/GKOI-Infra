"""The test store of tools/tests/move-secrets: `fixture.py <command> <state file> …`.

  init <repo> <bin>        a fresh state: every us-west-2 secret with a made-up value (awkward ones included), the five
                           never-injected ones empty, us-east-1 all empty but the three new valkey secrets
  set <python statement>   change the state (S = state, W = us-west-2 store, E = us-east-1 store)
  facts                    print whether us-east-1 now holds exactly what the move promises, and the number of writes
  leaks <file>             print how many of the state's values appear in <file> or in a task's log (parts of 12+ characters)
  names <repo>             compare names.json with the stacks that own the us-west-2 secrets
"""
import json
import re
import sys

MARK = "SEKRET"
EMPTY = ["cms/COMMERCE_PAYOUT_KEY", "cms/SMTP_PASS", "engine/TWITCH_CLIENT_SECRET", "engine/GOOGLE_CLIENT_SECRET", "engine/KICK_CLIENT_SECRET"]
AWKWARD = {
    "gkoi/prod2/cms/APP_API_SECRET": MARK + "-trailing-newline\n",
    "gkoi/prod2/cms/LABS_SUB_KEY": MARK + "-two-newlines\n\n",
    "gkoi/prod2/engine/VAULT_MASTER_KEY": MARK + "-quotes \" ' \\ $(id) `id` %s\ttab",
    "gkoi/prod2/fm/CDN_PRIVATE_KEY_B64": "\n".join([MARK + "-line-%d" % i for i in range(4)]) + "\r\n",
    "gkoi/prod2/stats/FORWARD_KEY": MARK + "-ünïcode-€-日本",
    "gkoi/prod2/game/results-key": "  " + MARK + "-spaces  ",
}
DB = {"cms": "/3", "engine": "/0", "fm": ""}


def old_url(p):
    return f"rediss://:{MARK}old{p}token@master.old-{p}.x.usw2.cache.amazonaws.com:6379"


def new_url(p):
    return f"rediss://:{MARK}new{p}token@master.new-{p}.x.use1.cache.amazonaws.com:6379"


def init(repo, bindir):
    names = json.load(open(f"{repo}/envs/prod2/va-secrets/names.json"))
    every = [n for g in names["groups"].values() for n in g]
    west = {n: AWKWARD.get(n, f"{MARK}-{n}-0123456789") for n in every}
    for n in EMPTY:
        west["gkoi/prod2/" + n] = None
    east = {n: None for n in every + list(names["temporary"])}
    for n, v in names["built"].items():
        p = v.split("/")[2]
        west[n] = old_url(p) + DB[p]
        # as modules/product-store writes it: jsonencode, keys in order
        east[v] = json.dumps({"auth_token": f"{MARK}new{p}token", "host": f"master.new-{p}.x.use1.cache.amazonaws.com",
                              "port": 6379, "tls": True, "url": new_url(p)}, separators=(",", ":"))
    return {
        "names": names, "bin": bindir, "script": f"{repo}/envs/prod2/va-secrets/scripts/copy-secrets.sh",
        "secrets": {"us-west-2": west, "us-east-1": east},
        "run_config": {"home": "usw2", "target_region": "us-east-1", "cluster_arn": "arn:aws:ecs:us-east-1:1:cluster/gkoi-prod2",
                       "log_group": "/gkoi/prod2/ecs/move-secrets", "families": {g: "gkoi-prod2-move-secrets-" + g for g in names["groups"]},
                       "subnets": ["subnet-1"], "security_group": "sg-1"},
        "task_env": {"CONTROL_HOME": "usw2", "TARGET_REGION": "us-east-1"},
        "tasks": {}, "calls": [], "puts": [], "denied": [], "extra_log": [], "put_adds": "", "put_quotes_value": False,
    }


def facts(S):
    W, E, names = S["secrets"]["us-west-2"], S["secrets"]["us-east-1"], S["names"]
    want = {n: W[n] for g in names["groups"].values() for n in g}
    want.update({t: W[s] for t, s in names["temporary"].items()})
    for n, v in names["built"].items():
        p = v.split("/")[2]
        want[n] = new_url(p) + DB[p]
    wrong = [n for n, v in want.items() if E[n] != v]
    west = [p for p in S["puts"] if not p.startswith("us-east-1 ")]
    return f"wrong={len(wrong)} puts={len(S['puts'])} puts_elsewhere={len(west)} aws_calls={'yes' if S['calls'] else 'no'}"


def leaks(S, text):
    values = [v for r in S["secrets"].values() for v in r.values() if v]
    parts = {part.strip() for v in values for part in v.splitlines() if len(part.strip()) >= 12}
    # what the tasks themselves logged counts too: the tool hides it, CloudWatch keeps it
    text += "\n".join(m for t in S["tasks"].values() for m in t["log"] if m not in S["extra_log"])
    return sum(p in text for p in parts) + text.count(MARK)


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
    compute, stack = read("compute/variables.tf"), read("stats/stack/main.tf")
    stats, edge, media, game = read("stats/variables.tf"), read("edge-alb/variables.tf"), read("media/variables.tf"), read("game/variables.tf")
    want = {}
    secrets = block(compute, 'variable "secrets"')
    for app in re.findall(r"^\s{4}(\w+) = \[", secrets, re.M):
        want[app] = {f"gkoi/prod2/{app}/{s}" for s in re.findall(r'"([A-Z0-9_]+)"', block(secrets, f"    {app} = ["))}
    fixed = re.findall(r'"([A-Z_]+)"', block(stack[stack.index("secret_names = concat("):], "["))
    regions = re.findall(r'"([a-z0-9]+)"', re.search(r"default\s*=\s*(\[.*\])", block(stats, 'variable "statd_regions"')).group(1))
    staged = re.search(r"default\s*=\s*(\[.*?\])", block(stats, 'variable "statd_regions_staged"')).group(1)
    regions += re.findall(r'"([a-z0-9]+)"', staged)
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
    # Whoever creates a secret in a stack not read above would be missed: the creators are these and no others.
    import glob
    makers = {f[len(P) + 1:] for f in glob.glob(f"{P}/**/*.tf", recursive=True)
              if "/.terraform/" not in f and "/va-" not in f and re.search(r'^resource "aws_secretsmanager_secret"', open(f).read(), re.M)}
    known = {"compute/main.tf", "stats/stack/main.tf", "edge-alb/main.tf", "edge-alb/site-roles.tf", "game/main.tf"}
    if makers != known:
        bad += 1
        print(f"stacks that create secrets: {sorted(makers)}")
    total = sum(map(len, J["groups"].values()))
    print(f"names: {total} in names.json, {bad} difference(s) with the code")
    return bad == 0


if __name__ == "__main__":
    cmd = sys.argv[1]
    if cmd == "names":
        sys.exit(0 if names_check(sys.argv[2]) else 1)
    path = sys.argv[2]
    if cmd == "init":
        json.dump(init(sys.argv[3], sys.argv[4]), open(path, "w"))
        sys.exit(0)
    S = json.load(open(path))
    if cmd == "set":
        exec(sys.argv[3], {"S": S, "W": S["secrets"]["us-west-2"], "E": S["secrets"]["us-east-1"], "old_url": old_url, "new_url": new_url})
        json.dump(S, open(path, "w"))
    elif cmd == "facts":
        print(facts(S))
    elif cmd == "leaks":
        print(leaks(S, open(sys.argv[3]).read()))
