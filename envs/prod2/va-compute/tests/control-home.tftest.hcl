# THE SWITCH (envs/prod2/control-home.json; SPEC-PROD-MOVE-TO-VIRGINIA-V3 section B rules 1, 5, 7 and B7): what may run in
# us-east-1 before and after it, with which addresses and which rights. The file's own step is never used: the variables
# pin it. Mock provider: no AWS call, no state.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/x-AbCdEf" }
  }
  # The markers of the move as va-move makes them: none yet. A run that starts something overrides this.
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "{}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:127214190346:task-definition/x:1", revision = 1 }
  }
  mock_resource "aws_ecs_service" {
    defaults = { id = "arn:aws:ecs:us-east-1:127214190346:service/gkoi-prod2/x" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_cidr                       = "10.60.0.0/16"
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      home_private_cidrs              = ["10.60.128.0/20", "10.60.144.0/20"]
      home_nat_public_ips             = ["198.51.100.7"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
      cluster_name                    = "gkoi-prod2"
      cluster_arn                     = "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2"
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      target_groups = {
        cms        = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
        cms-api    = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
        engine-api = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
        fm-api     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
        fm-web     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
      }
      engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/int/1" }
      private_services = { files_url = "http://internal.example:3200", engine_url = "http://internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmint/1" }
      site_roles       = { door = false, api_paths = true, api_tg_routed = true }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
        engine = { endpoint = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5432 }
        fm     = { endpoint = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5432 }
      }
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-east-1:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-east-1:127214190346:access-point/fsap-1"
    }
  }
}
override_data {
  target = data.terraform_remote_state.data_usw2
  values = { outputs = { vod_archive_bucket = { name = "gkoi-prod2-vod-archive-127214190346" } } }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = { for n in ["cms-server", "cms-nginx", "engine-api", "engine-worker", "engine-edge", "fm-api", "fm-worker", "fm-web"] : n => "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/${n}" }
    }
  }
}

# The state of the build waves: home still usw2, nothing idle, everything on hold for after the switch.
variables {
  control_home        = "usw2"
  idle_boot           = []
  hold                = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "stats-app", "statd"]
  cms_split           = true
  cms_frontend_role   = "frontend"
  cms_size            = { cpu = 2048, memory = 4096 }
  cms_worker_capacity = { min = 1, max = 1 }
}

# ---------- home = usw2: idle ----------

run "usw2_everything_is_parked" {
  command = plan
  assert {
    condition     = length(local.is_parked) == 8 && alltrue(values(local.is_parked)) && length(output.rehearsal.running) == 0
    error_message = "before the switch no service runs"
  }
}

# is_parked is what puts a service at 0 / 0: every min and max of every service goes through its own entry (the module's
# desired count is its min).
run "every_service_obeys_the_parking" {
  command = plan
  assert {
    condition = alltrue([for n in local.service_names : alltrue([for m in ["min", "max"] :
      length(regexall("(?m)^  ${m}_capacity +=.*", join("\n", [for f in fileset(".", "*.tf") : file(f)]))) == length(local.service_names) &&
      length(regexall("(?m)^  ${m}_capacity += local\\.is_parked\\[\"${n}\"\\] \\? 0 :", join("\n", [for f in fileset(".", "*.tf") : file(f)]))) == 1
    ])])
    error_message = "each service's min_capacity and max_capacity start with local.is_parked[\"<its name>\"] ? 0 :"
  }
}

run "usw2_idle_boot_runs_only_what_it_names" {
  command = plan
  variables {
    idle_boot = ["cms", "cms-api", "engine-api", "fm-api"]
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "engine-api", "fm-api"])
    error_message = "the idle boot: the four names, no worker, and `hold` has no say before the switch"
  }
}

run "usw2_parked_services_still_parks" {
  command = plan
  variables {
    idle_boot       = ["cms", "fm-api"]
    parked_services = ["fm-api"]
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms"])
    error_message = "parked_services parks a name of idle_boot too"
  }
}

run "cms_worker_in_idle_boot_is_refused" {
  command = plan
  variables {
    idle_boot = ["cms-worker"]
  }
  expect_failures = [terraform_data.preflight]
}

run "engine_worker_in_idle_boot_is_refused" {
  command = plan
  variables {
    idle_boot = ["cms", "engine-worker"]
  }
  expect_failures = [terraform_data.preflight]
}

run "fm_worker_in_idle_boot_is_refused" {
  command = plan
  variables {
    idle_boot = ["fm-worker"]
  }
  expect_failures = [terraform_data.preflight]
}

run "a_worker_in_idle_boot_is_refused_after_the_switch_too" {
  command = plan
  variables {
    control_home = "use1"
    idle_boot    = ["fm-worker"]
  }
  expect_failures = [terraform_data.preflight]
}

run "usw2_the_site_gets_no_live_address" {
  command = apply
  variables {
    private_files_calls = false
    cms_server_env      = { MIKAIDO_ENGINE_URL = "https://engine.gkoi.com", FILES_SERVICE_URL = "https://files.gkoi.com" }
  }
  assert {
    condition = alltrue([for f in ["cms", "cms-api", "cms-worker"] : alltrue([for c in output.task_containers[f] :
      c.name != "server" ? true : (
        one([for e in c.environment : e.value if e.name == "MIKAIDO_ENGINE_URL"]) == "http://internal.example:3100" &&
        one([for e in c.environment : e.value if e.name == "FILES_SERVICE_URL"]) == "http://internal.example:3200" &&
        one([for e in c.environment : e.value if e.name == "APP_SERVICE_PUBLIC_URLS"]) == "{\"files\":\"https://internal.example:3200\",\"mikaido\":\"https://internal.example:3100\"}" &&
        !anytrue([for e in c.environment : strcontains(e.value, "engine.gkoi.com") || strcontains(e.value, "files.gkoi.com")])
    )])])
    error_message = "before the switch: this side's internal load balancer, whatever the flags or cms_server_env say"
  }
}

run "usw2_refused_without_the_internal_load_balancer" {
  command = plan
  variables {
    private_files_calls          = false
    engine_trust_private_callers = false
  }
  override_data {
    target = data.terraform_remote_state.edge
    values = {
      outputs = {
        target_groups = {
          cms        = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
          cms-api    = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
          engine-api = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
          fm-api     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
          fm-web     = { arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
        }
        engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/int/1" }
        private_services = null
        site_roles       = { door = false, api_paths = true, api_tg_routed = true }
      }
    }
  }
  expect_failures = [terraform_data.preflight]
}

run "usw2_no_write_or_delete_on_the_live_buckets" {
  command = plan
  assert {
    condition = toset(flatten([for d in [data.aws_iam_policy_document.engine, data.aws_iam_policy_document.fm] : [for s in d.statement : [for a in s.actions : a if startswith(a, "s3:") || a == "*"]]])) == toset([
      "s3:GetObject", "s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketCors", "s3:ListBucketMultipartUploads", "s3:ListMultipartUploadParts",
    ])
    error_message = "before the switch the engine's and the file manager's roles only list and read"
  }
}

# ---------- home = use1 ----------

run "use1_a_full_hold_parks_everything" {
  command = plan
  variables {
    control_home = "use1"
  }
  assert {
    condition     = alltrue([for n, p in local.is_parked : p || n == "fm-web"]) && length(output.rehearsal.running) == 0
    error_message = "after the switch with everything on hold no service runs"
  }
}

run "use1_a_full_hold_has_the_live_environment_and_rights" {
  command = apply
  variables {
    control_home = "use1"
  }
  assert {
    condition = (
      { for e in local.cms_web_containers.frontend[1].environment : e.name => e.value }["MIKAIDO_ENGINE_URL"] == "https://engine.gkoi.com" &&
      { for e in local.cms_web_containers.frontend[1].environment : e.name => e.value }["FILES_SERVICE_URL"] == "http://internal.example:3200" &&
      { for e in local.cms_web_containers.frontend[1].environment : e.name => e.value }["APP_SERVICE_PUBLIC_URLS"] == "{\"mikaido\":\"https://engine.gkoi.com\",\"files\":\"https://files.gkoi.com\"}"
    )
    error_message = "the live addresses, as the old stack gives them"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]) &&
      one([for s in data.aws_iam_policy_document.fm.statement : s.actions if s.sid == "AssetsObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"])
    )
    error_message = "the live rights, as the old stack's roles have them"
  }
}

run "use1_releasing_the_workers_last" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms-worker", "engine-worker", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\"}" }
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "engine-api", "fm-api"])
    error_message = "what leaves `hold` runs; cms-worker parked by the switch file does not stop the plan"
  }
}

run "use1_all_running_with_an_empty_hold" {
  command = plan
  variables {
    control_home = "use1"
    hold         = []
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker"])
    error_message = "nothing held: the seven services run"
  }
}

run "use1_parked_services_works_as_before" {
  command = plan
  variables {
    control_home    = "use1"
    hold            = []
    parked_services = ["fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  assert {
    condition     = [for n, p in local.is_parked : n if p] == ["fm-worker"]
    error_message = "parked_services parks what it names"
  }
}

run "cms_worker_in_parked_services_is_refused" {
  command = plan
  variables {
    control_home    = "use1"
    hold            = []
    parked_services = ["cms-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "a_mistyped_hold_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "cms_worker"]
  }
  expect_failures = [terraform_data.preflight]
}

# ---------- home = use1: the markers of the move ----------
# Each refusal below lacks ONE marker (or has one wrong) and is otherwise a plan that passes.

run "usw2_does_not_read_the_markers" {
  command = plan
  variables {
    idle_boot = ["cms", "fm-api"]
  }
  assert {
    condition     = length(data.aws_ssm_parameter.move_state) == 0
    error_message = "before the switch no plan needs the parameter"
  }
}

run "use1_every_service_on_its_own_markers" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.fm\":\"final\"}" }
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["fm-worker"])
    error_message = "fm-worker needs db.fm only, whatever the other products are at"
  }
  assert {
    condition = jsonencode(local.move_needs) == jsonencode({
      cms           = { "db.cms" = "final", "efs.cms" = "final" }
      cms-api       = { "db.cms" = "final", "efs.cms" = "final" }
      cms-worker    = { "db.cms" = "final", "efs.cms" = "final" }
      engine-api    = { "db.engine" = "final" }
      engine-worker = { "boxes" = "5", "db.engine" = "final" }
      fm-api        = { "db.fm" = "final" }
      fm-worker     = { "db.fm" = "final" }
      fm-web        = { "db.fm" = "final" }
    })
    error_message = "the rules of tools/gkoi-home-services start"
  }
}

run "an_empty_hold_without_any_marker_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = []
  }
  expect_failures = [terraform_data.preflight]
}

run "fm_worker_on_an_empty_database_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"ready\",\"efs.cms\":\"final\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "cms_worker_without_the_final_database_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "engine-api", "engine-worker", "fm-api", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"verified\",\"efs.cms\":\"final\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "cms_worker_without_the_final_disk_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "engine-api", "engine-worker", "fm-api", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"efs.cms\":\"copied\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "engine_worker_before_the_fifth_box_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = []
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":4}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "engine_worker_without_the_final_database_is_refused" {
  command = plan
  variables {
    control_home    = "use1"
    hold            = []
    parked_services = ["engine-api"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "cms_without_the_final_disk_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "engine_api_without_the_final_database_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "cms-worker", "engine-worker", "fm-api", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.engine\":\"copied\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "markers_that_are_not_json_are_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "db.cms final" }
  }
  expect_failures = [terraform_data.preflight]
}

run "markers_that_are_not_an_object_are_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "[\"final\"]" }
  }
  expect_failures = [terraform_data.preflight]
}

run "a_box_count_that_is_no_number_is_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"boxes\":\"all\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

# S10 on: the services run, started by the tool, and the file still holds them until S15.
run "holding_the_live_side_after_the_first_box_is_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":1}" }
  }
  expect_failures = [terraform_data.preflight]
}

# S8 to S10: no box has rolled yet, the services run, and the file still holds them.
run "holding_the_started_engine_is_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.engine\":\"final\",\"started.engine\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "holding_the_started_site_is_refused" {
  command = plan
  variables {
    control_home = "use1"
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"efs.cms\":\"final\",\"started.cms\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "holding_one_service_of_the_started_file_server_is_refused" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.fm\":\"final\",\"started.fm\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

# S8 / S9: the engine is healthy, the site is not (a bad environment value). The repair is an apply that holds the workers.
run "holding_only_the_workers_beside_a_started_engine_is_allowed" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["cms-worker", "engine-worker", "fm-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":0,\"started.engine\":\"2026-12-24T06:10:00Z\"}" }
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "engine-api", "fm-api"])
    error_message = "the four API-type services run, the three workers are held"
  }
}

run "parking_a_service_of_a_started_product_is_refused" {
  command = plan
  variables {
    control_home    = "use1"
    hold            = []
    parked_services = ["fm-api"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5,\"started.fm\":\"2026-12-24T06:10:00Z\"}" }
  }
  expect_failures = [terraform_data.preflight]
}

run "use1_a_started_product_does_not_stop_the_held_others" {
  command = plan
  variables {
    control_home = "use1"
    hold         = ["engine-api", "engine-worker", "fm-api", "fm-worker", "stats-app", "statd"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"efs.cms\":\"final\",\"started.cms\":\"2026-12-24T06:10:00Z\",\"started.stats\":\"2026-12-24T06:10:00Z\"}" }
  }
  assert {
    condition     = jsonencode(output.rehearsal.running) == jsonencode(["cms", "cms-api", "cms-worker"]) && length(local.move_reparked) == 0
    error_message = "the site runs, the others are held and not started; the stats are va-stats' business"
  }
}

run "use1_all_started_with_an_empty_hold" {
  command = plan
  variables {
    control_home = "use1"
    hold         = []
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5,\"started.cms\":\"t\",\"started.engine\":\"t\",\"started.fm\":\"t\",\"started.stats\":\"t\"}" }
  }
  assert {
    condition     = length(output.rehearsal.running) == 7
    error_message = "S15: the seven services run"
  }
}

# ---------- both ----------

run "server_role_of_each_site_service" {
  command = apply
  assert {
    condition     = jsonencode(local.site_server_role) == jsonencode({ cms = "frontend", cms-api = "api", cms-worker = "worker" })
    error_message = "SERVER_ROLE as the containers carry it"
  }
}

run "an_unset_server_role_is_refused" {
  command = plan
  variables {
    cms_frontend_role = "all"
  }
  expect_failures = [terraform_data.preflight]
}

run "an_unset_server_role_is_refused_after_the_switch_too" {
  command = plan
  variables {
    control_home      = "use1"
    cms_frontend_role = "all"
  }
  expect_failures = [terraform_data.preflight]
}

run "no_payout_key_at_usw2" {
  command = apply
  assert {
    condition     = length(output.task_containers) == 10 && !strcontains(upper(jsonencode(output.task_containers)), "PAYOUT") && !anytrue([for t in aws_ecs_task_definition.migrate : strcontains(upper(t.container_definitions), "PAYOUT")])
    error_message = "COMMERCE_PAYOUT_KEY reaches a container: it would switch payouts on for the first time"
  }
  assert {
    condition     = contains(local.secret_keys, "cms/COMMERCE_PAYOUT_KEY") && !contains(local.referenced_secret_keys, "cms/COMMERCE_PAYOUT_KEY")
    error_message = "the payout secret is looked up and nothing refers to it"
  }
}

run "no_payout_key_at_use1" {
  command = apply
  variables {
    control_home = "use1"
    hold         = []
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  assert {
    condition     = length(output.task_containers) == 10 && !strcontains(upper(jsonencode(output.task_containers)), "PAYOUT") && !anytrue([for t in aws_ecs_task_definition.migrate : strcontains(upper(t.container_definitions), "PAYOUT")])
    error_message = "COMMERCE_PAYOUT_KEY reaches a container"
  }
}

run "no_cluster_of_its_own" {
  command = plan
  assert {
    condition = (
      output.cluster_name == "gkoi-prod2" && output.cluster_arn == "arn:aws:ecs:us-east-1:127214190346:cluster/gkoi-prod2" &&
      length(regexall("resource\\s+\"aws_ecs_cluster", join("\n", [for f in fileset(".", "*.tf") : file(f)]))) == 0
    )
    error_message = "the cluster is va-network's: no aws_ecs_cluster* resource here, and the outputs pass va-network's on"
  }
}

run "every_image_is_this_region_s_and_looked_up" {
  command = apply
  assert {
    condition = alltrue(flatten([for f, cs in output.task_containers : [for c in cs :
      startswith(c.image, "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/") &&
      contains(keys(data.aws_ecr_image.replica), split("/gkoi/", c.image)[1])
    ]]))
    error_message = "every image host is this region's ECR, and every digest is looked up there"
  }
}

run "the_switch_is_the_committed_file" {
  command = plan
  variables {
    control_home = null
    idle_boot    = null
    hold         = null
    # It must pass at every step the file will be committed at: a full hold (S0) needs boxes = 0, an empty one (S15) needs
    # boxes = 5 for engine-worker alone. So that one is parked and `boxes` stays unset.
    parked_services = ["engine-worker"]
  }
  override_data {
    target = data.aws_ssm_parameter.move_state
    values = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\"}" }
  }
  assert {
    condition = (
      local.control_home == jsondecode(file("../control-home.json")).home &&
      jsonencode(local.idle_boot) == jsonencode(sort(jsondecode(file("../control-home.json")).idle_boot)) &&
      jsonencode(local.hold) == jsonencode(sort(jsondecode(file("../control-home.json")).hold))
    )
    error_message = "with the variables unset, envs/prod2/control-home.json decides"
  }
}

run "an_unknown_home_is_refused" {
  command = plan
  variables {
    control_home = "us-east-1"
  }
  expect_failures = [terraform_data.preflight]
}
