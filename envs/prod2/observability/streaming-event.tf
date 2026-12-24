# SPEC-PLATFORM-STREAM-QUICK-WINS-V1 Q11 — streaming TOTALS + ONE event dashboard ("Streaming — event").
#
# - Metric filters (modules/stream-event-filters) on each enabled region's media container log group (main.tf, 30
#   days): namespace GKOI/Streaming, NO dimension (one metric per name per region = that region's total), no alarm. The
#   filter on the engine api's log group (the Q17.9 "no fresh report" line) is va-observability's, in us-east-1.
# - The engine's own gauge: the worker publishes LiveSessions / StandbySessions (GKOI/Engine, per Box + per Region) in
#   us-east-1 (METRICS_CLOUDWATCH_NAMESPACE, envs/prod2/va-compute, Q11). The dashboard reads the per-REGION series only.
# - The media boxes' ENA allowance counters (GKOI/Media ethtool_*_allowance_exceeded, the CloudWatch agent's ethtool
#   block in envs/prod2/media/box/cloudwatch-agent.json.tmpl), read per region by the AutoScalingGroupName roll-up
#   (one ASG = one box per region).
# - Retention: the log groups keep 30 days (var.log_retention_days); CloudWatch keeps the metrics on its own schedule
#   (1-minute points 15 days, 5-minute 63 days, 1-hour 15 months — not configurable).
#
# TODO(Q12): add the engine gauge Unhealthy{Reason} (one PutMetricData per region per minute, from the worker) and its
# widget here once Q12's verdicts exist — totals per reason, never per stream.
#
# Down: CloudWatch down = no graphs; nothing on the stream path reads any of this.

locals {
  stream_ns = "GKOI/Streaming"

  # every enabled region has a media container log group (local.box_groups)
  stream_media_regions = { for k, v in local.r : k => v.region if v.enabled }

  stream_event_widgets = [
    { metric = "PackagerSizeErrors", title = "Packager size errors (reached maximum segment size) — Q2 → 0" },
    { metric = "RecorderDriftResets", title = "Recorder drift resets" },
    { metric = "PublisherTakeovers", title = "Publisher takeovers (closing existing publisher)" },
    { metric = "IngestStalls", title = "Ingest stalls (the agent's STALLED line)" },
    { metric = "RecordingUploadRetries", title = "Recording upload retries (the agent's outer retries; SDK retries are silent)" },
    { metric = "RecordingUploadGaveUp", title = "Recording uploads GIVEN UP (a lost piece)" },
    { metric = "RecorderNewRuns", title = "Recorder new runs (reconnect / gap)" },
    { metric = "HlsInstanceKept", title = "Q16: publisher back — viewers' muxer KEPT" },
    { metric = "HlsNewInstance", title = "Q16: publisher back — NEW muxer instance" },
  ]

  stream_ena_metrics = ["bw_in", "bw_out", "pps", "conntrack"]

  # Where the engine publishes (the control plane's region), NOT module.regions.home_key: that one stays usw2.
  stream_home_region = "us-east-1"

  stream_dashboard_widgets = concat(
    [
      {
        type = "text", x = 0, y = 0, width = 24, height = 3
        properties = {
          markdown = join("\n", [
            "## Streaming — event (Q11: TOTALS per region, never per stream)",
            "Each event line = that region's count per minute (Sum). **No line = no event** (the filters publish nothing in a quiet minute). Per-stream detail: `vitals.figures`, the report tool (Q7.1), the admin stream view (Q12). No alarms.",
            "ENA counters: the CloudWatch agent's `ethtool_*_allowance_exceeded` per media box (one ASG per region). Whether the agent sends them per minute or as a running total since the driver loaded is to be read on the first box (Q11 build note).",
          ])
        }
      },
      {
        type = "metric", x = 0, y = 3, width = 12, height = 6
        properties = {
          title   = "Live sessions per region (engine gauge)"
          region  = local.stream_home_region
          view    = "timeSeries"
          stacked = true
          period  = 60
          metrics = [[{ expression = "SEARCH('{GKOI/Engine,Region} MetricName=\"LiveSessions\"', 'Maximum', 60)", id = "live" }]]
        }
      },
      {
        type = "metric", x = 12, y = 3, width = 12, height = 6
        properties = {
          title   = "Standby sessions per region (engine gauge)"
          region  = local.stream_home_region
          view    = "timeSeries"
          stacked = true
          period  = 60
          metrics = [[{ expression = "SEARCH('{GKOI/Engine,Region} MetricName=\"StandbySessions\"', 'Maximum', 60)", id = "standby" }]]
        }
      },
    ],
    [
      for i, w in local.stream_event_widgets : {
        type = "metric", x = (i % 3) * 8, y = 9 + floor(i / 3) * 6, width = 8, height = 6
        properties = {
          title  = w.title
          region = local.stream_home_region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            for k in sort(keys(local.stream_media_regions)) : [local.stream_ns, w.metric, { region = local.stream_media_regions[k], label = k }]
          ]
        }
      }
    ],
    [
      {
        type = "metric", x = 0, y = 9 + ceil(length(local.stream_event_widgets) / 3) * 6, width = 8, height = 6
        properties = {
          title   = "Q17.9: ingest — no fresh report (app told unknown; engine api)"
          region  = local.stream_home_region
          view    = "timeSeries"
          stat    = "Sum"
          period  = 60
          metrics = [[local.stream_ns, "IngestNoFreshReport", { label = "api" }]]
        }
      },
    ],
    [
      for i, k in sort(keys(local.stream_media_regions)) : {
        type   = "metric"
        x      = ((i + 1) % 3) * 8
        y      = 9 + ceil(length(local.stream_event_widgets) / 3) * 6 + floor((i + 1) / 3) * 6
        width  = 8
        height = 6
        properties = {
          title  = "ENA allowance exceeded — ${k} (media box)"
          region = local.stream_media_regions[k]
          view   = "timeSeries"
          period = 60
          metrics = [[{
            expression = "SEARCH('{GKOI/Media,AutoScalingGroupName} (${join(" OR ", [for m in local.stream_ena_metrics : "MetricName=\"ethtool_${m}_allowance_exceeded\""])})', 'Sum', 60)"
            id         = "ena_${k}"
          }]]
        }
      }
    ],
  )
}

# --- the filters, one module per region (a module's provider cannot be chosen by for_each) ---------------------

module "stream_events_usw2" {
  source          = "../../../modules/stream-event-filters"
  name_prefix     = "gkoi-prod2-stream-usw2"
  namespace       = local.stream_ns
  media_log_group = "/gkoi/prod2/media/usw2/container"
  depends_on      = [module.logs_usw2]
}

module "stream_events_euc1" {
  source          = "../../../modules/stream-event-filters"
  count           = local.r.euc1.enabled ? 1 : 0
  providers       = { aws = aws.euc1 }
  name_prefix     = "gkoi-prod2-stream-euc1"
  namespace       = local.stream_ns
  media_log_group = "/gkoi/prod2/media/euc1/container"
  depends_on      = [module.logs_euc1]
}

module "stream_events_use1" {
  source          = "../../../modules/stream-event-filters"
  count           = local.r.use1.enabled ? 1 : 0
  providers       = { aws = aws.use1 }
  name_prefix     = "gkoi-prod2-stream-use1"
  namespace       = local.stream_ns
  media_log_group = "/gkoi/prod2/media/use1/container"
  depends_on      = [module.logs_use1]
}

module "stream_events_apne1" {
  source          = "../../../modules/stream-event-filters"
  count           = local.r.apne1.enabled ? 1 : 0
  providers       = { aws = aws.apne1 }
  name_prefix     = "gkoi-prod2-stream-apne1"
  namespace       = local.stream_ns
  media_log_group = "/gkoi/prod2/media/apne1/container"
  depends_on      = [module.logs_apne1]
}

module "stream_events_apse1" {
  source          = "../../../modules/stream-event-filters"
  count           = local.r.apse1.enabled ? 1 : 0
  providers       = { aws = aws.apse1 }
  name_prefix     = "gkoi-prod2-stream-apse1"
  namespace       = local.stream_ns
  media_log_group = "/gkoi/prod2/media/apse1/container"
  depends_on      = [module.logs_apse1]
}

# --- the dashboard (it reads every region's metrics) ------------------------------------------------------------

resource "aws_cloudwatch_dashboard" "streaming_event" {
  dashboard_name = "gkoi-prod2-streaming-event" # the console shows the name; the first widget titles it "Streaming — event"
  dashboard_body = jsonencode({ widgets = local.stream_dashboard_widgets })
}
