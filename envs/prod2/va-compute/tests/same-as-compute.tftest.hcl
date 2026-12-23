# va-compute at home against envs/prod2/compute, container by container, both from the committed release pins: the ONLY
# environment differences are the ones listed in the assertion; images, secrets, ports, limits, commands and logs are equal
# but for the region. Delete this file with the old stack. Mock provider: no AWS call, no state. The secret ARNs are left
# to the mock (random, so each is distinct) and compared by NAME.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { insecure_value = "{\"db.cms\":\"final\",\"db.engine\":\"final\",\"db.fm\":\"final\",\"efs.cms\":\"final\",\"boxes\":5}" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/x" }
  }
  mock_resource "aws_ecs_cluster" {
    defaults = { arn = "arn:aws:ecs:us-west-2:127214190346:cluster/gkoi-prod2" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:127214190346:task-definition/x:1", revision = 1 }
  }
  mock_resource "aws_ecs_service" {
    defaults = { id = "arn:aws:ecs:us-east-1:127214190346:service/gkoi-prod2/x" }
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
  cms_split           = true
  cms_frontend_role   = "frontend"
  cms_size            = { cpu = 2048, memory = 4096 }
  cms_worker_capacity = { min = 1, max = 1 }
}

run "new" {
  command = apply
  variables {
    control_home = "use1"
    idle_boot    = []
    hold         = []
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
        private_services = { files_url = "http://new-internal.example:3200", engine_url = "http://new-internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-east-1:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = false, api_paths = true, api_tg_routed = true }
      }
    }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db = {
          cms    = { endpoint = "new-pg-cms.example", port = 5432 }
          engine = { endpoint = "new-pg-engine.example", port = 5432 }
          fm     = { endpoint = "new-pg-fm.example", port = 5432 }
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
  assert {
    condition     = length(output.task_containers) == 10 && length(distinct(values(output.secrets_to_fill))) == length(output.secrets_to_fill)
    error_message = "ten task definitions, and every mocked secret ARN distinct (else the comparison of secrets proves nothing)"
  }
}

# The assertions run inside envs/prod2/compute: `local` is the OLD stack's.
run "the_same_as_the_old_stack" {
  command = apply
  module {
    source = "../compute"
  }
  variables {
    control_home = "usw2"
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
        private_services = { files_url = "http://old-internal.example:3200", engine_url = "http://old-internal.example:3100", fm_target_group_arn = "arn:aws:elasticloadbalancing:us-west-2:127214190346:targetgroup/fmint/1" }
        site_roles       = { door = false, api_paths = true, api_tg_routed = true }
      }
    }
  }
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db = {
          cms    = { endpoint = "old-pg-cms.example", port = 5432 }
          engine = { endpoint = "old-pg-engine.example", port = 5432 }
          fm     = { endpoint = "old-pg-fm.example", port = 5432 }
        }
        efs_id                           = "fs-1"
        efs_arn                          = "arn:aws:elasticfilesystem:us-west-2:127214190346:file-system/fs-1"
        efs_cms_content_access_point_id  = "fsap-1"
        efs_cms_content_access_point_arn = "arn:aws:elasticfilesystem:us-west-2:127214190346:access-point/fsap-1"
        vod_archive_bucket               = { name = "gkoi-prod2-vod-archive-127214190346" }
      }
    }
  }

  # "<task>/<container>/<variable>" → the new value, for every variable that is not equal (or is on one side only).
  assert {
    condition = jsonencode(merge(flatten([for f, cs in {
      cms            = jsondecode(local.cms_frontend_containers_json)
      cms-api        = local.cms_web_containers.api
      cms-worker     = [local.cms_worker_server]
      engine-api     = [local.engine_api, local.engine_edge]
      engine-worker  = [local.engine_worker]
      fm-api         = [local.fm_api]
      fm-worker      = [local.fm_worker]
      cms-migrate    = [local.migrate_tasks["cms-migrate"].container]
      engine-migrate = [local.migrate_tasks["engine-migrate"].container]
      fm-migrate     = [local.migrate_tasks["fm-migrate"].container]
      } : [for i, c in cs : {
        for n in setunion([for e in try(c.environment, []) : e.name], [for e in try(run.new.task_containers[f][i].environment, []) : e.name]) :
        "${f}/${c.name}/${n}" => try({ for e in run.new.task_containers[f][i].environment : e.name => e.value }[n], "ABSENT")
        if try({ for e in c.environment : e.name => e.value }[n], "ABSENT") != try({ for e in run.new.task_containers[f][i].environment : e.name => e.value }[n], "ABSENT")
      }]])...)) == jsonencode({
      "cms/nginx/CMS_REALIP_FROM"                      = "10.60.0.0/16"
      "cms/server/DB_HOST"                             = "new-pg-cms.example"
      "cms/server/FILES_SERVICE_URL"                   = "http://new-internal.example:3200"
      "cms-api/nginx/CMS_REALIP_FROM"                  = "10.60.0.0/16"
      "cms-api/server/DB_HOST"                         = "new-pg-cms.example"
      "cms-api/server/FILES_SERVICE_URL"               = "http://new-internal.example:3200"
      "cms-worker/server/DB_HOST"                      = "new-pg-cms.example"
      "cms-worker/server/FILES_SERVICE_URL"            = "http://new-internal.example:3200"
      "cms-migrate/migrate/DB_HOST"                    = "new-pg-cms.example"
      "cms-migrate/migrate/FILES_SERVICE_URL"          = "http://new-internal.example:3200"
      "engine-api/api/POSTGRES_HOST"                   = "new-pg-engine.example"
      "engine-api/api/TRUSTED_PROXIES"                 = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "engine-api/edge/EDGE_ALLOW_CIDR"                = "198.51.100.7/32"
      "engine-api/edge/EDGE_ALLOW_CIDR_2"              = "198.51.100.7/32"
      "engine-api/edge/EDGE_REALIP_FROM"               = "10.60.0.0/16"
      "engine-worker/worker/POSTGRES_HOST"             = "new-pg-engine.example"
      "engine-worker/worker/TRUSTED_PROXIES"           = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "engine-worker/worker/METRICS_CLOUDWATCH_REGION" = "us-east-1"
      "engine-migrate/migrate/POSTGRES_HOST"           = "new-pg-engine.example"
      "engine-migrate/migrate/TRUSTED_PROXIES"         = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "fm-api/api/POSTGRES_HOST"                       = "new-pg-fm.example"
      "fm-api/api/TRUSTED_PROXIES"                     = "10.60.0.0/16"
      "fm-worker/worker/POSTGRES_HOST"                 = "new-pg-fm.example"
      "fm-worker/worker/TRUSTED_PROXIES"               = "10.60.0.0/16"
      "fm-migrate/migrate/POSTGRES_HOST"               = "new-pg-fm.example"
      "fm-migrate/migrate/TRUSTED_PROXIES"             = "10.60.0.0/16"
    })
    error_message = "the environment differs elsewhere than in database host, NAT address, VPC ranges, metrics region and internal file-server address"
  }

  # The secrets by name: which variable gets which entry ("other" = the live-origin secret, the one that is not an app's).
  assert {
    condition = jsonencode({ for f, cs in {
      cms            = jsondecode(local.cms_frontend_containers_json)
      cms-api        = local.cms_web_containers.api
      cms-worker     = [local.cms_worker_server]
      engine-api     = [local.engine_api, local.engine_edge]
      engine-worker  = [local.engine_worker]
      fm-api         = [local.fm_api]
      fm-worker      = [local.fm_worker]
      cms-migrate    = [local.migrate_tasks["cms-migrate"].container]
      engine-migrate = [local.migrate_tasks["engine-migrate"].container]
      fm-migrate     = [local.migrate_tasks["fm-migrate"].container]
      } : f => [for c in cs : { for s in try(c.secrets, []) : s.name => try({ for k, arn in local.secret_arn : arn => "gkoi/prod2/${k}" }[s.valueFrom], "other") }] }) == jsonencode({
      for f, cs in run.new.task_containers : f => [for c in cs : { for s in try(c.secrets, []) : s.name => try({ for n, arn in run.new.secrets_to_fill : arn => n }[s.valueFrom], "other") }]
    })
    error_message = "a container gets another set of secrets than in the old stack"
  }

  # Everything else in the container definitions: image digests, commands, ports, mounts, limits, health checks, logs.
  assert {
    condition = replace(jsonencode({ for f, cs in {
      cms            = jsondecode(local.cms_frontend_containers_json)
      cms-api        = local.cms_web_containers.api
      cms-worker     = [local.cms_worker_server]
      engine-api     = [local.engine_api, local.engine_edge]
      engine-worker  = [local.engine_worker]
      fm-api         = [local.fm_api]
      fm-worker      = [local.fm_worker]
      cms-migrate    = [local.migrate_tasks["cms-migrate"].container]
      engine-migrate = [local.migrate_tasks["engine-migrate"].container]
      fm-migrate     = [local.migrate_tasks["fm-migrate"].container]
      } : f => [for c in cs : { for k, v in c : k => v if !contains(["environment", "secrets"], k) }] }), "us-west-2", "us-east-1") == jsonencode({
      for f, cs in run.new.task_containers : f => [for c in cs : { for k, v in c : k => v if !contains(["environment", "secrets"], k) }]
    })
    error_message = "a container definition differs in more than the region"
  }
}
