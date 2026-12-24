# Offline checks of the game stack (mock providers: no AWS call, no state). Every run is a PLAN: an apply run would
# leave the live records (prevent_destroy) in the test state, and every later run that drops them would fail. The one
# apply run (last) manages no live record. Run from envs/prod2/game:
#   docker run --rm --entrypoint sh -v "$PWD/../../..":/w -w /w/envs/prod2/game hashicorp/terraform:1.9 \
#     -c 'terraform init -backend=false -lockfile=readonly >/dev/null && terraform test'

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/use1/ticket-key-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/match-server-key-AbCdEf" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:127214190346:parameter/gkoi/prod2/game/x/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.9", allocation_id = "eipalloc-0123" }
  }
}
mock_provider "aws" {
  alias = "euc1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/use1/ticket-key-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/match-server-key-AbCdEf" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:127214190346:parameter/gkoi/prod2/game/x/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.9", allocation_id = "eipalloc-0123" }
  }
}
mock_provider "aws" {
  alias = "use1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/use1/ticket-key-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/match-server-key-AbCdEf" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:127214190346:parameter/gkoi/prod2/game/x/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.9", allocation_id = "eipalloc-0123" }
  }
}
mock_provider "aws" {
  alias = "apne1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/use1/ticket-key-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/match-server-key-AbCdEf" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:us-west-2:127214190346:parameter/gkoi/prod2/game/x/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.9", allocation_id = "eipalloc-0123" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      regions = {
        usw2  = { cidr = "10.10.0.0/16", vpc_id = "vpc-home", public_subnet_ids = ["subnet-a", "subnet-b"] }
        euc1  = { cidr = "10.20.0.0/16", vpc_id = "vpc-euc1", public_subnet_ids = ["subnet-c", "subnet-d"] }
        use1  = { cidr = "10.30.0.0/16", vpc_id = "vpc-use1", public_subnet_ids = ["subnet-e", "subnet-f"] }
        apne1 = { cidr = "10.40.0.0/16", vpc_id = "vpc-apne1", public_subnet_ids = ["subnet-g", "subnet-h"] }
        apse1 = { cidr = "10.50.0.0/16", vpc_id = "vpc-apse1", public_subnet_ids = ["subnet-i", "subnet-j"] }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.observability
  values = { outputs = { alerts_topic_arns = { usw2 = "arn:aws:sns:us-west-2:127214190346:gkoi-ops-alerts", use1 = "arn:aws:sns:us-east-1:127214190346:gkoi-ops-alerts", apne1 = "arn:aws:sns:ap-northeast-1:127214190346:gkoi-ops-alerts" } } }
}

# Singapore (SPEC-MEDIA-SCALING-V1 §9): its provider, for the runs that turn it on.
mock_provider "aws" {
  alias = "apse1"
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:2222222222222222222222222222222222222222222222222222222222222222" }
  }
  mock_resource "aws_iam_instance_profile" {
    defaults = { arn = "arn:aws:iam::127214190346:instance-profile/gkoi/x" }
  }
  mock_resource "aws_ssm_parameter" {
    defaults = { arn = "arn:aws:ssm:ap-southeast-1:127214190346:parameter/gkoi/prod2/game/apse1/config" }
  }
  mock_resource "aws_launch_template" {
    defaults = { id = "lt-0123456789abcdef0", latest_version = 1 }
  }
  mock_resource "aws_eip" {
    defaults = { public_ip = "198.51.100.10", allocation_id = "eipalloc-0789" }
  }
}

# The secrets the boxes read (us-east-1, the va-secrets stack's), each with its OWN ARN, so a test can tell them apart.
override_data {
  target = data.aws_secretsmanager_secret.match_server_key
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/game/match-server-key-Mm1111" }
}
override_data {
  target = data.aws_secretsmanager_secret.results_key
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/game/results-key-Rr1111" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key["usw2"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_usw2-Aa1111" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key["euc1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_euc1-Bb2222" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key["use1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_use1-Cc3333" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key["apne1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apne1-Dd4444" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key["apse1"]
  values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apse1-Ee5555" }
}

# The old us-west-2 pair and stats keys: in the box roles until SPEC-PROD-OREGON-REMOVAL-V1 B3, in no box config.
override_resource {
  target = aws_secretsmanager_secret.match_server_key
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/match-server-key-Mm9999" }
}
override_resource {
  target = aws_secretsmanager_secret.results_key
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/results-key-Rr9999" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key_usw2["usw2"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_usw2-Aa9999" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key_usw2["euc1"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_euc1-Bb9999" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key_usw2["use1"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_use1-Cc9999" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key_usw2["apne1"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apne1-Dd9999" }
}
override_data {
  target = data.aws_secretsmanager_secret.stats_key_usw2["apse1"]
  values = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apse1-Ee9999" }
}

variables {
  warroom_release_file  = "tests/warroom-game.fixture.json"
  warroom_tool_override = { s3_key = "warroom-game/tool/0123456789abcdef0123456789abcdef01234567.zip", sha256 = "4444444444444444444444444444444444444444444444444444444444444444", commit = "0123456789abcdef0123456789abcdef01234567" }
}

# The defaults (2026-11-11; apse1 2026-12-12): usw2 + euc1 + use1 + apne1 + apse1, every box on its LIVE names and owning
# the live records; the snap-free tool zip for Tokyo ONLY — the others keep the release's own tool (their configs unchanged).
run "default_five_regions" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = length(module.box_usw2) == 1 && length(module.box_euc1) == 1 && length(module.box_use1) == 1 && length(module.box_apne1) == 1 && length(module.box_apse1) == 1
    error_message = "five boxes"
  }
  assert {
    condition     = local.config.apne1.region == "ap-northeast-1" && local.config.apne1.warroom_env == "beta-apne1" && local.config.apne1.matchd_host == "game-apne1.gkoi.com" && local.config.apne1.gateway_host == "gw-apne1.gkoi.com"
    error_message = "Tokyo on its live names"
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1"] : jsonencode(local.live_records[k]) == jsonencode(["game-${k}.gkoi.com", "gw-${k}.gkoi.com"])])
    error_message = "every region owns its two live records"
  }
  assert {
    condition     = length(module.box_apne1[0].records) == 4
    error_message = "apne1: the two rehearsal + the two live records"
  }
  assert {
    condition     = jsonencode(local.acme_names.apne1) == jsonencode(["game-apne1-p2.gkoi.com", "gw-apne1-p2.gkoi.com", "game-apne1.gkoi.com", "gw-apne1.gkoi.com"])
    error_message = "DNS-01 names: both sets"
  }
  assert {
    condition     = local.config.apne1.image.ref == "127214190346.dkr.ecr.ap-northeast-1.amazonaws.com/gkoi/warroom-game@sha256:2222222222222222222222222222222222222222222222222222222222222222" && local.config.apne1.image.tag == "1.0.15.3.3-h6"
    error_message = "image from the region's replica, by digest"
  }
  assert {
    condition     = local.config.apne1.tool.s3_key == "warroom-game/tool/0123456789abcdef0123456789abcdef01234567.zip" && local.config.apne1.tool.commit == "0123456789abcdef0123456789abcdef01234567"
    error_message = "Tokyo runs the snap-free tool zip"
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1"] : local.config[k].tool.s3_key == "warroom-game/1.0.15.3.3-h6/source.zip" && local.config[k].tool.sha256 == "3333333333333333333333333333333333333333333333333333333333333333"])
    error_message = "the live three keep the release's own tool (unchanged configs)"
  }
  assert {
    # < 10000 (was 4000 until 2026-12-12: the boot re-runs + give-up path); EC2's hard cap is 16 KiB before base64
    condition     = length(local.user_data.apne1) < 10000 && strcontains(local.user_data.apne1, "/gkoi/prod2/game/apne1/config")
    error_message = "user data"
  }
  assert {
    condition     = contains(keys(local.bundle_sha), "game-bootstrap.sh") && !contains(keys(local.bundle_sha), "user-data.sh.tftpl")
    error_message = "bundle"
  }
  assert {
    condition     = output.boxes.apne1.cms_hosts.matchd == "https://game-apne1.gkoi.com:9443" && output.boxes.apne1.cms_hosts.gateway == "https://gw-apne1.gkoi.com:8443"
    error_message = "CMS hosts entry"
  }
}

run "tokyo_without_snap_free_tool" {
  command = plan
  variables {
    warroom_tool_override  = null
    release_tool_snap_free = false
  }
  expect_failures = [terraform_data.preflight]
}

run "tokyo_override_scoped_elsewhere" {
  command = plan
  variables {
    warroom_tool_override_regions = ["use1"]
    release_tool_snap_free        = false
  }
  expect_failures = [terraform_data.preflight]
}

run "tokyo_release_tool_snap_free" {
  command = plan
  variables {
    warroom_tool_override  = null
    release_tool_snap_free = true
  }
  assert {
    condition     = local.config.apne1.tool.s3_key == "warroom-game/1.0.15.3.3-h6/source.zip"
    error_message = "a snap-free release tool needs no override"
  }
}

run "override_regions_must_be_enabled" {
  command = plan
  variables {
    game_regions                  = { use1 = { enabled = true } }
    warroom_tool_override_regions = ["apne1"]
  }
  expect_failures = [terraform_data.preflight]
}

run "no_release_record" {
  command = plan
  variables {
    warroom_release_file = "tests/does-not-exist.json"
  }
  expect_failures = [terraform_data.preflight]
}

run "rehearsal_names" {
  command = plan
  variables {
    game_regions = { use1 = { enabled = true } }
  }
  assert {
    condition     = local.config.use1.matchd_host == "game-use1-p2.gkoi.com" && local.config.use1.gateway_host == "gw-use1-p2.gkoi.com" && length(local.live_records.use1) == 0
    error_message = "rehearsal names, no live records"
  }
  assert {
    condition     = output.boxes.use1.cms_hosts.matchd == "https://game-use1-p2.gkoi.com:9443"
    error_message = "CMS hosts entry (rehearsal)"
  }
}

run "serve_live_names_only" {
  command = plan
  variables {
    game_regions = { use1 = { enabled = true, serve_live_names = true } }
  }
  assert {
    condition     = local.config.use1.matchd_host == "game-use1.gkoi.com" && length(local.live_records.use1) == 0
    error_message = "serving the live names, records untouched"
  }
}

run "live_records_need_live_names" {
  command = plan
  variables {
    game_regions = { usw2 = { enabled = true, manage_live_records = true } }
  }
  expect_failures = [var.game_regions]
}

run "max_one_box" {
  command = plan
  variables {
    game_regions = { use1 = { enabled = true, max_size = 2 } }
  }
  expect_failures = [var.game_regions]
}

run "ticket_secret_and_tool_override_everywhere" {
  command = plan
  variables {
    game_regions = { use1 = { enabled = true, ticket_key_secret = "gkoi/prod2/game/use1/ticket-key", cpu_credits = "unlimited" } }
  }
  assert {
    condition     = local.config.use1.secrets.ticket_key == "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/game/use1/ticket-key-AbCdEf"
    error_message = "ticket secret"
  }
  assert {
    condition     = local.config.use1.tool.s3_key == "warroom-game/tool/0123456789abcdef0123456789abcdef01234567.zip"
    error_message = "override regions null = every enabled region"
  }
}

run "tool_override_outside_prefix" {
  command = plan
  variables {
    warroom_tool_override = { s3_key = "other/x.zip", sha256 = "4444444444444444444444444444444444444444444444444444444444444444", commit = "0123456789abcdef0123456789abcdef01234567" }
  }
  expect_failures = [var.warroom_tool_override]
}

# matchd's statistics push key: each box's config names, and its role may read (secret_arns = the OwnSecrets statement's
# resources), ONLY its own region's gkoi/prod2/stats/MATCHD_KEY_<k> — never another region's.
run "stats_key_own_region_only" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1", "apse1"] : can(regex("^arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_${k}-[A-Za-z0-9]{6}$", local.config[k].secrets.stats_key))])
    error_message = "every box config names its own region's MATCHD_KEY (us-east-1)"
  }
}

# Every box reads its secrets in us-east-1: the region it asks and every ARN in its config; no us-west-2 secret is named.
run "secrets_read_in_us_east_1" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1", "apse1"] : local.config[k].secrets_region == "us-east-1"])
    error_message = "secrets_region is us-east-1 for every box"
  }
  assert {
    condition = alltrue([for k in ["usw2", "euc1", "use1", "apne1", "apse1"] :
      local.config[k].secrets.match_server_key == "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/game/match-server-key-Mm1111" &&
      local.config[k].secrets.results_key == "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/game/results-key-Rr1111"
    ])
    error_message = "the match-server and results keys by their us-east-1 ARNs"
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1", "apse1"] : !strcontains(jsonencode(local.config[k].secrets), "us-west-2")])
    error_message = "no box config names a us-west-2 secret"
  }
}

run "stats_key_off" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
    stats_key_secret_prefix       = ""
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1"] : local.config[k].secrets.stats_key == null]) && length(data.aws_secretsmanager_secret.stats_key) == 0 && length(data.aws_secretsmanager_secret.stats_key_usw2) == 0
    error_message = "prefix \"\" = no stats key anywhere (config null, no lookup)"
  }
}

# The box side (box/game-bootstrap.sh, shipped in the bundle): the file at the path matchd 0.14.0's config reads, 0600 +
# the runtime uid through install_secret_file, the spool made, never "pending", and the key in the restart fingerprint.
run "stats_key_bootstrap_lines" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "want_key=\"/run/secrets/warroom/stats-push-$key.key\"; want_spool=\"/var/lib/warroom/statd-spool-$key\"")
    error_message = "the key + spool paths of ops/warroom-game/config/matchd.beta-<k>.json analytics.push"
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "printf '%s' \"$val\" > \"$tmp\"; install_secret_file \"$tmp\" \"stats-push-$key.key\" || true")
    error_message = "written like the other keys: no newline added, install_secret_file (0600, the runtime uid)"
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "[[ \"$val\" =~ ^[0-9a-fA-F]{64}$ ]]")
    error_message = "only a 64-hex value is installed"
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "install -d -m 0700 -o \"$(env_get WARROOM_RUNTIME_UID)\" -g \"$(env_get WARROOM_RUNTIME_UID)\" \"$spool\"")
    error_message = "the spool dir made on the data dir, the runtime uid's, 0700"
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "\"$dir/stats-push-$(cfg .key).key\" 2>/dev/null")
    error_message = "the stats key is in the restart fingerprint"
  }
  assert {
    condition     = strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "  phase_secrets_stats \"$tmp\"\n")
    error_message = "phase_secrets calls the stats key step"
  }
  assert {
    condition     = !strcontains(file(aws_s3_object.bundle["game-bootstrap.sh"].source), "missing+=(\"stats")
    error_message = "a missing stats key never holds the stack (matchd runs with its push OFF)"
  }
  assert {
    condition     = contains(keys(local.bundle_sha), "game-bootstrap.sh") && local.config.euc1.bundle.files["game-bootstrap.sh"] == filesha256("box/game-bootstrap.sh")
    error_message = "the box gets this bootstrap (the bundle's sha256)"
  }
}

# The role side needs the computed ARNs of the match-server + results secrets, so it is an APPLY (all four regions, no
# live records — prevent_destroy would stop the teardown): secret_arns = the OwnSecrets statement's resources.
run "apply_stats_key_role_scope" {
  command = apply
  variables {
    game_regions = {
      usw2  = { enabled = true, serve_live_names = true }
      euc1  = { enabled = true, serve_live_names = true }
      use1  = { enabled = true, serve_live_names = true }
      apne1 = { enabled = true, serve_live_names = true }
    }
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1"] : contains(local.secret_arns[k], local.config[k].secrets.stats_key) && length(local.secret_arns[k]) == 6])
    error_message = "each role reads the match-server key, the results key and its OWN stats key, in both regions"
  }
  assert {
    condition = alltrue(flatten([for k in ["usw2", "euc1", "use1", "apne1"] : [
      for r in ["us-east-1", "us-west-2"] : [
        for n in ["game/match-server-key", "game/results-key", "stats/MATCHD_KEY_${k}"] :
        length([for a in local.secret_arns[k] : a if startswith(a, "arn:aws:secretsmanager:${r}:127214190346:secret:gkoi/prod2/${n}-")]) == 1
      ]
    ]]))
    error_message = "the three secrets once per region: us-east-1 (what the config names) and us-west-2 (until B3)"
  }
  assert {
    condition = alltrue(flatten([for k in ["usw2", "euc1", "use1", "apne1"] : [
      for o in ["usw2", "euc1", "use1", "apne1"] : length([for a in local.secret_arns[k] : a if strcontains(a, "MATCHD_KEY_${o}-")]) == 0 if o != k
    ]]))
    error_message = "no role may read another region's stats key, in either region"
  }
  assert {
    condition     = alltrue([for k in ["usw2", "euc1", "use1", "apne1"] : length([for a in local.secret_arns[k] : a if strcontains(a, "MATCHD_KEY_")]) == 2])
    error_message = "exactly two MATCHD_KEY ARNs per role: its own, in us-east-1 and us-west-2"
  }
}

# Singapore is ON at the defaults (War Room 2.0.3.0): one box on its live names, its own replica, its own stats key, the
# release's own tool — and nothing of the four other regions' configs depends on it.
run "singapore_on_by_default" {
  command = plan
  variables {
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = length(module.box_apse1) == 1 && length(data.aws_ecr_image.game_apse1) == 1 && contains(keys(local.enabled), "apse1") && var.game_regions.apse1.enabled
    error_message = "apse1 on"
  }
  assert {
    condition     = local.config.apse1.warroom_env == "beta-apse1" && local.config.apse1.matchd_host == "game-apse1.gkoi.com" && local.config.apse1.gateway_host == "gw-apse1.gkoi.com" && local.config.apse1.tool.s3_key == "warroom-game/1.0.15.3.3-h6/source.zip"
    error_message = "apse1: beta-apse1 files of the release's own tool, live names"
  }
  assert {
    condition     = local.config.apse1.secrets.stats_key == "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apse1-Ee5555" && local.config.apse1.secrets.ticket_key == null
    error_message = "apse1: its own stats key; the ticket key generated on the box"
  }
  assert {
    condition     = output.boxes.apse1.cms_hosts.matchd == "https://game-apse1.gkoi.com:9443" && output.boxes.apse1.cms_hosts.gateway == "https://gw-apse1.gkoi.com:8443"
    error_message = "the CMS hosts entry for labs.game_regions"
  }
}

# Turned on here while the catalogue (modules/regions, overridden: apse1 paused) has it paused: no box, and the preflight stops the plan.
run "singapore_needs_the_catalogue" {
  command = plan
  override_module {
    target = module.regions
    outputs = {
      home_key     = "usw2"
      home         = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null }
      all          = { usw2 = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null }, apse1 = { region = "ap-southeast-1", cidr = "10.50.0.0/16", role = "edge", enabled = false, azs = null } }
      enabled      = { usw2 = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null } }
      edge_enabled = {}
    }
  }
  variables {
    game_regions                  = { apse1 = { enabled = true, serve_live_names = true, manage_live_records = true } }
    warroom_tool_override_regions = []
  }
  assert {
    condition     = length(module.box_apse1) == 0 && length(local.enabled) == 0
    error_message = "apse1 paused in the catalogue: no box"
  }
  expect_failures = [terraform_data.preflight]
}

# Singapore enabled in BOTH places (the release commit): live names from the first boot, its region's ECR replica, its
# OWN stats key (MATCHD_KEY_apse1), the release's own (snap-free) tool.
run "singapore_enabled" {
  command = plan
  override_module {
    target = module.regions
    outputs = {
      home_key     = "usw2"
      home         = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null }
      all          = { usw2 = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null }, apse1 = { region = "ap-southeast-1", cidr = "10.50.0.0/16", role = "edge", enabled = true, azs = null } }
      enabled      = { usw2 = { region = "us-west-2", cidr = "10.10.0.0/16", role = "home", enabled = true, azs = null }, apse1 = { region = "ap-southeast-1", cidr = "10.50.0.0/16", role = "edge", enabled = true, azs = null } }
      edge_enabled = { apse1 = { region = "ap-southeast-1", cidr = "10.50.0.0/16", role = "edge", enabled = true, azs = null } }
    }
  }
  override_data {
    target = data.terraform_remote_state.network
    values = { outputs = { regions = { apse1 = { cidr = "10.50.0.0/16", vpc_id = "vpc-apse1", public_subnet_ids = ["subnet-i", "subnet-j"] } } } }
  }
  override_data {
    target = data.aws_secretsmanager_secret.stats_key["apse1"]
    values = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apse1-Ee5555" }
  }
  variables {
    game_regions                  = { apse1 = { enabled = true, serve_live_names = true, manage_live_records = true } }
    warroom_tool_override_regions = []
  }
  assert {
    condition     = length(module.box_apse1) == 1 && length(module.box_apne1) == 0 && local.config.apse1.region == "ap-southeast-1"
    error_message = "apse1 alone"
  }
  assert {
    condition     = local.config.apse1.matchd_host == "game-apse1.gkoi.com" && local.config.apse1.gateway_host == "gw-apse1.gkoi.com" && jsonencode(local.live_records.apse1) == jsonencode(["game-apse1.gkoi.com", "gw-apse1.gkoi.com"])
    error_message = "apse1 on its live names, owning its two live records"
  }
  assert {
    condition     = local.config.apse1.image.ref == "127214190346.dkr.ecr.ap-southeast-1.amazonaws.com/gkoi/warroom-game@sha256:2222222222222222222222222222222222222222222222222222222222222222"
    error_message = "image from the region's replica, by digest"
  }
  assert {
    condition     = local.config.apse1.secrets.stats_key == "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apse1-Ee5555"
    error_message = "its own stats key"
  }
  assert {
    condition     = local.config.apse1.tool.s3_key == "warroom-game/1.0.15.3.3-h6/source.zip"
    error_message = "the release's own tool (snap-free)"
  }
}

# The last APPLY (computed values: the secret ARN, the config size): last, and without live records (prevent_destroy
# would stop the test's own teardown).
run "apply_tokyo_values" {
  command = apply
  variables {
    game_regions                  = { apne1 = { enabled = true, serve_live_names = true } }
    warroom_tool_override_regions = ["apne1"]
  }
  assert {
    condition     = length(jsonencode(local.config.apne1)) < 3000
    error_message = "config size ${length(jsonencode(local.config.apne1))}"
  }
  assert {
    condition     = length(local.secret_arns.apne1) == 6 && local.config.apne1.secrets.results_key != null && local.config.apne1.secrets.stats_key == "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/MATCHD_KEY_apne1-Dd4444" && local.config.apne1.secrets.ticket_key == null
    error_message = "match-server + results + its own stats key; the ticket key generated on the box"
  }
}
