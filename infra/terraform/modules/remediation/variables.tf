variable "name_prefix" {
  description = "Resource name prefix (e.g. techstream-prod)."
  type        = string
}

variable "region" {
  description = "AWS region (e.g. us-east-1)."
  type        = string
}

variable "asg_name" {
  description = "Name of the Auto Scaling Group to discover instances from and optionally scale out."
  type        = string
}

variable "alertmanager_secret_token" {
  description = "Optional HMAC secret for Alertmanager webhook verification. Empty string disables verification."
  type        = string
  sensitive   = true
  default     = ""
}
