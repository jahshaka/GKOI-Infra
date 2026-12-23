output "alerts_topic_arn" {
  description = "The existing gkoi-ops-alerts topic in us-east-1."
  value       = module.logs.alerts_topic_arn
}

output "alerts_on" {
  description = "Whether the alarms and the RDS event subscription notify (only once the control plane lives here)."
  value       = local.alerts_on
}

output "log_groups" {
  value = module.logs.log_groups
}

output "streaming_event_metrics" {
  description = "The GKOI/Streaming metrics published from the engine api's log."
  value       = module.stream_events.metrics
}
