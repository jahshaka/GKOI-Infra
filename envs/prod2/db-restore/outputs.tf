output "transit_bucket" {
  value = aws_s3_bucket.transit.id
}

output "log_group" {
  value = aws_cloudwatch_log_group.restore.name
}
