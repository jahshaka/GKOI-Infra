# observability — the media and game boxes' log groups (30 days) in every enabled region, the EXISTING gkoi-ops-alerts topic
# of each region (read by the media and game stacks) and the "Streaming — event" dashboard (streaming-event.tf).
#
# The control plane's log groups, alarms and overview dashboard are envs/prod2/va-observability's (us-east-1). The alarms
# and the dashboard gkoi-prod2 of the old us-west-2 side were removed with it (SPEC-PROD-OREGON-REMOVAL-V1 A4).

module "regions" {
  source = "../../../modules/regions"
}

locals {
  r = module.regions.all

  box_groups = {
    for k, v in local.r : k => concat(
      [for n in var.box_log_streams : "/gkoi/prod2/media/${k}/${n}"],
      [for n in var.box_log_streams : "/gkoi/prod2/game/${k}/${n}"],
    )
  }
}

# --- log groups -----------------------------------------------------------------------------------------------

# The ecs / ops groups are the old control plane's, kept until their dates (SPEC-PROD-OREGON-REMOVAL-V1 B5: on or after
# 2027-01-23); then var.ecs_log_streams and the ops name leave this list.
module "logs_usw2" {
  source            = "../../../modules/region-log-groups"
  names             = concat([for n in var.ecs_log_streams : "/gkoi/prod2/ecs/${n}"], ["/gkoi/prod2/ops"], local.box_groups.usw2)
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

module "logs_euc1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.euc1.enabled ? 1 : 0
  providers         = { aws = aws.euc1 }
  names             = local.box_groups.euc1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

module "logs_use1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.use1.enabled ? 1 : 0
  providers         = { aws = aws.use1 }
  names             = local.box_groups.use1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# Tokyo's gkoi-ops-alerts topic is made by hand before this stack is applied with apne1 on (media README "Adding Tokyo").
module "logs_apne1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.apne1.enabled ? 1 : 0
  providers         = { aws = aws.apne1 }
  names             = local.box_groups.apne1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}

# Singapore's gkoi-ops-alerts topic is made by hand before this stack is applied with apse1 on (media README
# "Adding Singapore (apse1)", step 1). Off until modules/regions enables apse1.
module "logs_apse1" {
  source            = "../../../modules/region-log-groups"
  count             = local.r.apse1.enabled ? 1 : 0
  providers         = { aws = aws.apse1 }
  names             = local.box_groups.apse1
  retention_days    = var.log_retention_days
  alerts_topic_name = var.alerts_topic_name
}
