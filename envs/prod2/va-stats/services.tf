# The two services in va-network's cluster gkoi-prod2, through modules/ecs-service — with this stack's own shape:
#   statd      0.25 vCPU / 0.5 GB, deployment min 0 % / max 100 % (a second statd on the same buffer refuses to start:
#              a deploy STOPS the old task before the new one takes the lock — seconds of 5xx at the intakes, which
#              matchd retries and GKOI Live spools), the buffer on EFS, read-only root, no ECS Exec.
#   stats-app  0.25 vCPU / 0.5 GB, surge 100 / 200 (several app tasks may run: the ingest serialises in the database),
#              a scratch /tmp, read-only root, no ECS Exec.
#
# WHEN they run (envs/prod2/control-home.json; min = max = 0 otherwise):
#   home = usw2 → only a name in idle_boot, and never statd (its intake is the live senders' and it needs the internet)
#   home = use1 → every name NOT in hold, with these same settings
# parked / app_parked hold services at 0 on top of that; app_parked never touches statd.

locals {
  wanted = { for n in ["statd", "stats-app"] : n => local.is_home ? !contains(local.hold, n) : contains(local.idle_boot, n) }

  # Tasks per service (min = max).
  capacity = {
    statd     = local.wanted["statd"] && !var.parked ? var.statd_desired_count : 0
    stats-app = local.wanted["stats-app"] && !var.parked && !var.app_parked ? 1 : 0
  }

  # The markers of the move: what must be true before a service may run at home = use1 (the rules of
  # `tools/gkoi-home-services start`). null = not one flat JSON object.
  move_state = local.is_home ? try({ for k in keys(jsondecode(data.aws_ssm_parameter.move_state[0].insecure_value)) : k => tostring(jsondecode(data.aws_ssm_parameter.move_state[0].insecure_value)[k]) }, null) : {}
  move_needs = {
    statd     = { "db.stats" = "final", "efs.stats" = "final" }
    stats-app = { "db.stats" = "final" }
  }
  move_problems = !local.is_home ? [] : local.move_state == null ? ["the parameter is not one flat JSON object"] : flatten([
    for n in ["statd", "stats-app"] : [
      for k, want in local.move_needs[n] : "${n} needs ${k} = ${want}, it is ${coalesce(lookup(local.move_state, k, null), "not set")}" if lookup(local.move_state, k, null) != want
    ] if local.capacity[n] > 0
  ])
  # started.stats = when gkoi-home-services first had one of the two healthy here: from then on neither goes to 0 by a plan.
  move_started  = try(local.move_state["started.stats"], null)
  move_reparked = local.move_started == null ? [] : [for n in ["statd", "stats-app"] : n if local.capacity[n] == 0]

  awslogs = { for n, g in aws_cloudwatch_log_group.stats : n => {
    logDriver = "awslogs"
    options = {
      awslogs-group         = g.name
      awslogs-region        = local.region
      awslogs-stream-prefix = n
    }
  } }

  statd_secret_names = concat(
    ["FORWARD_KEY", "GKOI_LIVE_KEY_CURRENT", "GKOI_LIVE_KEY_NEXT"],
    [for r in var.statd_regions : "MATCHD_KEY_${r}"],
  )

  internal_url = "http://${data.aws_lb.internal.dns_name}:${local.app_port}"

  # ---------------------------------------------------------------------------------------------------------------
  # statd.json (DEPLOY.md §4b; statd 0.5.0). No secret in it: every key is a FILE the config-init container writes.
  # ---------------------------------------------------------------------------------------------------------------
  statd_config = {
    listen         = "0.0.0.0:${local.statd_port}"
    data_directory = "/var/lib/statd"
    regions        = { for r in var.statd_regions : r => "/etc/statd/keys/${r}.key" }
    origins        = var.statd_origins
    # Only the public ALB's nodes may set the two headers below (the statd SG admits nothing else). Behind it,
    # CloudFront sets CloudFront-Viewer-Address and the ALB rules admit only CloudFront (the origin header).
    proxy_peers    = sort([for s in data.aws_subnet.public : s.cidr_block])
    address_header = "CloudFront-Viewer-Address"
    country_header = "CloudFront-Viewer-Country"
    env            = "prod"
    identity       = var.statd_identity
    forward = {
      url                = local.internal_url
      key_file           = "/etc/statd/keys/forward.key"
      buffer_max_mb      = var.statd_buffer_mb.matchd
      page_buffer_max_mb = var.statd_buffer_mb.page
    }
    max_connections = 512
    gkoi_live = {
      listen          = "0.0.0.0:${local.statd_live_port}"
      max_connections = 128
      keys = [
        { name = "current", file = "/etc/statd/keys/gkoilive-current.key" },
        { name = "next", file = "/etc/statd/keys/gkoilive-next.key" },
      ]
      env                       = "prod"
      enabled                   = var.gkoi_live_enabled
      sample                    = 1.0
      max_batch_bytes           = 16384
      max_run_bytes             = 65536
      max_day_bytes             = 262144
      installs_per_address      = 20
      address_requests_per_hour = 600
      requests_per_second       = 20
      max_devices               = 50000
      buffer_max_mb             = var.statd_buffer_mb.gkoi_live
    }
  }

  statd_config_init = {
    name                   = "config-init"
    image                  = local.image["statd"]
    essential              = false
    user                   = "0"
    entryPoint             = ["/bin/sh", "-c"]
    command                = [file("${path.module}/scripts/statd-config-init.sh")]
    readonlyRootFilesystem = true
    environment = [
      { name = "STATD_JSON", value = jsonencode(local.statd_config) },
      { name = "STATD_REGIONS", value = join(" ", var.statd_regions) },
    ]
    secrets     = [for n in local.statd_secret_names : { name = n, valueFrom = local.secret_arn[n] }]
    mountPoints = [{ sourceVolume = "statd-etc", containerPath = "/etc/statd", readOnly = false }]
    logConfiguration = merge(local.awslogs["statd"], {
      options = merge(local.awslogs["statd"].options, { awslogs-stream-prefix = "config-init" })
    })
  }

  statd = {
    name      = "statd"
    image     = local.image["statd"]
    essential = true
    portMappings = [
      { containerPort = local.statd_port, protocol = "tcp", name = "statd" },
      { containerPort = local.statd_live_port, protocol = "tcp", name = "statd-live" },
    ]
    readonlyRootFilesystem = true # statd writes only under /var/lib/statd
    mountPoints = [
      { sourceVolume = "statd-etc", containerPath = "/etc/statd", readOnly = true },
      { sourceVolume = "buffer", containerPath = "/var/lib/statd", readOnly = false },
    ]
    dependsOn = [{ containerName = "config-init", condition = "SUCCESS" }]
    # The image's own HEALTHCHECK command (bash's /dev/tcp: the slim image has no curl).
    healthCheck = {
      command     = ["CMD", "bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/${local.statd_port} && printf 'GET /healthz HTTP/1.0\\r\\n\\r\\n' >&3 && grep -q '\"ok\":true' <&3"]
      interval    = 15
      timeout     = 5
      retries     = 3
      startPeriod = 20
    }
    stopTimeout      = 30
    ulimits          = [{ name = "nofile", softLimit = 65536, hardLimit = 65536 }]
    logConfiguration = local.awslogs["statd"]
  }

  # ---------------------------------------------------------------------------------------------------------------
  # the stats app (DEPLOY.md A3; app 0.4.0 app/api/src/config.ts — unchanged since 0.3.0)
  # ---------------------------------------------------------------------------------------------------------------
  # RDS forces TLS (rds.force_ssl=1). node-postgres 8.23 / pg-connection-string 2.14 read sslmode=require as
  # verify-full, and no image carries the RDS CA bundle yet (README "TLS to RDS" in the repo root), so: no-verify =
  # encrypted, the certificate not verified — the same as every other prod service's PGSSLMODE=require.
  app_env = {
    STATS_HOST                   = "0.0.0.0"
    STATS_PORT                   = tostring(local.app_port)
    STATS_DATABASE_URL           = "postgres://stats_app@${local.own_db.endpoint}:${local.own_db.port}/stats?sslmode=no-verify"
    STATS_DATABASE_PASSWORD_FILE = "/run/stats/db_password"
    STATS_FORWARD_KEY_FILE       = "/run/stats/forward_key"
    STATS_ADMIN_USER             = var.stats_admin_user
    STATS_BOARD_KEY_FILE         = "" # the board route stays 404 (not used in 2.0)
    STATS_COOKIE_SECURE          = "true"
    STATS_SESSION_HOURS          = "12"
    STATS_LOGIN_PER_MINUTE       = "5"
    # Fastify's trustProxy as a list: the address the login limit counts is the one the TRUSTED hop put in
    # X-Forwarded-For. Both ALBs live in the home VPC (public: the admin host; internal: statd's /v1/ingest) and the
    # app's SG admits nothing else, so the VPC CIDR is exactly "the ALB's hop": the ALB appends the real client address
    # as the right-most entry, and anything a client wrote further left is not trusted.
    STATS_TRUST_PROXY = local.net.home_cidr
    STATS_LOG_LEVEL   = "info"
  }

  app_secrets_init = {
    name                   = "secrets-init"
    image                  = local.image["stats-app"]
    essential              = false
    user                   = "0"
    entryPoint             = ["/bin/sh", "-c"]
    command                = [file("${path.module}/scripts/app-secrets-init.sh")]
    readonlyRootFilesystem = true
    secrets = [
      { name = "DB_PASSWORD", valueFrom = local.secret_arn["DB_PASSWORD"] },
      { name = "FORWARD_KEY", valueFrom = local.secret_arn["FORWARD_KEY"] },
    ]
    mountPoints = [
      { sourceVolume = "app-secrets", containerPath = "/run/stats", readOnly = false },
      { sourceVolume = "tmp", containerPath = "/tmp", readOnly = false },
    ]
    logConfiguration = merge(local.awslogs["stats-app"], {
      options = merge(local.awslogs["stats-app"].options, { awslogs-stream-prefix = "secrets-init" })
    })
  }

  app = {
    name                   = "app"
    image                  = local.image["stats-app"]
    essential              = true
    portMappings           = [{ containerPort = local.app_port, protocol = "tcp", name = "stats-app" }]
    readonlyRootFilesystem = true
    environment            = [for k in sort(keys(local.app_env)) : { name = k, value = local.app_env[k] }]
    secrets                = [{ name = "STATS_ADMIN_PASSWORD", valueFrom = local.secret_arn["ADMIN_INITIAL_PASSWORD"] }]
    mountPoints = [
      { sourceVolume = "app-secrets", containerPath = "/run/stats", readOnly = true },
      { sourceVolume = "tmp", containerPath = "/tmp", readOnly = false },
    ]
    dependsOn = [{ containerName = "secrets-init", condition = "SUCCESS" }]
    healthCheck = {
      command     = ["CMD", "node", "-e", "fetch('http://127.0.0.1:${local.app_port}/healthz').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"]
      interval    = 15
      timeout     = 5
      retries     = 3
      startPeriod = 60 # the app migrates its database at start
    }
    stopTimeout      = 30
    linuxParameters  = { initProcessEnabled = true }
    logConfiguration = local.awslogs["stats-app"]
  }
}

module "statd" {
  source       = "../../../modules/ecs-service"
  name         = "statd"
  cluster_arn  = local.cluster_arn
  cluster_name = local.cluster_name
  cpu          = 256
  memory       = 512

  container_definitions = jsonencode([local.statd_config_init, local.statd])
  efs_volumes           = { buffer = { file_system_id = local.data.stats_efs_id, access_point_id = local.data.stats_efs_access_point_id } }
  scratch_volumes       = ["statd-etc"]

  execution_role_arn = aws_iam_role.exec["statd"].arn
  task_role_arn      = aws_iam_role.statd_task.arn
  subnet_ids         = local.subnets
  security_group_ids = [aws_security_group.statd.id]

  load_balancer = { target_group_arn = aws_lb_target_group.statd.arn, container_name = "statd", container_port = local.statd_port }
  extra_load_balancers = [
    { target_group_arn = aws_lb_target_group.statd_live.arn, container_name = "statd", container_port = local.statd_live_port },
  ]
  health_check_grace_period_seconds = 60

  min_capacity                       = local.capacity.statd
  max_capacity                       = local.capacity.statd
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100
  enable_execute_command             = false

  # ECS refuses a target group no load balancer listener uses.
  depends_on = [aws_lb_listener_rule.intake]
}

module "app" {
  source       = "../../../modules/ecs-service"
  name         = "stats-app"
  cluster_arn  = local.cluster_arn
  cluster_name = local.cluster_name
  cpu          = 256
  memory       = 512

  container_definitions = jsonencode([local.app_secrets_init, local.app])
  scratch_volumes       = ["app-secrets", "tmp"]

  execution_role_arn = aws_iam_role.exec["stats-app"].arn
  task_role_arn      = null # the app makes no AWS call
  subnet_ids         = local.subnets
  security_group_ids = [aws_security_group.app.id]

  # The internal target group first: statd's forward is the path that matters; the public one serves the admin host.
  load_balancer = { target_group_arn = aws_lb_target_group.app_internal.arn, container_name = "app", container_port = local.app_port }
  extra_load_balancers = [
    { target_group_arn = aws_lb_target_group.app.arn, container_name = "app", container_port = local.app_port },
  ]
  health_check_grace_period_seconds = 90

  min_capacity           = local.capacity["stats-app"]
  max_capacity           = local.capacity["stats-app"]
  enable_execute_command = false

  # ECS refuses a target group no load balancer listener uses.
  depends_on = [aws_lb_listener_rule.internal_app, aws_lb_listener_rule.admin]
}
