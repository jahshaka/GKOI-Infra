output "secret_arns" {
  description = "Secret name → its us-east-1 ARN (no value)."
  value       = { for n, s in aws_secretsmanager_secret.this : n => s.arn }
}
