variable "name_prefix" {
  description = "Prefix for resource names (e.g. techstream-prod)."
  type        = string
}

variable "vpc_id" {
  description = "VPC ID to place the monitoring instance in."
  type        = string
}

variable "public_subnet_id" {
  description = "Public subnet ID for the monitoring instance (needs internet access for Grafana UI)."
  type        = string
}

variable "vpc_cidr" {
  description = "VPC CIDR block — Prometheus and Alertmanager ports are scoped to this range."
  type        = string
}

variable "alb_dns" {
  description = "ALB DNS name — injected into Prometheus blackbox probe target and Grafana annotation."
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type for the monitoring server."
  type        = string
  default     = "t3.small"
}

variable "grafana_admin_password" {
  description = "Grafana admin password — stored in SSM SecureString, never in plaintext."
  type        = string
  sensitive   = true
}

variable "webhook_url" {
  description = "Alertmanager webhook URL (Lambda Function URL). Wired automatically from the remediation module output."
  type        = string
  default     = "http://localhost:9099/alert"
}

variable "error_rate_threshold" {
  description = "HTTP error-rate fraction that triggers the HighErrorRate alert (0.05 = 5%)."
  type        = number
  default     = 0.05
}

variable "region_name" {
  description = "AWS region for SSM API calls from the monitoring instance."
  type        = string
  default     = "us-east-1"
}
