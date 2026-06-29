output "asg_name" {
  description = "Name of the Auto Scaling Group (remediation target for Phase 4)."
  value       = aws_autoscaling_group.app.name
}

output "asg_arn" {
  description = "ARN of the Auto Scaling Group."
  value       = aws_autoscaling_group.app.arn
}

output "launch_template_id" {
  description = "ID of the EC2 launch template."
  value       = aws_launch_template.app.id
}

output "instance_role_arn" {
  description = "ARN of the IAM role attached to app instances."
  value       = aws_iam_role.app.arn
}

output "app_sg_id" {
  description = "ID of the app instance security group."
  value       = aws_security_group.app.id
}
