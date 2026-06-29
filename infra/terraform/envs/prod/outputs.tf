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

# Phase 2 (uncomment when monitoring module is wired)
# output "grafana_url" { value = module.monitoring.grafana_url }

# Phase 4 (uncomment when lambda/eventbridge modules are wired)
# output "remediation_fn"    { value = module.lambda.function_arn }
# output "eventbridge_rule"  { value = module.eventbridge.rule_name }
