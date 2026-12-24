# What each container is given AT HOME (control-home.json: use1, nothing held): the addresses it connects to and trusts,
# and which secret each variable reads. A file of its own because the secrets' ARNs are left to the mock here (random, so
# each is distinct), which is what lets a secret be told from another. Mock provider: no AWS call, no state.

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
        cms    = { endpoint = "pg-cms.example", port = 5432 }
        engine = { endpoint = "pg-engine.example", port = 5432 }
        fm     = { endpoint = "pg-fm.example", port = 5432 }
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

variables {
  control_home        = "use1"
  idle_boot           = []
  hold                = []
  cms_split           = true
  cms_frontend_role   = "frontend"
  cms_size            = { cpu = 2048, memory = 4096 }
  cms_worker_capacity = { min = 1, max = 1 }
}

run "addresses_and_secrets_of_every_container" {
  command = apply

  # "<task>/<container>/<variable>" → its value: the databases, the private file server, and whose word about a client's
  # address is believed (the VPC's load balancers and the NAT, nothing wider).
  assert {
    condition = jsonencode(merge(flatten([for f, cs in output.task_containers : [for c in cs : {
      for e in try(c.environment, []) : "${f}/${c.name}/${e.name}" => e.value if contains([
        "DB_HOST", "POSTGRES_HOST", "FILES_SERVICE_URL", "TRUSTED_PROXIES",
        "CMS_REALIP_FROM", "EDGE_REALIP_FROM", "EDGE_ALLOW_CIDR", "EDGE_ALLOW_CIDR_2",
      ], e.name)
      }]])...)) == jsonencode({
      "cms/nginx/CMS_REALIP_FROM"              = "10.60.0.0/16"
      "cms/server/DB_HOST"                     = "pg-cms.example"
      "cms/server/FILES_SERVICE_URL"           = "http://internal.example:3200"
      "cms-api/nginx/CMS_REALIP_FROM"          = "10.60.0.0/16"
      "cms-api/server/DB_HOST"                 = "pg-cms.example"
      "cms-api/server/FILES_SERVICE_URL"       = "http://internal.example:3200"
      "cms-worker/server/DB_HOST"              = "pg-cms.example"
      "cms-worker/server/FILES_SERVICE_URL"    = "http://internal.example:3200"
      "cms-migrate/migrate/DB_HOST"            = "pg-cms.example"
      "cms-migrate/migrate/FILES_SERVICE_URL"  = "http://internal.example:3200"
      "engine-api/api/POSTGRES_HOST"           = "pg-engine.example"
      "engine-api/api/TRUSTED_PROXIES"         = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "engine-api/edge/EDGE_ALLOW_CIDR"        = "198.51.100.7/32"
      "engine-api/edge/EDGE_ALLOW_CIDR_2"      = "198.51.100.7/32"
      "engine-api/edge/EDGE_REALIP_FROM"       = "10.60.0.0/16"
      "engine-worker/worker/POSTGRES_HOST"     = "pg-engine.example"
      "engine-worker/worker/TRUSTED_PROXIES"   = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "engine-migrate/migrate/POSTGRES_HOST"   = "pg-engine.example"
      "engine-migrate/migrate/TRUSTED_PROXIES" = "127.0.0.1,198.51.100.7/32,10.60.128.0/20,10.60.144.0/20"
      "fm-api/api/POSTGRES_HOST"               = "pg-fm.example"
      "fm-api/api/TRUSTED_PROXIES"             = "10.60.0.0/16"
      "fm-worker/worker/POSTGRES_HOST"         = "pg-fm.example"
      "fm-worker/worker/TRUSTED_PROXIES"       = "10.60.0.0/16"
      "fm-migrate/migrate/POSTGRES_HOST"       = "pg-fm.example"
      "fm-migrate/migrate/TRUSTED_PROXIES"     = "10.60.0.0/16"
    })
    error_message = "a container's database, private file-server address or trusted-proxy range"
  }

  assert {
    condition     = length(output.task_containers) == 10 && length(distinct(values(output.secrets_to_fill))) == length(output.secrets_to_fill)
    error_message = "ten task definitions, and every mocked secret ARN distinct (else the next assertion proves nothing)"
  }

  # Variable → secret, by name, for every container that has any ("other" = the live-origin secret, not an app's). The
  # services and the migrator of one app carry the same set.
  assert {
    condition = jsonencode(merge(flatten([for f, cs in output.task_containers : [for c in cs : {
      "${f}/${c.name}" = { for s in c.secrets : s.name => try({ for n, arn in output.secrets_to_fill : arn => trimprefix(n, "gkoi/prod2/") }[s.valueFrom], "other") }
      } if length(try(c.secrets, [])) > 0]])...)) == jsonencode(merge(
      { for c in ["cms/server", "cms-api/server", "cms-worker/server", "cms-migrate/migrate"] : c => {
        DB_PASSWORD              = "cms/DB_PASSWORD"
        AUTH_ENCRYPTION_KEY      = "cms/AUTH_ENCRYPTION_KEY"
        APP_API_SECRET           = "cms/APP_API_SECRET"
        LABS_SUB_KEY             = "cms/LABS_SUB_KEY"
        APP_UPDATES_SECRET       = "cms/APP_UPDATES_SECRET"
        RATE_LIMIT_REDIS_URL     = "cms/RATE_LIMIT_REDIS_URL"
        APP_SYNC_SECRET          = "cms/APP_SYNC_SECRET"
        FILES_CLIENT_KEYS_SECRET = "cms/FILES_CLIENT_KEYS_SECRET"
        GATEWAY_SHARED_SECRET    = "engine/GATEWAY_SHARED_SECRET"
        FILES_SHARED_SECRET      = "fm/GATEWAY_SHARED_SECRET"
      } },
      { for c in ["engine-api/api", "engine-worker/worker", "engine-migrate/migrate"] : c => {
        POSTGRES_PASSWORD     = "engine/POSTGRES_APP_PASSWORD"
        POSTGRES_APP_PASSWORD = "engine/POSTGRES_APP_PASSWORD"
        REDIS_URL             = "engine/REDIS_URL"
        SESSION_COOKIE_SECRET = "engine/SESSION_COOKIE_SECRET"
        VAULT_MASTER_KEY      = "engine/VAULT_MASTER_KEY"
        GATEWAY_SHARED_SECRET = "engine/GATEWAY_SHARED_SECRET"
        RELAY_SHARED_SECRET   = "engine/RELAY_SHARED_SECRET"
        MK_POOL_READ_SECRET   = "engine/MK_POOL_READ_SECRET"
        MK_POOL_API_PASS      = "engine/MK_POOL_API_PASS"
        PREVIEW_TOKEN_KEY     = "engine/PREVIEW_TOKEN_KEY"
        CONTROL_TOKEN_KEY     = "engine/CONTROL_TOKEN_KEY"
      } },
      { "engine-api/edge" = { EDGE_LIVE_ORIGIN_SECRET = "other" } },
      { for c in ["fm-api/api", "fm-worker/worker", "fm-migrate/migrate"] : c => {
        POSTGRES_PASSWORD     = "fm/POSTGRES_APP_PASSWORD"
        POSTGRES_APP_PASSWORD = "fm/POSTGRES_APP_PASSWORD"
        REDIS_URL             = "fm/REDIS_URL"
        SESSION_COOKIE_SECRET = "fm/SESSION_COOKIE_SECRET"
        VAULT_MASTER_KEY      = "fm/VAULT_MASTER_KEY"
        GATEWAY_SHARED_SECRET = "fm/GATEWAY_SHARED_SECRET"
        CDN_PRIVATE_KEY_B64   = "fm/CDN_PRIVATE_KEY_B64"
      } },
    ))
    error_message = "a container's variable reads another secret than its own"
  }

  # The environment may name us-west-2 (the buckets stay there); images, logs, commands and mounts may not.
  assert {
    condition     = !strcontains(jsonencode([for cs in output.task_containers : [for c in cs : { for k, v in c : k => v if !contains(["environment", "secrets"], k) }]]), "us-west-2")
    error_message = "a container's image, log or command names us-west-2"
  }
}
