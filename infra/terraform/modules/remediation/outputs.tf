output "webhook_url" {
  description = "Lambda Function URL — configure this as the Alertmanager webhook receiver."
  value       = aws_lambda_function_url.webhook.function_url
}

output "event_bus_arn" {
  description = "ARN of the TechStream EventBridge custom bus."
  value       = aws_cloudwatch_event_bus.techstream.arn
}

output "event_bus_name" {
  description = "Name of the TechStream EventBridge custom bus."
  value       = aws_cloudwatch_event_bus.techstream.name
}

output "remediation_function_arn" {
  description = "ARN of the remediation Lambda."
  value       = aws_lambda_function.remediation.arn
}

output "webhook_function_arn" {
  description = "ARN of the webhook-receiver Lambda."
  value       = aws_lambda_function.webhook.arn
}
