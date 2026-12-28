# Offline checks of va-ops (SPEC-PROD-MOVE-TO-VIRGINIA-V3 B6): each ops-psql task connects to ITS app's own NEW Postgres
# from its own network, everything is in us-east-1, the role ends in -use1; and iam/gkoi-orchestrator-va.json, the policy
# of the identity that starts it. Mock provider: no AWS call, no state.
# The mocked va-compute state is exactly what this stack needs from it: cluster_name, secrets_to_fill, app_db and
# run_task_network_by_app. stats has its own stack: its URL from va-stats, its subnets from va-network, its password secret
# from va-secrets, its group by name.

mock_provider "aws" {
  mock_data "aws_security_group" {
    defaults = { id = "sg-stats-app" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_ecr_image" {
    defaults = { image_digest = "sha256:0000000000000000000000000000000000000000000000000000000000000001" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::127214190346:role/gkoi/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:us-east-1:127214190346:log-group:/gkoi/prod2/ecs/ops-psql" }
  }
  mock_resource "aws_ecs_task_definition" {
    defaults = { arn = "arn:aws:ecs:us-east-1:127214190346:task-definition/x:1", revision = 1 }
  }
}

override_data {
  target = data.terraform_remote_state.data
  values = {
    outputs = {
      product_db = {
        cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
        engine = { endpoint = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5432 }
        fm     = { endpoint = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5433 }
        stats  = { endpoint = "gkoi-prod2-pg-stats.x.us-east-1.rds.amazonaws.com", port = 5432 }
      }
    }
  }
}
override_data {
  target = data.terraform_remote_state.compute
  values = {
    outputs = {
      cluster_name = "gkoi-prod2"
      run_task_network_by_app = {
        cms    = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-cms"], assignPublicIp = "DISABLED" }
        engine = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-engine"], assignPublicIp = "DISABLED" }
        fm     = { subnets = ["subnet-p1", "subnet-p2"], securityGroups = ["sg-tasks", "sg-prod-fm"], assignPublicIp = "DISABLED" }
      }
      app_db = {
        cms    = { host = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
        engine = { host = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5432 }
        fm     = { host = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5433 }
      }
      secrets_to_fill = {
        "gkoi/prod2/cms/DB_PASSWORD"              = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-AbCdEf"
        "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-AbCdEf"
        "gkoi/prod2/fm/POSTGRES_APP_PASSWORD"     = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-AbCdEf"
      }
    }
  }
}

override_data {
  target = data.terraform_remote_state.stats
  values = {
    outputs = {
      app_env = { STATS_DATABASE_URL = "postgres://stats_app@gkoi-prod2-pg-stats.x.us-east-1.rds.amazonaws.com:5432/stats?sslmode=no-verify" }
    }
  }
}
override_data {
  target = data.terraform_remote_state.network
  values = {
    outputs = { home_vpc_id = "vpc-home", home_private_subnet_ids = ["subnet-p1", "subnet-p2"] }
  }
}
override_data {
  target = data.terraform_remote_state.secrets
  values = {
    outputs = {
      secret_arns = {
        "gkoi/prod2/stats/DB_PASSWORD" = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/DB_PASSWORD-AbCdEf"
        "gkoi/prod2/stats/FORWARD_KEY" = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/stats/FORWARD_KEY-AbCdEf"
      }
    }
  }
}

run "own_hosts_own_networks_in_us_east_1" {
  command = plan

  assert {
    condition     = jsonencode(sort(keys(aws_ecs_task_definition.psql))) == jsonencode(["cms", "engine", "fm", "stats"])
    error_message = "one task per product database"
  }

  assert {
    condition = alltrue([for app, want in {
      cms    = { host = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = "5432", db = "aisolver_cms", role = "cms", secret = "gkoi/prod2/cms/DB_PASSWORD" }
      engine = { host = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = "5432", db = "mikaido", role = "mikaido_app", secret = "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" }
      fm     = { host = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = "5433", db = "filemanager", role = "filemanager_app", secret = "gkoi/prod2/fm/POSTGRES_APP_PASSWORD" }
      stats  = { host = "gkoi-prod2-pg-stats.x.us-east-1.rds.amazonaws.com", port = "5432", db = "stats", role = "stats_app", secret = "gkoi/prod2/stats/DB_PASSWORD" }
      } : alltrue([for c in jsondecode(aws_ecs_task_definition.psql[app].container_definitions) :
        { for e in c.environment : e.name => e.value }["PGHOST"] == want.host &&
        { for e in c.environment : e.name => e.value }["PGPORT"] == want.port &&
        { for e in c.environment : e.name => e.value }["PGDATABASE"] == want.db &&
        { for e in c.environment : e.name => e.value }["PGUSER"] == want.role &&
        { for e in c.environment : e.name => e.value }["WRITE"] == "0" &&
        jsonencode(c.secrets) == jsonencode([{ name = "PGPASSWORD", valueFrom = "arn:aws:secretsmanager:us-east-1:127214190346:secret:${want.secret}-AbCdEf" }]) &&
        c.image == "127214190346.dkr.ecr.us-east-1.amazonaws.com/gkoi/ci-postgres@sha256:0000000000000000000000000000000000000000000000000000000000000001" &&
        c.logConfiguration.options["awslogs-region"] == "us-east-1"
      ])
    ])
    error_message = "every task: its app's own instance, role and password, the us-east-1 image by digest"
  }
  assert {
    condition = alltrue([for app, sg in { cms = "sg-prod-cms", engine = "sg-prod-engine", fm = "sg-prod-fm" } :
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks[app]) == jsonencode({ assignPublicIp = "DISABLED", securityGroups = ["sg-tasks", sg], subnets = ["subnet-p1", "subnet-p2"] })
    ])
    error_message = "each app's network = the subnets + [shared, its own product SG], no public IP"
  }
  assert {
    condition = (
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).networks.stats) == jsonencode({ assignPublicIp = "DISABLED", securityGroups = ["sg-stats-app"], subnets = ["subnet-p1", "subnet-p2"] }) &&
      data.aws_security_group.stats_app.name == "gkoi-prod2-stats-app" && data.aws_security_group.stats_app.vpc_id == "vpc-home"
    )
    error_message = "stats' network = the home private subnets + the stats app's own group only, no public IP"
  }
  # The execution role reads the four app passwords and no other secret.
  assert {
    condition = jsonencode(flatten([for s in data.aws_iam_policy_document.exec.statement : tolist(s.resources) if s.sid == "AppPasswords"])) == jsonencode(sort([
      for n in ["cms/DB_PASSWORD", "engine/POSTGRES_APP_PASSWORD", "fm/POSTGRES_APP_PASSWORD", "stats/DB_PASSWORD"] : "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/${n}-AbCdEf"
    ]))
    error_message = "the execution role reads exactly the four app password secrets"
  }
  # What prod-psql.sh reads: the same names as in us-west-2, so only its region changes.
  assert {
    condition = (
      aws_ssm_parameter.run_config.name == "/gkoi/prod2/ops/psql-run-config" &&
      jsonencode(sort(keys(jsondecode(aws_ssm_parameter.run_config.value)))) == jsonencode(["cluster", "families", "log_group", "networks"]) &&
      jsondecode(aws_ssm_parameter.run_config.value).cluster == "gkoi-prod2" &&
      jsondecode(aws_ssm_parameter.run_config.value).log_group == "/gkoi/prod2/ecs/ops-psql" &&
      jsonencode(jsondecode(aws_ssm_parameter.run_config.value).families) == jsonencode({ cms = "gkoi-prod2-ops-psql-cms", engine = "gkoi-prod2-ops-psql-engine", fm = "gkoi-prod2-ops-psql-fm", stats = "gkoi-prod2-ops-psql-stats" })
    )
    error_message = "the run-config is not what prod-psql.sh reads"
  }
}

run "global_names_end_in_use1" {
  command = plan
  assert {
    condition     = aws_iam_role.exec.name == "gkoi-prod2-exec-ops-psql-use1" && aws_iam_role.exec.path == "/gkoi/"
    error_message = "role names are account-wide: this one ends in -use1"
  }
  assert {
    condition     = alltrue([for n in flatten(regexall("(?ms)^resource \"aws_iam_role\" .*?^  name\\s*=\\s*\"([^\"]+)\"", file("${path.module}/main.tf"))) : endswith(n, "-use1")])
    error_message = "a role without the suffix"
  }
}

run "a_host_that_is_not_the_apps_own_is_refused" {
  command = plan
  override_data {
    target = data.terraform_remote_state.data
    values = {
      outputs = {
        product_db = {
          cms    = { endpoint = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
          engine = { endpoint = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5432 }
          fm     = { endpoint = "gkoi-prod2-pg-fm.other.us-east-1.rds.amazonaws.com", port = 5433 }
          stats  = { endpoint = "gkoi-prod2-pg-stats.x.us-east-1.rds.amazonaws.com", port = 5432 }
        }
      }
    }
  }
  expect_failures = [aws_ecs_task_definition.psql["fm"]]
}

run "a_stats_host_that_is_not_its_own_is_refused" {
  command = plan
  override_data {
    target = data.terraform_remote_state.stats
    values = {
      outputs = {
        app_env = { STATS_DATABASE_URL = "postgres://stats_app@gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com:5432/stats?sslmode=no-verify" }
      }
    }
  }
  expect_failures = [aws_ecs_task_definition.psql["stats"]]
}

run "a_us_west_2_secret_is_refused" {
  command = plan
  override_data {
    target = data.terraform_remote_state.compute
    values = {
      outputs = {
        cluster_name = "gkoi-prod2"
        run_task_network_by_app = {
          cms    = { subnets = ["subnet-p1"], securityGroups = ["sg-tasks", "sg-prod-cms"] }
          engine = { subnets = ["subnet-p1"], securityGroups = ["sg-tasks", "sg-prod-engine"] }
          fm     = { subnets = ["subnet-p1"], securityGroups = ["sg-tasks", "sg-prod-fm"] }
        }
        app_db = {
          cms    = { host = "gkoi-prod2-pg-cms.x.us-east-1.rds.amazonaws.com", port = 5432 }
          engine = { host = "gkoi-prod2-pg-engine.x.us-east-1.rds.amazonaws.com", port = 5432 }
          fm     = { host = "gkoi-prod2-pg-fm.x.us-east-1.rds.amazonaws.com", port = 5433 }
        }
        secrets_to_fill = {
          "gkoi/prod2/cms/DB_PASSWORD"              = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/cms/DB_PASSWORD-AbCdEf"
          "gkoi/prod2/engine/POSTGRES_APP_PASSWORD" = "arn:aws:secretsmanager:us-east-1:127214190346:secret:gkoi/prod2/engine/POSTGRES_APP_PASSWORD-AbCdEf"
          "gkoi/prod2/fm/POSTGRES_APP_PASSWORD"     = "arn:aws:secretsmanager:us-west-2:127214190346:secret:gkoi/prod2/fm/POSTGRES_APP_PASSWORD-AbCdEf"
        }
      }
    }
  }
  expect_failures = [aws_iam_role_policy.exec]
}

# --- iam/gkoi-orchestrator-va.json ---------------------------------------------------------------------------------

run "orchestrator_policy" {
  command = plan

  # Every statement names its objects, and none is in us-west-2 (the old home).
  assert {
    condition     = alltrue([for r in flatten([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Resource]) : r != "*" && !strcontains(r, "us-west-2")])
    error_message = "a \"Resource\": \"*\", or an object in us-west-2"
  }
  # The whole list: no wildcard action, no secret value, no IAM beyond PassRole.
  assert {
    condition = jsonencode(sort(distinct(flatten([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Action])))) == jsonencode([
      "ecs:DescribeServices", "ecs:DescribeTasks", "ecs:RunTask", "ecs:StopTask", "ecs:UpdateService", "iam:PassRole", "logs:GetLogEvents", "ssm:GetParameter",
    ])
    error_message = "the policy's actions changed"
  }
  assert {
    condition = (
      alltrue([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Effect == "Allow" && can(s.Sid)]) &&
      alltrue([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Condition.StringEquals["iam:PassedToService"] == "ecs-tasks.amazonaws.com" if contains(flatten([s.Action]), "iam:PassRole")]) &&
      contains(flatten([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Resource if contains(flatten([s.Action]), "iam:PassRole")]), "arn:aws:iam::127214190346:role/gkoi/${aws_iam_role.exec.name}")
    )
    error_message = "PassRole: to ECS tasks only, this stack's role included"
  }
  assert {
    condition = (
      toset(flatten([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Resource if contains(flatten([s.Action]), "ecs:RunTask")])) ==
      toset([for t in aws_ecs_task_definition.psql : "arn:aws:ecs:us-east-1:127214190346:task-definition/${t.family}:*"])
    )
    error_message = "RunTask covers exactly this stack's families"
  }
  # The nine live services (a restart after a secret's value changed), in us-east-1 only.
  assert {
    condition = (
      toset(flatten([for s in jsondecode(file("${path.module}/../../../iam/gkoi-orchestrator-va.json")).Statement : s.Resource if contains(flatten([s.Action]), "ecs:UpdateService")])) ==
      toset([for n in ["cms", "cms-api", "cms-worker", "engine-api", "engine-worker", "fm-api", "fm-worker", "stats-app", "statd"] : "arn:aws:ecs:us-east-1:127214190346:service/gkoi-prod2/${n}"])
    )
    error_message = "UpdateService covers exactly the nine services in us-east-1"
  }
  # IAM counts characters without white space: 10,240 for ALL inline policies of a role together, 6,144 for a managed one.
  assert {
    condition     = length(replace(file("${path.module}/../../../iam/gkoi-orchestrator-va.json"), "/\\s/", "")) <= 6144
    error_message = "too long for a managed policy: ${length(replace(file("${path.module}/../../../iam/gkoi-orchestrator-va.json"), "/\\s/", ""))} characters"
  }
}
