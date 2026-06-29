variable "region" {
  description = "Single AWS region for the whole stack."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project name; used as a prefix and tag."
  type        = string
  default     = "techstream"
}

variable "environment" {
  description = "Deployment environment."
  type        = string
  default     = "prod"
}

# --- Network (Phase 1) -----------------------------------------------------
# NOTE: unlike the carried (private-only) network module, this lab needs a PUBLIC
# subnet + Internet Gateway for the ALB. Adapt modules/network accordingly.
variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "azs" {
  description = "Availability zones (>= 2 for the ALB)."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs (ALB + NAT)."
  type        = list(string)
  default     = ["10.0.0.0/24", "10.0.1.0/24"]
}

variable "app_subnet_cidrs" {
  description = "Private app subnet CIDRs (EC2/ASG)."
  type        = list(string)
  default     = ["10.0.10.0/24", "10.0.11.0/24"]
}

# --- Compute (Phase 1) -----------------------------------------------------
variable "instance_type" {
  description = "EC2 instance type for the app Auto Scaling Group."
  type        = string
  default     = "t3.small"
}

# --- Secrets (SSM-backed) --------------------------------------------------
variable "grafana_admin_password" {
  description = "Grafana admin password — pass via TF_VAR_grafana_admin_password env var or a gitignored .tfvars file."
  type        = string
  sensitive   = true
}

# --- Self-healing (Phase 4) ------------------------------------------------
variable "error_rate_threshold" {
  description = "Error-rate fraction that triggers self-healing (0.05 = 5%)."
  type        = number
  default     = 0.05
}
