variable "name_prefix" {
  description = "Prefix for resource names (e.g. techstream-prod)."
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type for the ASG (e.g. t3.small)."
  type        = string
}

variable "vpc_id" {
  description = "ID of the VPC to deploy instances into."
  type        = string
}

variable "app_subnet_ids" {
  description = "IDs of the private app subnets for the ASG."
  type        = list(string)
}

variable "alb_target_group_arn" {
  description = "ARN of the ALB target group the ASG registers instances into."
  type        = string
}

variable "alb_sg_id" {
  description = "ID of the ALB security group — used to scope HTTP ingress to app instances."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block of the VPC — used to scope node_exporter ingress from Prometheus."
  type        = string
}
