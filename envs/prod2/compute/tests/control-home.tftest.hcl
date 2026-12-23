# The old side's lock (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B7, rule 5c / 5d): with envs/prod2/control-home.json at use1 every
# service here is at 0 / 0 whatever parked_services says, and the engine's and the file manager's roles cannot delete an
# object. At usw2 nothing changes: here by the values, in tests/unchanged-at-usw2.sh by the whole plan against a git ref.
# Mock provider: no AWS call, no state. The site is in PROD's shape (three services).

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/edge/live-origin-AbCdEf" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/x-AbCdEf" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:task-definition/x:1", revision = 1 }
  }
  mock_resource "aws_ecs_service" {
    defaults = { id = "arn:aws:ecs:us-west-2:127214190346:service/gkoi-prod2/x" }
  }
}

override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = {
      home_cidr                       = "10.10.0.0/16"
      home_private_subnet_ids         = ["subnet-p1", "subnet-p2"]
      home_private_cidrs              = ["10.10.128.0/20", "10.10.144.0/20"]
      home_nat_public_ips             = ["32.189.104.202"]
      ecs_tasks_security_group_id     = "sg-tasks"
      product_task_security_group_ids = { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.edge
  values = {
    outputs = {
      target_groups = {
        cms        = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms/1", min_capacity = 1, max_capacity = 1 }
        cms-api    = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/cms-api/1", min_capacity = 1, max_capacity = 1 }
        engine-api = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/engine/1", min_capacity = 1, max_capacity = 1 }
        fm-api     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fm/1", min_capacity = 1, max_capacity = 1 }
        fm-web     = { arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmweb/1", min_capacity = 1, max_capacity = 1 }
      }
      engine_internal  = { target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/int/1" }
      private_services = { files_url = "http://internal.example:3200", engine_url = "http://internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
      site_roles       = { door = false, api_paths = true, api_tg_routed = true }
    }
  }
}
override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-west-2.rds.amazonaws.com", port = 5432 }
        engine = { endpoint = "gkoi-prod2-pg-engine.x.us-west-2.rds.amazonaws.com", port = 5432 }
        fm     = { endpoint = "gkoi-prod2-pg-fm.x.us-west-2.rds.amazonaws.com", port = 5432 }
      }
      efs_id                           = "fs-1"
      efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
      efs_cms_content_access_point_id  = "fsap-1"
      efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
      vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.registry
  values = {
    outputs = {
      repositories = { for n in ["cms-server", "cms-nginx", "engine-api", "engine-worker", "engine-edge", "fm-api", "fm-worker", "fm-web"] : n => "127214190346.dkr.ecr.us-west-2.amazonaws.com/gkoi/${n}" }
    }
  }
}

variables {
  control_home        = "usw2"
  cms_split           = true
  cms_frontend_role   = "frontend"
  cms_size            = { cpu = 2048, memory = 4096 }
  cms_worker_capacity = { min = 1, max = 1 }
}

run "usw2_changes_nothing" {
  command = plan
  assert {
    condition     = !anytrue(values(local.is_parked)) && length(output.rehearsal.running) == 7
    error_message = "at home here: every service runs"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]) &&
      one([for s in data.aws_iam_policy_document.fm.statement : s.actions if s.sid == "AssetsObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"])
    )
    error_message = "at home here: today's bucket rights, delete included"
  }
}

run "usw2_parks_what_parked_services_names" {
  command = plan
  variables {
    parked_services = ["fm-worker"]
  }
  assert {
    condition     = [for n, p in local.is_parked : n if p] == ["fm-worker"]
    error_message = "at home here parked_services alone decides"
  }
}

run "use1_parks_every_service" {
  command = plan
  variables {
    control_home = "use1"
  }
  assert {
    condition     = alltrue(values(local.is_parked)) && length(local.is_parked) == 8 && length(output.rehearsal.running) == 0
    error_message = "moved away: every service parked although parked_services is empty"
  }
  assert {
    condition     = length(local.cms_frontend_missing) == 0
    error_message = "parking cms-worker by the switch file does not stop the plan"
  }
}

# is_parked is what puts a service at 0 / 0: every min and max of every service here goes through its own entry (the
# module's desired count is its min). A service block without it would start again at use1.
run "every_service_obeys_the_parking" {
  command = plan
  assert {
    condition = alltrue([for n in local.service_names : alltrue([for m in ["min", "max"] :
      length(regexall("(?m)^  ${m}_capacity +=.*", join("\n", [file("services.tf"), file("cms-roles.tf")]))) == length(local.service_names) &&
      length(regexall("(?m)^  ${m}_capacity += local\\.is_parked\\[\"${n}\"\\] \\? 0 :", join("\n", [file("services.tf"), file("cms-roles.tf")]))) == 1
    ])])
    error_message = "each service's min_capacity and max_capacity start with local.is_parked[\"<its name>\"] ? 0 :"
  }
}

run "use1_ignores_parked_services" {
  command = plan
  variables {
    control_home    = "use1"
    parked_services = ["cms-worker"]
  }
  assert {
    condition     = alltrue(values(local.is_parked))
    error_message = "moved away: every service parked whatever parked_services says"
  }
}

run "use1_takes_the_delete_right" {
  command = plan
  variables {
    control_home = "use1"
  }
  assert {
    condition     = !anytrue(flatten([for d in [data.aws_iam_policy_document.engine, data.aws_iam_policy_document.fm] : [for s in d.statement : [for a in s.actions : startswith(a, "s3:Delete") || a == "s3:*" || a == "*"]]]))
    error_message = "no delete right for the engine's and the file manager's task roles"
  }
  assert {
    condition = (
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"]) &&
      one([for s in data.aws_iam_policy_document.engine.statement : s.actions if s.sid == "VodArchiveObjects"]) == toset(["s3:GetObject", "s3:PutObject"]) &&
      one([for s in data.aws_iam_policy_document.fm.statement : s.actions if s.sid == "AssetsObjects"]) == toset(["s3:GetObject", "s3:PutObject", "s3:AbortMultipartUpload", "s3:ListMultipartUploadParts"])
    )
    error_message = "only s3:DeleteObject goes"
  }
}

run "no_payout_key_at_usw2" {
  command = apply
  assert {
    condition = !anytrue([for c in concat(
      jsondecode(local.cms_frontend_containers_json), local.cms_web_containers.api, [local.cms_worker_server],
      [local.engine_api, local.engine_edge, local.engine_worker, local.fm_api, local.fm_worker],
      [for t in aws_ecs_task_definition.migrate : jsondecode(t.container_definitions)[0]],
    ) : strcontains(upper(jsonencode(c)), "PAYOUT")])
    error_message = "COMMERCE_PAYOUT_KEY reaches a container: it would switch payouts on for the first time"
  }
  assert {
    condition     = contains(local.secret_keys, "cms/COMMERCE_PAYOUT_KEY") && !contains(local.referenced_secret_keys, "cms/COMMERCE_PAYOUT_KEY")
    error_message = "the payout secret exists and nothing refers to it"
  }
}

run "no_payout_key_at_use1" {
  command = apply
  variables {
    control_home = "use1"
  }
  assert {
    condition = !anytrue([for c in concat(
      jsondecode(local.cms_frontend_containers_json), local.cms_web_containers.api, [local.cms_worker_server],
      [local.engine_api, local.engine_edge, local.engine_worker, local.fm_api, local.fm_worker],
      [for t in aws_ecs_task_definition.migrate : jsondecode(t.container_definitions)[0]],
    ) : strcontains(upper(jsonencode(c)), "PAYOUT")])
    error_message = "COMMERCE_PAYOUT_KEY reaches a container"
  }
}

run "the_switch_is_the_committed_file" {
  command = plan
  variables {
    control_home = null
  }
  assert {
    condition     = local.control_home == jsondecode(file("../control-home.json")).home
    error_message = "with the variable unset, envs/prod2/control-home.json decides"
  }
}

run "an_unknown_home_is_refused" {
  command = plan
  variables {
    control_home = "us-east-1"
  }
  expect_failures = [terraform_data.preflight]
}
