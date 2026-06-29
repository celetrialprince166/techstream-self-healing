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
