output "function_arn" {
  description = "The LIVE function the README's morning step associates (viewer-request) with every behaviour of www + labs."
  value       = aws_cloudfront_function.upgrade.arn
}

output "kvs_arn" {
  description = "The switch (tools/gkoi-upgrade-page finds it by name; this is for the record)."
  value       = aws_cloudfront_key_value_store.upgrade.arn
}

output "safety_net_origin" {
  description = "The S3 origin the morning step adds to www + labs (with the /_upgrade/* behaviour and the 502/503/504 error responses)."
  value = {
    domain_name = aws_s3_bucket.page.bucket_regional_domain_name
    oac_id      = aws_cloudfront_origin_access_control.page.id
    page_path   = "/${aws_s3_object.page.key}"
  }
}
