#!/usr/bin/env bash
# unchanged-at-usw2.sh [git-ref] — the proof that control-home.json's lock changes NOTHING here while home = usw2
# (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B7). It plans envs/prod2/compute twice with the same mocked inputs (those of
# control-home.tftest.hcl; no AWS call, no state): as it is in <git-ref> (default HEAD; give the commit before the lock
# once that is committed) and as it is in the working tree. Compared: every planned attribute of every resource (child
# modules included), every output, every statement of the task roles' policies, every container definition.
#   home = usw2   must be identical → "IDENTICAL", exit 0; else the differences, exit 1.
#   home = use1   is then shown for information: what the lock changes.
# Needs docker, git, jq. The work folder is a new one under $TMPDIR and is left there. Delete with this stack.
set -euo pipefail

ref="${1:-HEAD}"
image="hashicorp/terraform:1.9.8"
repo="$(cd "$(dirname "${BASH_SOURCE[0]}")" && git rev-parse --show-toplevel)"
stack="envs/prod2/compute"
work="$(mktemp -d "${TMPDIR:-/tmp}/compute-unchanged.XXXXXX")"
cache="$HOME/.cache/gkoi/tf-plugin-cache"
mkdir -p "$cache" "$work/before" "$work/after"

git -C "$repo" archive "$ref" envs/prod2 modules | tar -x -C "$work/before"
tar -c -C "$repo" --exclude=.terraform envs/prod2 modules | tar -x -C "$work/after"

# A plan does not show what a policy document or a container definition says (mocked, or unknown until applied): one more
# output, in the two throwaway copies only, does.
for side in before after; do
  cat > "$work/$side/$stack/zz-proof.tf" << 'EOF'
output "zz_proof" {
  value = {
    policy_engine = [for s in data.aws_iam_policy_document.engine.statement : { sid = s.sid, effect = s.effect, actions = sort(s.actions), resources = sort(s.resources), condition = s.condition }]
    policy_fm     = [for s in data.aws_iam_policy_document.fm.statement : { sid = s.sid, effect = s.effect, actions = sort(s.actions), resources = sort(s.resources), condition = s.condition }]
    policy_cms    = [for s in data.aws_iam_policy_document.cms.statement : { sid = s.sid, effect = s.effect, actions = sort(s.actions), resources = sort(s.resources), condition = s.condition }]
    containers = {
      cms           = jsondecode(local.cms_frontend_containers_json)
      cms_api       = local.cms_web_containers.api
      cms_worker    = local.cms_worker_server
      engine_api    = local.engine_api
      engine_edge   = local.engine_edge
      engine_worker = local.engine_worker
      fm_api        = local.fm_api
      fm_worker     = local.fm_worker
      migrate       = { for k, t in local.migrate_tasks : k => t.container }
    }
  }
}
EOF
done

# The mocks are control-home.tftest.hcl's, up to its variables; $3 is a variable the old side does not know.
write_test() { # <side> <file name> <extra variable line>
  {
    sed '/^variables {/,$d' "$repo/$stack/tests/control-home.tftest.hcl"
    printf 'variables {\n  %s\n  cms_split = true\n  cms_frontend_role = "frontend"\n  cms_size = { cpu = 2048, memory = 4096 }\n' "$3"
    printf '  cms_worker_capacity = { min = 1, max = 1 }\n}\n'
    printf 'run "planned" {\n  command = plan\n}\nrun "applied" {\n  command = apply\n}\n'
  } > "$work/$1/$stack/tests/$2.tftest.hcl"
}
write_test before zz-usw2 ""
write_test after zz-usw2 'control_home = "usw2"'
write_test after zz-use1 'control_home = "use1"'

plan() { # <side> <file name> <out>
  mkdir -p "$work/$1/.tfdata"
  timeout 600 docker run --rm --cpuset-cpus=2-19 --user "$(id -u):$(id -g)" --entrypoint sh \
    -e TF_DATA_DIR=/w/.tfdata -e TF_PLUGIN_CACHE_DIR=/cache -e HOME=/w/.tfdata \
    -v "$work/$1":/w -v "$cache":/cache -w "/w/$stack" "$image" \
    -c "terraform init -backend=false -lockfile=readonly >/dev/null && terraform test -json -verbose -filter=tests/$2.tftest.hcl" \
    > "$work/$3.log" || { echo "the plan of $1 ($2) failed: $work/$3.log" >&2; exit 2; }
  # One line per resource, output, policy statement and container.
  {
    jq -rS 'select(.type == "test_plan") | .test_plan
      | (.resource_changes[] | select(.mode == "managed") | "\(.address) \({actions: .change.actions, after: .change.after, unknown: .change.after_unknown} | tojson)"),
        (.output_changes // {} | to_entries[] | select(.key != "zz_proof") | "output.\(.key) \(.value | tojson)")' "$work/$3.log"
    jq -rS 'select(.type == "test_state") | .test_state.outputs.zz_proof.value
      | (to_entries[] | select(.key | startswith("policy_")) | .key as $p | .value[] | "\($p).\(.sid) \(tojson)"),
        (.containers | to_entries[] | "container.\(.key) \(.value | tojson)")' "$work/$3.log"
  } | sort > "$work/$3.txt"
  if ! grep -q '^module\.' "$work/$3.txt" || ! grep -q '^policy_engine\.VodObjects ' "$work/$3.txt" || ! grep -q '^container\.cms ' "$work/$3.txt"; then
    echo "nothing to compare in $work/$3.log" >&2
    exit 2
  fi
}
plan before zz-usw2 before
plan after zz-usw2 usw2
plan after zz-use1 use1

echo "compared: $(grep -vc '^policy_\|^container\.\|^output\.' "$work/before.txt") resources, $(grep -c '^output\.' "$work/before.txt") outputs, $(grep -c '^policy_' "$work/before.txt") policy statements, $(grep -c '^container\.' "$work/before.txt") container sets ($work)"
rc=0
if diff "$work/before.txt" "$work/usw2.txt" > "$work/usw2.diff"; then
  echo "home = usw2: IDENTICAL to $ref"
else
  rc=1
  echo "home = usw2: NOT identical to $ref:"
  cat "$work/usw2.diff"
fi
echo "home = use1 changes:"
diff "$work/before.txt" "$work/use1.txt" > "$work/use1.diff" || true
sed -n 's/^> \([^ ]*\) .*/  \1/p' "$work/use1.diff"
exit "$rc"
