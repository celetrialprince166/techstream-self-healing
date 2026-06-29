output "monitoring_public_ip" {
  description = "Public IP of the monitoring instance."
  value       = aws_instance.monitoring.public_ip
}

output "grafana_url" {
  description = "Grafana dashboard URL (admin / TechStream2024! for this lab)."
  value       = "http://${aws_instance.monitoring.public_ip}:3000"
}

output "prometheus_url" {
  description = "Prometheus UI URL."
  value       = "http://${aws_instance.monitoring.public_ip}:9090"
}

output "alertmanager_url" {
  description = "Alertmanager UI URL."
  value       = "http://${aws_instance.monitoring.public_ip}:9093"
}

output "monitoring_instance_id" {
  description = "EC2 instance ID for SSM Session Manager access."
  value       = aws_instance.monitoring.id
}
