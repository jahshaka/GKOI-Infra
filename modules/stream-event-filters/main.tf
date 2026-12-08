# SPEC-PLATFORM-STREAM-QUICK-WINS-V1 Q11 — streaming event TOTALS from the log lines prod already ships, in ONE region
# (the provider's). No code on the boxes, no alarm (per-event alerting was dropped by the operator).
#
# TOTALS ONLY, never per stream (operator 2026-12-05: a per-stream metric is billed per metric-month): every metric here
# has NO dimension, so each (name, region) is ONE metric — the region's total per minute (statistic Sum = events).
# No default_value: a minute without a matching line publishes NOTHING (never a made-up 0), and a metric with no data
# point in an hour is not billed for that hour — a quiet region costs ~nothing.
#
# The patterns are quoted TERM patterns (exact, case-sensitive substrings of the whole event). The boxes' container log
# is Docker's json-file wrapper ({"log":"<line>\n",…}, the agent's own lines JSON-escaped inside it); the terms contain no
# character JSON escapes, so they match inside the wrapper as they are. Every pattern was checked with
# logs:TestMetricFilter against real prod lines (2026-12-06; Q11 build report) — each matches its own line and no other.

terraform {
  required_version = ">= 1.9.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 6.0"
    }
  }
}

variable "name_prefix" {
  description = "Filter names start with this (e.g. gkoi-prod2-stream-euc1)."
  type        = string
}

variable "namespace" {
  type    = string
  default = "GKOI/Streaming"
}

variable "media_log_group" {
  description = "The region's media box container log group (/gkoi/prod2/media/<key>/container), or null for none."
  type        = string
  default     = null
}

variable "api_log_group" {
  description = "The engine api's log group (home region only: /gkoi/prod2/ecs/engine-api), or null for none."
  type        = string
  default     = null
}

locals {
  # metric name → the exact text of the line. Sources: MediaMTX (+ our patches) and the media agent on the box.
  media_events = {
    # MediaMTX HLS muxer: "muxer instance crashed: muxer error: reached maximum segment size" (Q2's proof → 0)
    PackagerSizeErrors = "reached maximum segment size"
    # MediaMTX recorder: "[recorder] detected drift between recording duration and absolute time, resetting"
    RecorderDriftResets = "detected drift between recording duration and absolute time"
    # MediaMTX path: the newest publisher wins (1.1.11 lane C / A4's proof → 0 false takeovers)
    PublisherTakeovers = "closing existing publisher"
    # media agent ingestStall.ts: "pool: the session's ingest STALLED (no media bytes arriving)" — the OK line
    # ("… ingest is arriving again") does not match
    IngestStalls = "the session's ingest STALLED"
    # media agent recording.ts — the agent's OWN (outer) retries only: Q4's SDK-level retries log nothing
    RecordingUploadRetries = "recording: upload retry"
    # media agent recording.ts: "RECORDING UPLOAD GAVE UP — the piece is lost (a gap)"
    RecordingUploadGaveUp = "RECORDING UPLOAD GAVE UP"
    # media agent recording.ts: a recording restarted after a reconnect / gap
    RecorderNewRuns = "recording: a new run (reconnect / gap)"
    # Q16 (mediamtx-hls-keep-muxer-on-republish.patch): a returning publisher — the viewers' muxer kept or rebuilt.
    # Starved-encoder reconnects (A6) land here too. Nothing matches until the release carrying Q16 is on the boxes.
    HlsInstanceKept = "- instance kept"
    HlsNewInstance  = "- new instance"
  }
  # The engine api (Q17.9 ingestStaleSweep.ts): "ingest: no fresh report — the app is told `unknown` …"
  api_events = {
    IngestNoFreshReport = "ingest: no fresh report"
  }

  filters = merge(
    var.media_log_group == null ? {} : { for m, t in local.media_events : m => { group = var.media_log_group, text = t } },
    var.api_log_group == null ? {} : { for m, t in local.api_events : m => { group = var.api_log_group, text = t } },
  )
}

resource "aws_cloudwatch_log_metric_filter" "event" {
  for_each       = local.filters
  name           = "${var.name_prefix}-${each.key}"
  log_group_name = each.value.group
  pattern        = "\"${each.value.text}\""
  metric_transformation {
    namespace = var.namespace
    name      = each.key
    value     = "1"
    unit      = "Count"
    # no default_value and no dimensions — see the header
  }
}

output "metrics" {
  description = "The metric names this region publishes."
  value       = sort(keys(local.filters))
}

output "filters" {
  description = "Metric name → what its filter reads and publishes (for the stack's tests and the report)."
  value = { for m, f in aws_cloudwatch_log_metric_filter.event : m => {
    log_group     = f.log_group_name
    pattern       = f.pattern
    namespace     = f.metric_transformation[0].namespace
    value         = f.metric_transformation[0].value
    dimensions    = f.metric_transformation[0].dimensions
    default_value = f.metric_transformation[0].default_value
  } }
}

output "media_metrics" {
  value = sort(keys(local.media_events))
}

output "api_metrics" {
  value = sort(keys(local.api_events))
}
