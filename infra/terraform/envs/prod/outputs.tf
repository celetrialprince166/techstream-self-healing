# Phase 1 outputs
output "app_url" {
  description = "HTTP URL of the Application Load Balancer (Phase 1 smoke test)."
  value       = "http://${module.alb.alb_dns_name}"
}

output "alb_dns_name" {
  description = "Raw DNS name of the ALB."
  value       = module.alb.alb_dns_name
}

output "asg_name" {
  description = "Auto Scaling Group name — the remediation target for Phase 4."
  value       = module.compute.asg_name
}

output "vpc_id" {
  description = "VPC ID for reference by Phase 2+ modules."
  value       = module.network.vpc_id
}

output "launch_template_id" {
  description = "Launch template ID (needed by platform-reviewer)."
  value       = module.compute.launch_template_id
}

output "target_group_arn" {
  description = "ALB target group ARN (for health-check verification)."
  value       = module.alb.target_group_arn
}

# Phase 2 — monitoring stack
output "grafana_url" {
  description = "Grafana dashboard URL. Admin password is in SSM Parameter Store at /techstream-prod/grafana/admin-password."
  value       = module.monitoring.grafana_url
}

output "prometheus_url" {
  description = "Prometheus UI URL."
  value       = module.monitoring.prometheus_url
}

output "monitoring_ip" {
  description = "Public IP of the monitoring instance (SSM-only access; IP used for URL construction)."
  value       = module.monitoring.monitoring_public_ip
}

output "monitoring_instance_id" {
  description = "EC2 instance ID of the monitoring server (for SSM Session Manager access)."
  value       = module.monitoring.monitoring_instance_id
}

# Phase 5 — AI RCA
output "devops_guru_sns_topic_arn" {
  description = "SNS topic that receives DevOps Guru insight notifications."
  value       = module.devops_guru.sns_topic_arn
}

# Phase 4 — self-healing
output "webhook_url" {
  description = "Alertmanager webhook URL (Lambda Function URL for the webhook receiver)."
  value       = module.remediation.webhook_url
}

output "event_bus_name" {
  description = "EventBridge custom bus name for TechStream alerts."
  value       = module.remediation.event_bus_name
}

output "remediation_function_arn" {
  description = "ARN of the remediation Lambda."
  value       = module.remediation.remediation_function_arn
}
